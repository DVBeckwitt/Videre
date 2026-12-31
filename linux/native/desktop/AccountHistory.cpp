#include "AccountHistory.h"
#include "core/durable.h"

#include <QMessageBox>
#include <QPushButton>
#include <QRegularExpression>
#include <algorithm>
#include <utility>

namespace videre {

bool remoteVideo(const MediaItem &item) {
    static const QRegularExpression validId(R"(\A[A-Za-z0-9_-]{11}\z)");
    return (item.kind == Kind::Video || item.kind == Kind::Song) && item.id.size() == 11
        && !item.url.isLocalFile() && validId.match(item.id).hasMatch();
}

bool accountOriginAllowed(const MediaItem &item, const QString &instanceId) {
    return !instanceId.isEmpty() && (item.instanceId == instanceId || (item.isPublic && !restrictedPlaybackOrigin(item)));
}

bool matchesPinnedInstance(const QString &instanceId, const Result &result, const MediaItem &detail) {
    const auto matches = [&](const QString &id) { return id.isEmpty() || id == instanceId; };
    return !instanceId.isEmpty() && matches(result.instanceId) && matches(detail.instanceId)
        && std::all_of(result.items.cbegin(), result.items.cend(), [&](const MediaItem &item) {
               return matches(item.instanceId);
           });
}

AccountHistory::AccountHistory(App &app, QWidget *parent)
    : QObject(parent), app_(app), parent_(parent), actions_(AccountActions::forApp(app)) {
    connect(&app_, &App::queryFinished, this, &AccountHistory::receive);
    connect(&app_.store(), &Store::profileAboutToChange, this, &AccountHistory::reset);
    connect(&app_.store(), &Store::instancesChanged, this, &AccountHistory::reset);
    connect(&app_, &App::accountSessionChanged, this, [this](const QString &instanceId) {
        if (target_ && target_->instanceId == instanceId)
            reset();
    });
}

void AccountHistory::reset() {
    ++generation_;
    target_.reset();
    server_.clear();
    title_.clear();
    id_.clear();
    if (query_)
        app_.cancel(std::exchange(query_, 0));
    if (confirmation_)
        confirmation_->reject();
}

bool AccountHistory::current() const {
    return target_ && actions_.capture(target_->instanceId) == target_;
}

bool AccountHistory::handle(const QString &action, const MediaItem &item) {
    const bool subscription = action == "account-subscription" || action == "account-unsubscribe";
    const bool clear = action == "account-history-clear";
    if (!subscription && !clear && action != "account-history-add" && action != "account-history-remove")
        return false;
    if (target_) {
        app_.notice(tr("Finish the current account action first."));
        return true;
    }
    const bool channel = item.kind == Kind::Channel || item.kind == Kind::Artist;
    const bool video = remoteVideo(item);
    const bool creator = subscription && video;
    const auto id = creator ? item.authorId : item.id;
    if (!clear && ((!video && !(subscription && channel)) || item.url.isLocalFile() || id.trimmed().isEmpty())) {
        app_.notice(tr("This item cannot be used with an account."));
        return true;
    }
    const auto instances = app_.store().instances();
    if (!instances.isEmpty()) {
        if (!clear && !accountOriginAllowed(item, instances.first().id)) {
            app_.notice(tr("This item belongs to another account."));
            return true;
        }
        target_ = actions_.capture(instances.first().id);
    }
    if (!target_) {
        app_.notice(tr("Sign in to this account first."));
        return true;
    }
    server_ = instances.first().url.toDisplayString(QUrl::RemoveUserInfo | QUrl::RemoveQuery | QUrl::RemoveFragment);
    id_ = clear ? QString() : id;
    title_ = (creator ? item.author : item.title).simplified();
    if (title_.isEmpty())
        title_ = id_;
    title_ = parent_->fontMetrics().elidedText(title_, Qt::ElideRight, parent_->window()->width());
    if (action == "account-subscription") {
        Query query;
        query.type = QueryType::Subscriptions;
        query.instanceId = target_->instanceId;
        query_ = app_.query(query);
        app_.notice(tr("Checking account subscriptions…"));
    } else if (subscription) {
        confirm(AccountOperation::Unsubscribe);
    } else if (clear) {
        confirm(AccountOperation::ClearHistory);
    } else {
        confirm(action == "account-history-add" ? AccountOperation::AddHistory : AccountOperation::RemoveHistory);
    }
    return true;
}

void AccountHistory::receive(quint64 id, const Result &result) {
    if (!query_ || id != query_)
        return;
    query_ = 0;
    if (!current() || !result.error.isEmpty() || result.instanceId != target_->instanceId) {
        reset();
        app_.notice(result.error.isEmpty() ? tr("Could not verify account subscriptions.") : result.error);
        return;
    }
    const bool subscribed = std::any_of(result.items.cbegin(), result.items.cend(),
                                        [this](const MediaItem &channel) { return channel.id == id_; });
    confirm(subscribed ? AccountOperation::Unsubscribe : AccountOperation::Subscribe);
}

void AccountHistory::confirm(AccountOperation operation) {
    QString question;
    QString button;
    const bool subscription = operation == AccountOperation::Subscribe || operation == AccountOperation::Unsubscribe;
    switch (operation) {
    case AccountOperation::Subscribe:
        question = tr("Subscribe to “%1” on %2?").arg(title_, server_);
        button = tr("Subscribe");
        break;
    case AccountOperation::Unsubscribe:
        question = tr("Unsubscribe from “%1” on %2?").arg(title_, server_);
        button = tr("Unsubscribe");
        break;
    case AccountOperation::AddHistory:
        question = tr("Add “%1” to your watch history on %2?").arg(title_, server_);
        button = tr("Add");
        break;
    case AccountOperation::RemoveHistory:
        question = tr("Remove “%1” from your watch history on %2?").arg(title_, server_);
        button = tr("Remove");
        break;
    case AccountOperation::ClearHistory:
        question = tr("Permanently clear your entire watch history on %1?").arg(server_);
        button = tr("Clear account history");
        break;
    default:
        Q_UNREACHABLE();
    }
    auto *box = new QMessageBox(parent_);
    confirmation_ = box;
    box->setAttribute(Qt::WA_DeleteOnClose);
    box->setWindowTitle(subscription ? tr("Account subscriptions") : tr("Account history"));
    box->setTextFormat(Qt::PlainText);
    box->setText(question);
    box->setInformativeText(subscription ? tr("Local subscriptions will stay unchanged.")
                                         : tr("Local history will stay unchanged."));
    box->setStandardButtons(QMessageBox::Cancel | QMessageBox::Ok);
    box->button(QMessageBox::Ok)->setText(button);
    box->setDefaultButton(QMessageBox::Cancel);
    connect(box, &QDialog::finished, this, [this, operation, subscription, generation = generation_](int result) {
        confirmation_.clear();
        if (generation != generation_)
            return;
        if (result != QMessageBox::Ok || !current()) {
            reset();
            return;
        }
        const auto target = *target_;
        actions_.submit(target, {operation, id_, {}}, this, [this, target, subscription, generation](const QString &error) {
            if (generation != generation_)
                return;
            const bool valid = current();
            reset();
            if (!valid)
                return;
            if (!error.isEmpty()) {
                app_.notice(error);
                return;
            }
            app_.notice(subscription ? tr("Account subscriptions updated.") : tr("Account history updated."));
            emit changed(subscription ? "account-subscriptions" : "account-history", target.instanceId);
        });
    });
    box->open();
}

}
