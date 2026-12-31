#include "controller.h"
#include "core/app.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QGroupBox>
#include <QLabel>
#include <QLineEdit>
#include <QMainWindow>
#include <QMessageBox>
#include <QPushButton>
#include <QScrollArea>
#include <QVBoxLayout>

namespace videre::sync {
namespace {

QLabel *label(const QString &text) {
    auto *item = new QLabel(text);
    item->setTextFormat(Qt::PlainText);
    item->setWordWrap(true);
    item->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    return item;
}

QString display(const Point &point) {
    if (point.intent == Intent::Completed)
        return QObject::tr("Completed");
    if (point.intent == Intent::Reset)
        return QObject::tr("Start again");
    const auto time = [](qint64 ms) {
        return QString("%1:%2").arg(ms / 60000).arg(ms / 1000 % 60, 2, 10, QChar('0'));
    };
    return QObject::tr("%1 of %2").arg(time(point.position), time(point.duration));
}

class Dialog final : public QDialog {
public:
    Dialog(Controller &controller, Store &store, QWidget *parent)
        : QDialog(parent), controller(controller), store(store) {
        setWindowTitle(tr("Playback sync"));
        setObjectName("playbackSync");
        setMinimumSize(320, 230);
        resize(550, 580);
        auto *layout = new QVBoxLayout(this);
        auto *scroll = new QScrollArea;
        scroll->setWidgetResizable(true);
        scroll->setFrameShape(QFrame::NoFrame);
        auto *content = new QWidget;
        auto *column = new QVBoxLayout(content);
        column->setContentsMargins(4, 4, 8, 4);
        column->setSpacing(12);
        column->addWidget(label(tr("Keep video and podcast positions in sync with Android using an encrypted file in your WebDAV folder. Each profile has its own connection.")));
        auto *form = new QFormLayout;
        form->setRowWrapPolicy(QFormLayout::WrapLongRows);
        directory->setPlaceholderText("https://cloud.example.org/videre/");
        directory->setObjectName("syncFolder");
        user->setObjectName("syncAccount");
        password->setObjectName("syncPassword");
        pairing->setObjectName("syncPairing");
        password->setEchoMode(QLineEdit::Password);
        pairing->setEchoMode(QLineEdit::Password);
        pairing->setPlaceholderText(tr("Paste the key from your other device"));
        directory->setMaxLength(4096);
        user->setMaxLength(1024);
        password->setMaxLength(4096);
        pairing->setMaxLength(256);
        form->addRow(tr("&Folder"), directory);
        form->addRow(tr("&Username"), user);
        form->addRow(tr("&Password"), password);
        form->addRow(tr("Pairing &key"), pairing);
        auto *reveal = new QCheckBox(tr("Show pairing key"));
        connect(reveal, &QCheckBox::toggled, this, [this](bool checked) {
            pairing->setEchoMode(checked ? QLineEdit::Normal : QLineEdit::Password);
        });
        auto *create = new QPushButton(tr("Generate new key"));
        create->setAutoDefault(false);
        connect(create, &QPushButton::clicked, this, [this] {
            if (!pairing->text().isEmpty() && QMessageBox::question(this, tr("Replace pairing key?"),
                tr("A new key starts a separate collection. Keep your previous key to access the old one."),
                QMessageBox::Yes | QMessageBox::No, QMessageBox::No) != QMessageBox::Yes)
                return;
            const auto generated = Pairing::create();
            if (!generated)
                return status->setText(tr("Could not create a pairing key."));
            pairing->setText(generated->value());
        });
        form->addRow(reveal, create);
        column->addLayout(form);
        column->addWidget(label(tr("Use the same key on all your devices. Keep it private. Connecting creates and removes a test file before syncing positions.")));
        remember->setText(tr("Remember connection in the desktop keyring"));
        remember->setObjectName("rememberSync");
        column->addWidget(remember);
        column->addWidget(label(tr("Leave this off for a session-only connection. The key and password are excluded from backups.")));
        auto *actions = new QFormLayout;
        actions->setRowWrapPolicy(QFormLayout::WrapLongRows);
        pair->setText(tr("Test and connect"));
        now->setText(tr("Sync now"));
        pair->setObjectName("syncConnect");
        now->setObjectName("syncNow");
        actions->addRow(pair, now);
        column->addLayout(actions);
        status->setObjectName("syncStatus");
        status->setAccessibleName(tr("Connection status"));
        column->addWidget(status);
        conflicting->setTitle(tr("Choose a playback position"));
        auto *choices = new QVBoxLayout(conflicting);
        choices->addWidget(titles);
        choices->addWidget(positions);
        auto *apply = new QPushButton(tr("Use this position"));
        choices->addWidget(apply);
        column->addWidget(conflicting);
        connect(titles, &QComboBox::currentIndexChanged, this, [this] { updateChoices(); });
        connect(apply, &QPushButton::clicked, this, [this] {
            const auto id = titles->currentData().toString();
            const auto shown = alternatives.value(id);
            if (positions->currentIndex() >= 0 && positions->currentIndex() < shown.size())
                this->controller.choose(id, shown.at(positions->currentIndex()), shown);
        });
        auto *manage = new QFormLayout;
        manage->setRowWrapPolicy(QFormLayout::WrapLongRows);
        disable->setText(tr("Disconnect"));
        reset->setText(tr("Reset video positions"));
        manage->addRow(disable, reset);
        column->addLayout(manage);
        column->addStretch();
        scroll->setWidget(content);
        layout->addWidget(scroll);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        layout->addWidget(buttons);
        for (auto *button : findChildren<QPushButton *>())
            button->setAutoDefault(false);
        remember->setChecked(controller.remembered());
        connect(&controller, &Controller::changed, this, [this] { refresh(); });
        connect(&store, &Store::profileAboutToChange, this, &QDialog::reject);
        connect(now, &QPushButton::clicked, &controller, &Controller::synchronize);
        connect(pair, &QPushButton::clicked, this, [this] { connectAccount(); });
        connect(disable, &QPushButton::clicked, this, [this] {
            if (QMessageBox::question(this, tr("Disconnect playback sync?"),
                    tr("This removes saved credentials from this computer. Your server file is kept."),
                    QMessageBox::Yes | QMessageBox::No, QMessageBox::No) != QMessageBox::Yes)
                return;
            this->controller.disable();
            password->clear();
            pairing->clear();
        });
        connect(reset, &QPushButton::clicked, this, [this] {
            if (QMessageBox::question(this, tr("Reset synced video positions?"),
                tr("Remove all synced video positions in this collection on this computer and your other devices? Podcasts will be kept."),
                QMessageBox::Yes | QMessageBox::No, QMessageBox::No) == QMessageBox::Yes)
                this->controller.resetWatch();
        });
        refresh();
    }

private:
    Controller &controller;
    Store &store;
    QLineEdit *directory = new QLineEdit;
    QLineEdit *user = new QLineEdit;
    QLineEdit *password = new QLineEdit;
    QLineEdit *pairing = new QLineEdit;
    QCheckBox *remember = new QCheckBox;
    QPushButton *pair = new QPushButton;
    QPushButton *now = new QPushButton;
    QPushButton *disable = new QPushButton;
    QPushButton *reset = new QPushButton;
    QLabel *status = label({});
    QGroupBox *conflicting = new QGroupBox;
    QComboBox *titles = new QComboBox;
    QComboBox *positions = new QComboBox;
    Document alternatives;
    bool populated = false;

    void connectAccount() {
        auto config = Config::parse({{"url", directory->text()}, {"username", user->text()},
                                     {"password", password->text()}, {"pairing", pairing->text()}});
        if (!config)
            return status->setText(tr("Enter an HTTPS folder, a valid username and a pairing key."));
        const auto previous = store.setting("syncCollection").toString();
        if (!previous.isEmpty() && previous != config->pairing.collection &&
            QMessageBox::question(this, tr("Switch collections?"),
                tr("Connecting to another collection replaces this profile’s sync records. Saved videos and server files will be kept."),
                QMessageBox::Yes | QMessageBox::No, QMessageBox::No) != QMessageBox::Yes)
            return;
        controller.pair(*config, remember->isChecked());
    }

    void updateChoices() {
        positions->clear();
        for (const auto &point : alternatives.value(titles->currentData().toString()))
            positions->addItem(display(point));
    }

    void refresh() {
        if (const auto &config = controller.configuration(); config && !populated) {
            if (directory->text().isEmpty() && user->text().isEmpty() && password->text().isEmpty() &&
                pairing->text().isEmpty()) {
                directory->setText(config->directory.toString(QUrl::FullyEncoded));
                user->setText(config->user);
                password->setText(config->password);
                pairing->setText(config->pairing.value());
            }
            populated = true;
        }
        const bool ready = !controller.busy() && !controller.privateMode();
        status->setText(controller.status());
        pair->setEnabled(ready);
        now->setEnabled(ready && controller.enabled());
        reset->setEnabled(ready && controller.enabled());
        disable->setEnabled(!controller.busy() && (controller.enabled() || controller.remembered()));
        conflicting->setEnabled(ready);
        const auto next = controller.conflicts();
        conflicting->setVisible(!next.isEmpty());
        if (!equivalent(alternatives, next)) {
            alternatives = next;
            titles->clear();
            QMap<QString, QString> names;
            for (const auto &item : store.items("history"))
                names.insert(Ledger::keyFor(item), item.title);
            for (const auto &id : alternatives.keys())
                titles->addItem(names.value(id, id), id);
            updateChoices();
        }
    }
};

}

}

namespace videre {

void installSync(App &app, QMainWindow &window) {
    auto *controller = new sync::Controller(app, &app);
    QObject::connect(&app, &App::windowRequested, &window, [&app, &window, controller](const QString &action) {
        if (action != "playback-sync")
            return;
        auto *dialog = new sync::Dialog(*controller, app.store(), &window);
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->open();
    });
}

}
