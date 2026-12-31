#include "windows.h"
#include "share.h"

#include <QClipboard>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QGuiApplication>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMainWindow>
#include <QMessageBox>
#include <QNetworkInterface>
#include <QPushButton>
#include <QVBoxLayout>
#include <QTabWidget>

namespace videre::mixes {
namespace {

QLabel *message(const QString &text) {
    auto *label = new QLabel(text);
    label->setWordWrap(true);
    label->setTextFormat(Qt::PlainText);
    return label;
}

void finish(QDialog *dialog, QVBoxLayout *layout) {
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
    QObject::connect(buttons, &QDialogButtonBox::rejected, dialog, &QDialog::reject);
    layout->addWidget(buttons);
}

class SavedQueues final : public QDialog {
    Q_DECLARE_TR_FUNCTIONS(SavedQueues)
    App &app;
    Store &store;
    const QString profile;
    QListWidget *list = new QListWidget;
    QLineEdit *name = new QLineEdit;
    QLabel *hint = message({});
    QPushButton *save = new QPushButton(tr("Save current queue"));
    QPushButton *resume = new QPushButton(tr("Resume"));
    QPushButton *rename = new QPushButton(tr("Rename"));
    QPushButton *remove = new QPushButton(tr("Delete…"));

    bool current() const {
        return profile == store.profileId() && !store.setting("incognito", false).toBool();
    }

    QString selected() const {
        return list->currentItem() ? list->currentItem()->data(Qt::UserRole).toString() : QString();
    }

    void reload(const QString &selectedId = {}) {
        list->clear();
        constexpr auto prefix = "namedQueue:";
        for (const auto &collection : store.collections()) {
            if (!collection.startsWith(prefix))
                continue;
            const auto header = store.items(collection, 1);
            if (header.isEmpty())
                continue;
            const auto &row = header.first();
            if (collection != prefix + row.id || row.kind != Kind::Playlist)
                continue;
            const auto size = row.extra.value("count").toInt();
            const auto at = row.extra.value("index").toInt() + 1;
            const auto seconds = row.extra.value("positionMs").toInteger() / 1000;
            const auto time = QString("%1:%2").arg(seconds / 60).arg(seconds % 60, 2, 10, QChar('0'));
            auto *entry = new QListWidgetItem(tr("%1   ·   %2 of %3   ·   %4").arg(row.title).arg(at).arg(size).arg(time), list);
            entry->setData(Qt::UserRole, row.id);
            entry->setData(Qt::UserRole + 1, row.title);
            if (row.id == selectedId)
                list->setCurrentItem(entry);
        }
        if (list->currentRow() < 0 && list->count())
            list->setCurrentRow(0);
        refresh();
    }

    void refresh() {
        const bool canSave = current() && app.canSaveQueue() && app.queue().size() <= maxSongs;
        const auto title = name->text().trimmed();
        save->setEnabled(canSave && validName(title, 512));
        const bool enabled = current() && !selected().isEmpty();
        resume->setEnabled(enabled);
        rename->setEnabled(enabled && validName(title, 512));
        remove->setEnabled(enabled);
        if (!canSave)
            hint->setText(tr("Start a non-private queue of up to %1 library or online items to save it.").arg(maxSongs));
        else
            hint->setText(tr("Save %1 items with their position, repeat and shuffle settings.").arg(app.queue().size()));
    }

    void persist(bool editing) {
        if (!current())
            return;
        auto queue = editing ? SavedQueue::read(store, selected()) : SavedQueue::capture(app, name->text());
        if (queue) {
            queue->name = name->text().trimmed();
            if (queue->save(store)) {
                name->clear();
                reload(queue->id);
                hint->setText(tr("Queue saved."));
                return;
            }
        }
        hint->setText(tr("This queue could not be saved. Check the name and the current queue."));
    }

    void play() {
        if (!current())
            return;
        const auto queue = SavedQueue::read(store, selected());
        if (queue && queue->resume(app))
            accept();
        else
            hint->setText(tr("This queue is no longer available."));
    }

public:
    SavedQueues(App &app, QWidget *parent)
        : QDialog(parent), app(app), store(app.store()), profile(store.profileId()) {
        setWindowTitle(tr("Saved queues"));
        resize(560, 420);
        auto *layout = new QVBoxLayout(this);
        layout->addWidget(hint);
        name->setMaxLength(512);
        name->setObjectName("queueName");
        name->setPlaceholderText(tr("Queue name"));
        name->setAccessibleName(tr("Queue name"));
        save->setObjectName("saveCurrentQueue");
        auto *edit = new QHBoxLayout;
        edit->addWidget(name, 1);
        edit->addWidget(save);
        layout->addLayout(edit);
        list->setObjectName("savedQueueList");
        list->setAccessibleName(tr("Saved queues"));
        layout->addWidget(list, 1);
        auto *actions = new QHBoxLayout;
        for (auto *button : {resume, rename, remove})
            actions->addWidget(button);
        layout->addLayout(actions);
        finish(this, layout);
        rename->setToolTip(tr("Enter a new name above, then rename the selected queue."));
        connect(name, &QLineEdit::textChanged, this, &SavedQueues::refresh);
        connect(list, &QListWidget::currentRowChanged, this, &SavedQueues::refresh);
        connect(list, &QListWidget::itemActivated, this, &SavedQueues::play);
        connect(save, &QPushButton::clicked, this, [this] { persist(false); });
        connect(rename, &QPushButton::clicked, this, [this] { persist(true); });
        connect(resume, &QPushButton::clicked, this, &SavedQueues::play);
        connect(remove, &QPushButton::clicked, this, [this] {
            const auto id = selected();
            if (!id.isEmpty() && QMessageBox::question(this, tr("Delete saved queue"),
                   tr("Delete this saved queue? Your media and current playback will be kept."),
                   QMessageBox::Yes | QMessageBox::Cancel, QMessageBox::Cancel) == QMessageBox::Yes && current()) {
                store.clear("namedQueue:" + id);
                reload();
            }
        });
        connect(&app, &App::queueChanged, this, &SavedQueues::refresh);
        reload();
    }
};

class ShareQueue final : public QDialog {
    Q_DECLARE_TR_FUNCTIONS(ShareQueue)
    SharedQueue sharing;
    QComboBox *network = new QComboBox;
    QLabel *address = message({});
    QLabel *code = message({});
    QListWidget *participants = new QListWidget;
    QPushButton *toggle = new QPushButton;
    QPushButton *copy = new QPushButton(tr("Copy invitation"));
    QPushButton *revoke = new QPushButton(tr("Remove guest"));

    void refresh() {
        const auto selected = participants->currentItem() ? participants->currentItem()->data(Qt::UserRole).toInt() : -1;
        participants->clear();
        for (const auto number : sharing.guests()) {
            auto *entry = new QListWidgetItem(tr("Guest %1").arg(number), participants);
            entry->setData(Qt::UserRole, number);
            if (selected == number)
                participants->setCurrentItem(entry);
        }
        const bool active = sharing.active();
        network->setEnabled(!active);
        toggle->setText(active ? tr("Stop sharing") : tr("Start sharing"));
        copy->setEnabled(sharing.canInvite());
        revoke->setEnabled(participants->currentRow() >= 0);
        code->setVisible(active);
        address->setText(active ? sharing.address() : tr("Sharing is off."));
        code->setText(sharing.canInvite() ? tr("Invitation code   %1").arg(sharing.code())
                                         : tr("Invitations expired. Stop and restart to invite new guests."));
    }

public:
    ShareQueue(App &app, QWidget *parent) : QDialog(parent), sharing(app) {
        setWindowTitle(tr("Share queue"));
        resize(530, 460);
        auto *layout = new QVBoxLayout(this);
        layout->addWidget(message(tr("Guests can search your music provider and add songs to this device. "
                                    "Use only on a trusted network. Invitations, searches and replies use unencrypted HTTP.")));
        network->setObjectName("sharingNetwork");
        network->setAccessibleName(tr("Network for sharing"));
        network->addItem(tr("This computer only"), "127.0.0.1");
        for (const auto &interface : QNetworkInterface::allInterfaces()) {
            if (!interface.flags().testFlag(QNetworkInterface::IsUp))
                continue;
            for (const auto &entry : interface.addressEntries()) {
                const auto ip = entry.ip();
                if (!ip.isLoopback() && SharedQueue::local(ip) && network->findData(ip.toString()) == -1)
                    network->addItem(interface.humanReadableName() + " · " + ip.toString(), ip.toString());
            }
        }
        auto *start = new QHBoxLayout;
        start->addWidget(network, 1);
        toggle->setObjectName("toggleQueueSharing");
        start->addWidget(toggle);
        layout->addLayout(start);
        address->setObjectName("sharingAddress");
        address->setTextInteractionFlags(Qt::TextSelectableByMouse | Qt::TextSelectableByKeyboard);
        layout->addWidget(address);
        auto font = code->font();
        font.setBold(true);
        code->setFont(font);
        code->setTextInteractionFlags(Qt::TextSelectableByMouse | Qt::TextSelectableByKeyboard);
        layout->addWidget(code);
        layout->addWidget(message(tr("Open the address in a browser and enter the code, or use the invitation link. "
                                    "Invitations last 10 minutes. Closing this window disconnects everyone.")));
        layout->addWidget(copy);
        layout->addWidget(new QLabel(tr("Connected guests")));
        participants->setAccessibleName(tr("Connected guests"));
        layout->addWidget(participants, 1);
        layout->addWidget(revoke);
        finish(this, layout);
        connect(toggle, &QPushButton::clicked, this, [this] {
            if (sharing.active())
                sharing.stop();
            else if (!sharing.start(QHostAddress(network->currentData().toString())))
                address->setText(tr("Could not start sharing. Check the selected network and try again."));
        });
        connect(copy, &QPushButton::clicked, this, [this] {
            if (sharing.canInvite())
                QGuiApplication::clipboard()->setText(sharing.invitation());
        });
        connect(participants, &QListWidget::currentRowChanged, this, [this](int row) {
            revoke->setEnabled(row >= 0);
        });
        connect(revoke, &QPushButton::clicked, this, [this] {
            if (auto *entry = participants->currentItem())
                sharing.revoke(entry->data(Qt::UserRole).toInt());
        });
        connect(&sharing, &SharedQueue::changed, this, &ShareQueue::refresh);
        connect(this, &QDialog::finished, &sharing, &SharedQueue::stop);
        refresh();
    }
};

}

QDialog *savedQueues(App &app, QWidget *parent) { return new SavedQueues(app, parent); }
QDialog *shareQueue(App &app, QWidget *parent) { return new ShareQueue(app, parent); }

}

namespace videre {

void installMixes(App &app, QMainWindow &window) {
    auto show = [&app, &window](const QString &kind, const QString &target) {
        if (app.store().setting("incognito", false).toBool()) {
            app.notice(QObject::tr("Leave private browsing to manage playlists or share a queue."));
            return;
        }
        if (auto *current = window.findChild<QDialog *>(kind, Qt::FindDirectChildrenOnly)) {
            if (kind == "playlist-tools") {
                if (auto *tabs = current->findChild<QTabWidget *>())
                    tabs->setCurrentIndex(target == "smart-playlists" ? 1 : 0);
            }
            current->showNormal();
            current->raise();
            current->activateWindow();
            return;
        }
        auto *dialog = kind == "saved-queues" ? mixes::savedQueues(app, &window)
                     : kind == "shared-queue" ? mixes::shareQueue(app, &window)
                     : mixes::playlistEditor(app, target, &window);
        dialog->setObjectName(kind);
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        QObject::connect(dialog, &QDialog::finished, dialog, [dialog] { dialog->setObjectName({}); });
        QObject::connect(&app.store(), &Store::profileAboutToChange, dialog, [dialog] {
            dialog->done(QDialog::Rejected);
        });
        QObject::connect(&app.store(), &Store::settingChanged, dialog, [dialog](const QString &key) {
            if (key == "incognito")
                dialog->done(QDialog::Rejected);
        });
        dialog->show();
    };
    QObject::connect(&app, &App::playlistToolsRequested, &window, [show](const QString &target) {
        show("playlist-tools", target);
    });
    QObject::connect(&app, &App::windowRequested, &window, [show](const QString &action) {
        if (action == "smart-playlists")
            show("playlist-tools", action);
        else if (action == "shared-queue" || action == "saved-queues")
            show(action, {});
    });
}

}
