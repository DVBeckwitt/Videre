#include "network/actions.h"
#include "network/account_client.h"
#include "network/accounts.h"

#include <QJsonDocument>
#include <QNetworkCookie>
#include <QNetworkCookieJar>
#include <QNetworkReply>
#include <QPointer>
#include <QRegularExpression>
#include <utility>

namespace videre {
namespace {

struct Plan {
    QString path;
    bool remove = false;
    QByteArray body;
};

bool identifier(const QString &id) {
    static const QRegularExpression valid(R"(\A[A-Za-z0-9_-]{1,128}\z)");
    return valid.match(id).hasMatch();
}

bool videoId(const QString &id) { return id.size() == 11 && identifier(id); }

std::optional<Plan> plan(const AccountAction &action) {
    using enum AccountOperation;
    const auto &id = action.id;
    const auto &value = action.value;
    switch (action.operation) {
    case Subscribe:
    case Unsubscribe:
        if (identifier(id) && value.isEmpty())
            return Plan{"subscriptions/" + id, action.operation == Unsubscribe, {}};
        break;
    case CreatePlaylist: {
        const auto title = value.trimmed();
        if (!id.isEmpty() || title.isEmpty() || title.contains(QChar::Null))
            break;
        const QJsonObject playlist{{"title", title}, {"privacy", "private"}};
        return Plan{"playlists", false, QJsonDocument(playlist).toJson(QJsonDocument::Compact)};
    }
    case DeletePlaylist:
        if (identifier(id) && value.isEmpty())
            return Plan{"playlists/" + id, true, {}};
        break;
    case AddToPlaylist:
        if (identifier(id) && videoId(value)) {
            const QJsonObject recording{{"videoId", value}};
            return Plan{"playlists/" + id + "/videos", false,
                        QJsonDocument(recording).toJson(QJsonDocument::Compact)};
        }
        break;
    case RemoveFromPlaylist:
        if (identifier(id) && identifier(value))
            return Plan{"playlists/" + id + "/videos/" + value, true, {}};
        break;
    case AddHistory:
    case RemoveHistory:
        if (videoId(id) && value.isEmpty())
            return Plan{"history/" + id, action.operation == RemoveHistory, {}};
        break;
    case ClearHistory:
        if (id.isEmpty() && value.isEmpty())
            return Plan{"history", true, {}};
        break;
    }
    return std::nullopt;
}

bool confirmed(const AccountAction &action, QNetworkReply &reply) {
    const auto status = reply.attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    if (reply.error() != QNetworkReply::NoError || (status != 200 && status != 201 && status != 204) ||
        (reply.readBufferSize() > 0 && reply.bytesAvailable() >= reply.readBufferSize()) ||
        reply.hasRawHeader("Retry-After") || reply.hasRawHeader("WWW-Authenticate") ||
        reply.hasRawHeader("Proxy-Authenticate") ||
        reply.rawHeader("Content-Type").toLower().contains("html"))
        return false;
    const auto bytes = reply.readAll().trimmed();
    if (bytes.isEmpty())
        return action.operation != AccountOperation::CreatePlaylist &&
               (status != 201 || reply.operation() == QNetworkAccessManager::PostOperation);
    if (status == 204)
        return false;
    const auto result = QJsonDocument::fromJson(bytes).object();
    if (result.contains("error") || result.contains("errorCode") ||
        (result.contains("success") && !result.value("success").toBool()))
        return false;
    if (action.operation == AccountOperation::CreatePlaylist)
        return identifier(result.value("playlistId").toString()) &&
               (!result.contains("privacy") || result.value("privacy").toString() == "private");
    if (action.operation == AccountOperation::AddToPlaylist)
        return result.value("videoId").toString() == action.value &&
               (!result.contains("playlistId") || result.value("playlistId").toString() == action.id);
    return status == 200 && result.value("success").toBool();
}

class Writer final : public QObject {
public:
    Writer(App &app, Accounts &accounts) : QObject(&accounts), store(app.store()), accounts(accounts) {
        connect(&accounts, &Accounts::changed, this, [this] { invalidate({}); });
        connect(&accounts, &Accounts::sessionChanged, this, &Writer::invalidate);
    }

    std::optional<AccountTarget> capture(const QString &id) {
        if (id.isEmpty())
            return std::nullopt;
        const auto instance = accounts.instance(id);
        if (instance.id != id || instance.url.scheme() != "https" || !accounts.authenticatedClient(instance))
            return std::nullopt;
        auto revision = revisions.find(id);
        if (revision == revisions.end())
            revision = revisions.insert(id, ++sequence);
        return AccountTarget{id, revision.value(), store.profileId(), instance.url};
    }

    void submit(const AccountTarget &target, const AccountAction &action, QObject *context,
                AccountActions::Done done) {
        if (capture(target.instanceId) != target)
            return done(tr("The account changed. Select it again."));
        const auto requestPlan = plan(action);
        if (!requestPlan)
            return done(tr("Check the account action and selected item."));
        const auto instance = accounts.instance(target.instanceId);
        auto *client = accounts.authenticatedClient(instance);
        auto url = instance.url;
        url.setPath(url.path() + "/api/v1/auth/" + requestPlan->path);
        if (!client || client->cookieJar()->cookiesForUrl(url).isEmpty())
            return done(tr("Sign in again before making changes to this account."));
        QNetworkRequest request(url);
        request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
        request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
        request.setRawHeader("Accept", "application/json");
        request.setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
        const auto headers = accounts.headers(instance);
        for (auto it = headers.cbegin(); it != headers.cend(); ++it)
            request.setRawHeader(it.key(), it.value());
        auto *reply =
            requestPlan->remove ? client->deleteResource(request) : client->post(request, requestPlan->body);
        pending.insert(target.instanceId, reply);
        AccountClient::bound(reply);
        connect(context, &QObject::destroyed, reply, [reply] {
            if (reply->isRunning())
                reply->abort();
        });
        connect(reply, &QNetworkReply::finished, this,
                [this, reply, target, action, guard = QPointer<QObject>(context), done = std::move(done)] {
                    pending.remove(target.instanceId, reply);
                    reply->deleteLater();
                    if (!guard)
                        return;
                    if (capture(target.instanceId) != target)
                        return done(tr("The account changed. Refresh it to check the result."));
                    if (!confirmed(action, *reply))
                        return done(
                            tr("The instance did not confirm the change. Refresh before trying again."));
                    done({});
                });
    }

private:
    void invalidate(const QString &id) {
        const auto replies = id.isEmpty() ? pending.values() : pending.values(id);
        if (id.isEmpty()) {
            revisions.clear();
            pending.clear();
        } else {
            revisions.remove(id);
            pending.remove(id);
        }
        for (const auto &reply : replies)
            if (reply && reply->isRunning())
                reply->abort();
    }

    Store &store;
    Accounts &accounts;
    quint64 sequence = 0;
    QHash<QString, quint64> revisions;
    QMultiHash<QString, QPointer<QNetworkReply>> pending;
};

}

void installAccountActions(App &app, Accounts &accounts) {
    auto &actions = AccountActions::forApp(app);
    const QPointer<Writer> writer = new Writer(app, accounts);
    actions.capture = [writer](const QString &id) { return writer ? writer->capture(id) : std::nullopt; };
    actions.submit = [writer](const AccountTarget &target, const AccountAction &action, QObject *context,
                              AccountActions::Done done) {
        if (!context || !done)
            return;
        if (!writer)
            return done(QObject::tr("Sign in to this account first."));
        writer->submit(target, action, context, std::move(done));
    };
}

}
