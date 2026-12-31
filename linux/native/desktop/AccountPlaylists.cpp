#include "AccountPlaylists.h"
#include "AccountHistory.h"

#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QLabel>
#include <QLineEdit>
#include <QPushButton>
#include <QRegularExpression>
#include <QVBoxLayout>

#include <utility>

namespace videre {
namespace {

bool validId(const QString &id) {
    static const QRegularExpression format(R"(\A[A-Za-z0-9_-]{1,128}\z)");
    return format.match(id).hasMatch();
}

bool accountPlaylist(const MediaItem &item, const QString &instanceId) {
    return item.kind == Kind::Playlist && item.extra.value("authenticated").toBool()
        && item.instanceId == instanceId && validId(item.id);
}

bool remoteTrack(const MediaItem &item, const QString &instanceId) {
    return remoteVideo(item) && (item.isPublic || item.instanceId == instanceId);
}

class PlaylistDialog final : public QDialog {
public:
    PlaylistDialog(App &app, const Instance &instance, QWidget *parent)
        : QDialog(parent), app_(app), instanceId_(instance.id) {
        setAttribute(Qt::WA_DeleteOnClose);
        setObjectName("accountPlaylistDialog");
        auto *layout = new QVBoxLayout(this);
        auto *account = new QLabel;
        account->setTextFormat(Qt::PlainText);
        account->setWordWrap(true);
        const auto server = instance.url.toDisplayString(QUrl::RemoveUserInfo | QUrl::RemoveQuery | QUrl::RemoveFragment);
        account->setText(tr("Account on %1").arg(server));
        layout->addWidget(account);
        message_->setTextFormat(Qt::PlainText);
        message_->setWordWrap(true);
        layout->addWidget(message_);
        form_->setRowWrapPolicy(QFormLayout::WrapLongRows);
        layout->addLayout(form_);
        auto *buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
        accept_->setObjectName("confirmPlaylistAction");
        accept_->setAutoDefault(false);
        buttons->addButton(accept_, QDialogButtonBox::AcceptRole);
        buttons->button(QDialogButtonBox::Cancel)->setDefault(true);
        layout->addWidget(buttons);
        connect(buttons, &QDialogButtonBox::accepted, this, &QDialog::accept);
        connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::reject);
        connect(&app.store(), &Store::profileAboutToChange, this, &QDialog::reject);
        connect(&app.store(), &Store::instancesChanged, this, &QDialog::reject);
        connect(&app, &App::accountSessionChanged, this, [this](const QString &id) {
            if (id == instanceId_)
                reject();
        });
        connect(this, &QDialog::finished, this, [this] {
            if (pending_)
                app_.cancel(std::exchange(pending_, 0));
        });
    }

    void createPlaylist() {
        setWindowTitle(tr("New account playlist"));
        message_->setText(tr("The new playlist will be private."));
        auto *title = new QLineEdit;
        title->setObjectName("accountPlaylistTitle");
        form_->addRow(tr("Playlist name"), title);
        accept_->setText(tr("Create"));
        accept_->setDefault(true);
        accept_->setEnabled(false);
        action = {AccountOperation::CreatePlaylist, {}, {}};
        connect(title, &QLineEdit::textChanged, this, [this](const QString &text) {
            action.value = text.trimmed();
            accept_->setEnabled(!action.value.isEmpty());
        });
    }

    void choosePlaylist(const MediaItem &track) {
        setWindowTitle(tr("Add to account playlist"));
        message_->setText(tr("Loading account playlists…"));
        auto *lists = new QComboBox;
        lists->setObjectName("accountPlaylistSelection");
        lists->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        lists->setMinimumContentsLength(24);
        form_->addRow(tr("Playlist"), lists);
        accept_->setText(tr("Add"));
        accept_->setEnabled(false);
        action = {AccountOperation::AddToPlaylist, {}, track.id};
        connect(lists, &QComboBox::currentIndexChanged, this, [this, lists] {
            action.id = lists->currentData().toString();
            accept_->setEnabled(!action.id.isEmpty());
        });
        Query query;
        query.type = QueryType::Playlist;
        query.instanceId = instanceId_;
        query.options["authenticated"] = true;
        pending_ = app_.query(query);
        connect(&app_, &App::queryFinished, this, [this, lists, title = label(track)](quint64 id, const Result &result) {
            if (!pending_ || id != pending_)
                return;
            pending_ = 0;
            if (!result.error.isEmpty()) {
                message_->setText(result.error);
                return;
            }
            if (result.instanceId != instanceId_) {
                message_->setText(tr("Could not verify account playlists."));
                return;
            }
            for (const auto &item : result.items) {
                if (accountPlaylist(item, instanceId_))
                    lists->addItem(tr("%1 (%2)").arg(label(item), item.id), item.id);
            }
            if (!lists->count()) {
                message_->setText(tr("Create an account playlist first under Playlists → View on account."));
                return;
            }
            message_->setText(tr("Add “%1” to the selected playlist?").arg(title));
        });
    }

    void confirmRemoval(const MediaItem &playlist, const MediaItem *track) {
        setWindowTitle(track ? tr("Remove from account playlist") : tr("Delete account playlist"));
        const auto list = tr("%1 (%2)").arg(label(playlist), playlist.id);
        message_->setText(track ? tr("Remove “%1” from “%2” on this account?").arg(label(*track), list)
                                : tr("Delete “%1” from this account? This cannot be undone.").arg(list));
        accept_->setText(track ? tr("Remove") : tr("Delete"));
        const auto operation = track ? AccountOperation::RemoveFromPlaylist : AccountOperation::DeletePlaylist;
        const auto index = track ? track->extra.value("indexId").toString() : QString();
        action = {operation, playlist.id, index};
    }

    AccountAction action{};

    void accept() override {
        if (accept_->isEnabled())
            QDialog::accept();
    }

private:
    QString label(const MediaItem &item) const {
        const auto text = item.title.isEmpty() ? item.id : item.title.simplified();
        return fontMetrics().elidedText(text, Qt::ElideRight, parentWidget()->window()->width());
    }

    App &app_;
    QString instanceId_;
    QFormLayout *form_ = new QFormLayout;
    QLabel *message_ = new QLabel;
    QPushButton *accept_ = new QPushButton;
    quint64 pending_ = 0;
};

}

AccountPlaylists::AccountPlaylists(App &app, QWidget *parent)
    : QObject(parent), app_(app), parent_(parent) {}

bool AccountPlaylists::handle(const QString &action, const MediaItem &item, const MediaItem &playlist) {
    const bool create = action == "account-playlist-create";
    const bool add = action == "account-playlist-add";
    const bool remove = action == "account-playlist-remove";
    const bool erase = action == "account-playlist-delete";
    if (!create && !add && !remove && !erase)
        return false;
    const auto instances = app_.store().instances();
    auto &service = AccountActions::forApp(app_);
    const auto target = instances.isEmpty() ? std::nullopt : service.capture(instances.first().id);
    if (!target) {
        app_.notice(tr("Sign in to this account first."));
        return true;
    }
    const auto id = target->instanceId;
    if ((erase && !accountPlaylist(item, id)) || ((add || remove) && !remoteTrack(item, id))
        || (remove && (!accountPlaylist(playlist, id) || item.instanceId != id
                       || !validId(item.extra.value("indexId").toString())))) {
        app_.notice(tr("This item is unavailable for the selected account."));
        return true;
    }
    auto *dialog = new PlaylistDialog(app_, instances.first(), parent_);
    if (create)
        dialog->createPlaylist();
    else if (add)
        dialog->choosePlaylist(item);
    else if (remove)
        dialog->confirmRemoval(playlist, &item);
    else
        dialog->confirmRemoval(item, nullptr);
    const auto current = [this, profile = app_.store().profileId(), target = *target] {
        return app_.store().profileId() == profile && AccountActions::forApp(app_).capture(target.instanceId) == target;
    };
    connect(dialog, &QDialog::accepted, this, [this, dialog, current, target = *target] {
        if (!current())
            return;
        const auto request = dialog->action;
        AccountActions::forApp(app_).submit(target, request, this, [this, request, target, current](const QString &error) {
            if (!current())
                return;
            if (!error.isEmpty()) {
                app_.notice(error);
                return;
            }
            const bool created = request.operation == AccountOperation::CreatePlaylist;
            if (created)
                app_.notice(tr("Account playlist created"));
            else if (request.operation == AccountOperation::DeletePlaylist)
                app_.notice(tr("Account playlist deleted"));
            else
                app_.notice(tr("Account playlist updated"));
            emit changed(target.instanceId, created ? QString() : request.id);
        });
    });
    dialog->open();
    return true;
}

}
