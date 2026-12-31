#include "profiledialog.h"
#include "core/store.h"
#include "files.h"
#include "panel.h"
#include "profiles.h"

#include <QCheckBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFileDialog>
#include <QFutureWatcher>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QPushButton>
#include <QtConcurrentRun>

namespace videre::transfer {
namespace {

class ProfileDialog final : public QDialog {
public:
    ProfileDialog(Store &store, const QString &path, ProfileAction action, QWidget *parent)
        : QDialog(parent), store(store), active(store.profileId()), path(path),
          saving(action == ProfileAction::Save) {
        setAttribute(Qt::WA_DeleteOnClose);
        setWindowTitle(saving ? tr("Back up all profiles") : tr("Restore encrypted profiles"));
        fitDialog(*this, QSize(490, 490));
        auto *outer = new QVBoxLayout(this);
        auto *panel = new DialogPanel(outer);
        auto *layout = panel->content();
        layout->addWidget(paragraph(saving ? tr("Back up every profile’s supported settings, library, notes "
                                                "and histories. Anyone with the password "
                                                "can read them. Use 12 to 256 characters and keep the "
                                                "password safe. It cannot be recovered.")
                                           : tr("Review the profiles before restoring. Each will be added as "
                                                "a new profile. Your current profile "
                                                "and existing data will stay unchanged.")));
        layout->addWidget(paragraph(
            tr("Instances, accounts, login sessions, downloaded audio and local files are excluded.")));
        passwordBox = new QWidget(this);
        auto *fields = new QVBoxLayout(passwordBox);
        fields->setContentsMargins(0, 0, 0, 0);
        auto passwordField = [&](const QString &title) {
            auto *input = new QLineEdit;
            input->setAccessibleName(title);
            input->setPlaceholderText(title);
            input->setEchoMode(QLineEdit::Password);
            input->setMaxLength(maximumPasswordLength + 1);
            connect(input, &QLineEdit::textChanged, this, &ProfileDialog::checkPassword);
            fields->addWidget(input);
            return input;
        };
        password = passwordField(tr("Password"));
        if (saving)
            confirmation = passwordField(tr("Confirm password"));
        layout->addWidget(passwordBox);
        names = new QListWidget(this);
        names->setAccessibleName(tr("Profiles to restore"));
        names->setSelectionMode(QAbstractItemView::NoSelection);
        names->hide();
        layout->addWidget(names);
        status = paragraph({});
        layout->addWidget(status);
        notice = paragraph({});
        notice->hide();
        layout->addWidget(notice);
        skip = new QCheckBox(tr("Skip account and login data"), this);
        skip->hide();
        layout->addWidget(skip);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel, this);
        cancel = buttons->button(QDialogButtonBox::Cancel);
        proceed = buttons->addButton(saving ? tr("Back up profiles") : tr("Review profiles"),
                                     QDialogButtonBox::ActionRole);
        proceed->setEnabled(false);
        cancel->setAutoDefault(false);
        proceed->setAutoDefault(false);
        if (saving) {
            connect(password, &QLineEdit::returnPressed, this, [this] { confirmation->setFocus(); });
            connect(confirmation, &QLineEdit::returnPressed, proceed, &QPushButton::click);
        } else {
            connect(password, &QLineEdit::returnPressed, proceed, &QPushButton::click);
        }
        outer->addWidget(buttons);
        connect(&store, &Store::profileAboutToChange, this, &QDialog::reject);
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        connect(proceed, &QPushButton::clicked, this, &ProfileDialog::advance);
        connect(skip, &QCheckBox::toggled, proceed, &QPushButton::setEnabled);
        password->setFocus();
    }

private:
    Store &store;
    const QString active;
    const QString path;
    const bool saving;
    QWidget *passwordBox;
    QLineEdit *password;
    QLineEdit *confirmation = nullptr;
    QListWidget *names;
    QLabel *status;
    QLabel *notice;
    QCheckBox *skip;
    QPushButton *proceed;
    QPushButton *cancel;
    ProfileArchive archive;

    QLabel *paragraph(const QString &text) {
        auto *label = new QLabel(this);
        label->setTextFormat(Qt::PlainText);
        label->setText(text);
        label->setWordWrap(true);
        return label;
    }

    bool current() const { return isVisible() && store.profileId() == active; }

    void checkPassword() {
        const auto text = password->text();
        const bool tooShort = saving && text.size() < minimumPasswordLength;
        const bool tooLong = text.size() > maximumPasswordLength;
        const bool differs = saving && confirmation->text() != text;
        proceed->setEnabled(!text.isEmpty() && !tooShort && !tooLong && !differs);
        if (tooLong)
            status->setText(tr("Use at most 256 characters."));
        else if (!text.isEmpty() && tooShort)
            status->setText(tr("Use at least 12 characters."));
        else if (differs && !confirmation->text().isEmpty())
            status->setText(tr("The passwords do not match."));
        else
            status->clear();
    }

    void retry(const QString &error) {
        passwordBox->show();
        status->setText(error);
        password->setFocus();
    }

    void finish(const QString &message) {
        archive = {};
        names->hide();
        skip->hide();
        notice->hide();
        status->setText(message);
        proceed->hide();
        cancel->setText(tr("Close"));
        cancel->setDefault(true);
        cancel->setFocus();
    }

    void advance() {
        if (!current() || !proceed->isEnabled())
            return;
        if (!archive.profiles.isEmpty()) {
            if ((archive.accounts || archive.sessions) && !skip->isChecked())
                return;
            QString error;
            if (store.restoreProfiles(archive.profiles, &error))
                finish(tr("New profiles restored · %1. Choose a profile to open its library.")
                           .arg(archive.profiles.size()));
            else
                finish(error);
            return;
        }
        auto secret = password->text();
        password->clear();
        if (confirmation)
            confirmation->clear();
        passwordBox->hide();
        proceed->setEnabled(false);
        if (saving)
            save(std::move(secret));
        else
            read(std::move(secret));
    }

    void save(QString secret) {
        QJsonArray records;
        try {
            records = store.exportProfiles();
        } catch (const std::exception &) {
            retry(tr("Could not read the profile database."));
            return;
        }
        status->setText(tr("Preparing encrypted profiles…"));
        auto *watcher = new QFutureWatcher<BackupFile>(this);
        connect(watcher, &QFutureWatcher<BackupFile>::finished, this, [this, watcher] {
            watcher->deleteLater();
            if (!current())
                return;
            auto result = watcher->result();
            if (result.error.isEmpty() &&
                saveDocument(path, result.bytes, [this] { return current(); }, result.error)) {
                result.notices.prepend(tr("Encrypted backup saved."));
                finish(result.notices.join('\n'));
            } else {
                retry(result.error);
            }
        });
        watcher->setFuture(
            QtConcurrent::run([records = std::move(records), id = active, secret = std::move(secret)] {
                return saveProfiles(records, id, secret);
            }));
    }

    void read(QString secret) {
        status->setText(tr("Opening encrypted profiles…"));
        auto *watcher = new QFutureWatcher<ProfileArchive>(this);
        connect(watcher, &QFutureWatcher<ProfileArchive>::finished, this, [this, watcher] {
            watcher->deleteLater();
            if (!current())
                return;
            archive = watcher->result();
            if (!archive.error.isEmpty()) {
                retry(archive.error);
                return;
            }
            for (const auto &record : std::as_const(archive.profiles))
                names->addItem(record.toObject().value("name").toString());
            names->show();
            const bool excluded = archive.accounts || archive.sessions;
            if (excluded)
                archive.notices.prepend(tr("Accounts excluded · %1. Login sessions excluded · %2.")
                                            .arg(archive.accounts)
                                            .arg(archive.sessions));
            notice->setText(archive.notices.join('\n'));
            notice->setVisible(!archive.notices.isEmpty());
            status->setText(tr("New profiles to add · %1").arg(archive.profiles.size()));
            skip->setVisible(excluded);
            proceed->setText(tr("Restore profiles"));
            proceed->setEnabled(!excluded);
            cancel->setDefault(true);
            if (excluded)
                skip->setFocus();
        });
        watcher->setFuture(QtConcurrent::run([source = path, secret = std::move(secret)] {
            ProfileArchive failure;
            const auto data = readDocument(source, failure.error);
            return failure.error.isEmpty() ? openProfiles(data, secret) : failure;
        }));
    }
};
}

void chooseProfiles(Store &store, QWidget *parent, ProfileAction action) {
    auto selected = [&store, parent, action, active = store.profileId()](const QString &path) {
        if (parent->isVisible() && store.profileId() == active)
            (new ProfileDialog(store, path, action, parent))->open();
    };
    const auto filter = QObject::tr("Encrypted Videre profiles (*.json)");
    if (action == ProfileAction::Save) {
        chooseDestination(parent, "videre-profiles.json", filter, selected);
        return;
    }
    auto *chooser = new QFileDialog(parent, QObject::tr("Restore encrypted profiles"), {}, filter);
    chooser->setFileMode(QFileDialog::ExistingFile);
    chooser->setAttribute(Qt::WA_DeleteOnClose);
    QObject::connect(chooser, &QFileDialog::fileSelected, parent, selected);
    chooser->open();
}
}
