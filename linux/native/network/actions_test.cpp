#include "network/account_client.h"
#include "network/accounts.h"
#include "network/actions.h"
#include "network/catalog.h"
#include "network/transport.h"

#include <QDateTime>
#include <QJsonDocument>
#include <QNetworkCookie>
#include <QNetworkCookieJar>
#include <QNetworkReply>
#include <QPointer>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>
#include <QUuid>
#include <algorithm>
#include <cstring>
#include <memory>

using namespace videre;

namespace {

class MemoryVault final : public SessionVault {
public:
    void request(Action action, const QString &profile, const QString &entry, const QByteArray &payload,
                 QObject *, Completion done) override {
        auto key = qMakePair(profile, entry);
        if (action == Action::Save)
            values.insert(key, payload);
        else if (action == Action::Remove)
            values.remove(key);
        done(true, action == Action::Read ? values.value(key) : QByteArray{});
    }

private:
    QMap<QPair<QString, QString>, QByteArray> values;
};

class Reply final : public QNetworkReply {
public:
    Reply(QNetworkAccessManager::Operation operation, const QNetworkRequest &request, QObject *parent)
        : QNetworkReply(parent) {
        setUrl(request.url());
        setRequest(request);
        setOperation(operation);
        open(ReadOnly | Unbuffered);
    }

    void respond(int status, const QByteArray &body = {}) {
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
        bytes = body;
        setFinished(true);
        emit finished();
    }

    void abort() override {
        if (isFinished())
            return;
        setError(OperationCanceledError, "Stopped");
        setFinished(true);
        emit finished();
    }

    qint64 bytesAvailable() const override { return bytes.size() + QNetworkReply::bytesAvailable(); }

private:
    qint64 readData(char *data, qint64 length) override {
        if (bytes.isEmpty())
            return -1;
        const auto count = std::min<qint64>(length, bytes.size());
        std::memcpy(data, bytes.constData(), count);
        bytes.remove(0, count);
        return count;
    }
    QByteArray bytes;
};

struct Recording {
    bool holdReads = false;
    int writes = 0;
    QPointer<Reply> pending;
    QByteArray body;
};

class Client final : public AccountClient {
public:
    Client(const Instance &instance, QObject *parent, Recording &recording)
        : AccountClient(instance, parent), recording(recording) {}

private:
    QNetworkReply *createRequest(Operation operation, const QNetworkRequest &request,
                                 QIODevice *data) override {
        auto *reply = new Reply(operation, request, this);
        if (operation == GetOperation && !recording.holdReads) {
            QTimer::singleShot(0, reply, [reply] { reply->respond(200, "[]"); });
            return reply;
        }
        recording.pending = reply;
        if (operation != GetOperation) {
            ++recording.writes;
            recording.body = data ? data->readAll() : QByteArray{};
        }
        return reply;
    }
    Recording &recording;
};

struct Fixture {
    QTemporaryDir root;
    Store store{root.path()};
    App app{store};
    MemoryVault vault;
    Recording recording;
    const Instance selected{"selected", "Selected", QUrl("https://site.example:8443/prefix"), {}};
    std::unique_ptr<Accounts> accounts;
    AccountActions &actions = AccountActions::forApp(app);
    QStringList results;

    Fixture() {
        store.setInstances(
            {{"other", "Other", QUrl("https://other.example"), {{"watchBackup", 1}}}, selected});
        AccountClient source(selected);
        auto link = selected.url;
        link.setPath(link.path() + "/login");
        link.setQuery("type=invidious");
        QNetworkCookie cookie("SID", QUuid::createUuid().toByteArray(QUuid::WithoutBraces));
        cookie.setSecure(true);
        cookie.setHttpOnly(true);
        cookie.setPath("/");
        cookie.setExpirationDate(QDateTime::currentDateTimeUtc().addDays(1));
        source.cookieJar()->setCookiesFromUrl({cookie}, link);
        {
            RememberedSessions saved(store, vault);
            saved.update(store.instances());
            saved.remember(selected, source.savedSession());
        }
        accounts = std::make_unique<Accounts>(store, nullptr, vault,
                                              [this](const Instance &instance, QObject *parent) {
                                                  return new Client(instance, parent, recording);
                                              });
        installAccountActions(app, *accounts);
    }

    void submit(const AccountTarget &target, const AccountAction &action, QObject *context = nullptr) {
        actions.submit(target, action, context ? context : &app,
                       [this](const QString &message) { results.append(message); });
    }
};

}

class ActionsTest final : public QObject {
    Q_OBJECT
private slots:
    void accountReadsStayPrivate() {
        Fixture f;
        QTRY_VERIFY(f.actions.capture(f.selected.id).has_value());
        auto *client = f.accounts->authenticatedClient(f.selected);
        QVERIFY(client);
        QVERIFY(!f.accounts->authenticatedClient(f.accounts->instance("other")));
        auto changed = f.selected;
        changed.url.setPort(443);
        QVERIFY(!f.accounts->authenticatedClient(changed));
        f.recording.holdReads = true;
        Transport transport;
        struct Case {
            QueryType type;
            QString id;
            QJsonObject options;
            QString endpoint;
            QByteArray data;
            QString expected;
        };
        const QList<Case> cases{
            {QueryType::Feed,
             {},
             {},
             "feed",
             R"({"videos":[{"videoId":"abcdefghijk","title":"Video","isListed":true}]})",
             "abcdefghijk"},
            {QueryType::Feed, {}, {{"tab", "history"}}, "history", R"(["abcdefghijk"])", "abcdefghijk"},
            {QueryType::Subscriptions,
             {},
             {},
             "subscriptions",
             R"([{"authorId":"UCexample","author":"Channel"}])",
             "UCexample"},
            {QueryType::Playlist,
             {},
             {{"authenticated", true}},
             "playlists",
             R"([{"playlistId":"IVPtest","title":"List","privacy":"public"}])",
             "IVPtest"},
            {QueryType::Playlist,
             "IVPtest",
             {{"authenticated", true}},
             "playlists/IVPtest",
             R"({"playlistId":"IVPtest","title":"List","videos":[{"videoId":"abcdefghijk","title":"Song","isListed":true,"indexId":"one"}]})",
             "abcdefghijk"}};
        quint64 id = 0;
        for (const auto &entry : cases) {
            Query query;
            query.type = entry.type;
            query.id = entry.id;
            query.instanceId = f.selected.id;
            query.options = entry.options;
            const auto request = catalog::request(query, "US", "en");
            QVERIFY(request.authenticated && request.error.isEmpty());
            QUrl url = f.selected.url;
            url.setPath(url.path() + request.relative.path());
            url.setQuery(request.relative.query(QUrl::FullyEncoded), QUrl::StrictMode);
            QList<Response> replies;
            transport.get(++id, *client, f.selected, url, {}, request.authenticated, false,
                          Transport::deadlineMs,
                          [&](quint64, const Response &response) { replies.append(response); });
            auto *reply = f.recording.pending.data();
            QVERIFY(reply && reply->isRunning());
            QCOMPARE(reply->operation(), QNetworkAccessManager::GetOperation);
            QCOMPARE(reply->url().adjusted(QUrl::RemoveQuery),
                     QUrl("https://site.example:8443/prefix/api/v1/auth/" + entry.endpoint));
            QCOMPARE(reply->request().attribute(QNetworkRequest::RedirectPolicyAttribute).toInt(),
                     int(QNetworkRequest::ManualRedirectPolicy));
            reply->respond(200, entry.data);
            QCOMPARE(replies.size(), 1);
            QVERIFY(replies.first().error.isEmpty());
            const auto result =
                catalog::parse(query, f.selected, QJsonDocument::fromJson(replies.first().body));
            QVERIFY(result.error.isEmpty());
            QVERIFY(result.extra.value("restricted").toBool());
            QCOMPARE(result.instanceId, f.selected.id);
            QCOMPARE(result.items.size(), 1);
            const auto &item = result.items.first();
            QCOMPARE(item.id, entry.expected);
            QCOMPARE(item.instanceId, f.selected.id);
            QVERIFY(!item.isPublic);
            QVERIFY(item.extra.value("authenticated").toBool());
            if (!query.id.isEmpty())
                QCOMPARE(item.extra.value("indexId").toString(), "one");
        }
        QCOMPARE(f.recording.writes, 0);
    }

    void incognitoCancelsAccountRead() {
        Fixture f;
        QTRY_VERIFY(f.actions.capture(f.selected.id).has_value());
        auto *client = f.accounts->authenticatedClient(f.selected);
        QVERIFY(client);
        f.recording.holdReads = true;
        Transport transport;
        QList<Response> replies;
        const QUrl feed("https://site.example:8443/prefix/api/v1/auth/feed");
        transport.get(1, *client, f.selected, feed, {}, true, false, Transport::deadlineMs,
                      [&](quint64, const Response &response) { replies.append(response); });
        QVERIFY(f.recording.pending && f.recording.pending->isRunning());
        f.store.setSetting("incognito", true);
        QVERIFY(!f.actions.capture(f.selected.id));
        QVERIFY(!f.accounts->authenticatedClient(f.selected));
        QVERIFY(f.recording.pending && f.recording.pending->isFinished());
        QCOMPARE(replies.size(), 1);
        QVERIFY(!replies.first().error.isEmpty());
        QVERIFY(replies.first().body.isEmpty());
        QVERIFY(!replies.first().retryable);
        QCOMPARE(f.recording.writes, 0);
    }

    void signedInActions() {
        Fixture f;
        QTRY_VERIFY(f.actions.capture("selected").has_value());
        QVERIFY(!f.actions.capture(""));
        QVERIFY(!f.actions.capture("other"));
        QCOMPARE(f.recording.writes, 0);
        const auto target = *f.actions.capture("selected");
        using enum AccountOperation;
        using Manager = QNetworkAccessManager;
        struct Case {
            AccountAction action;
            Manager::Operation method;
            QString path;
            QJsonObject body{};
            QByteArray response{};
        };
        const QList<Case> cases{
            {{Subscribe, "UCexample", {}}, Manager::PostOperation, "subscriptions/UCexample"},
            {{Unsubscribe, "UCexample", {}}, Manager::DeleteOperation, "subscriptions/UCexample"},
            {{CreatePlaylist, {}, "  Fixture  "},
             Manager::PostOperation,
             "playlists",
             {{"title", "Fixture"}, {"privacy", "private"}},
             R"({"playlistId":"IVPtest","privacy":"private"})"},
            {{AddToPlaylist, "IVPtest", "abcdefghijk"},
             Manager::PostOperation,
             "playlists/IVPtest/videos",
             {{"videoId", "abcdefghijk"}},
             R"({"videoId":"abcdefghijk","indexId":"one"})"},
            {{RemoveFromPlaylist, "IVPtest", "one"},
             Manager::DeleteOperation,
             "playlists/IVPtest/videos/one"},
            {{DeletePlaylist, "IVPtest", {}}, Manager::DeleteOperation, "playlists/IVPtest"},
            {{AddHistory, "abcdefghijk", {}}, Manager::PostOperation, "history/abcdefghijk"},
            {{RemoveHistory, "abcdefghijk", {}}, Manager::DeleteOperation, "history/abcdefghijk"},
            {{ClearHistory, {}, {}}, Manager::DeleteOperation, "history"}};
        for (const auto &entry : cases) {
            f.submit(target, entry.action);
            auto *reply = f.recording.pending.data();
            QVERIFY(reply && reply->isRunning());
            QCOMPARE(reply->operation(), entry.method);
            QCOMPARE(reply->url(), QUrl("https://site.example:8443/prefix/api/v1/auth/" + entry.path));
            QCOMPARE(reply->request().attribute(QNetworkRequest::RedirectPolicyAttribute).toInt(),
                     int(QNetworkRequest::ManualRedirectPolicy));
            if (entry.body.isEmpty())
                QVERIFY(f.recording.body.isEmpty());
            else
                QCOMPARE(QJsonDocument::fromJson(f.recording.body).object(), entry.body);
            reply->respond(entry.response.isEmpty() ? 204 : 201, entry.response);
            QCOMPARE(f.results.size(), 1);
            QVERIFY(f.results.takeFirst().isEmpty());
        }
        QCOMPARE(f.recording.writes, cases.size());
    }

    void invalidActionsAndStaleTargets() {
        Fixture f;
        QTRY_VERIFY(f.actions.capture("selected").has_value());
        const auto target = *f.actions.capture("selected");
        using enum AccountOperation;
        for (const auto &action : QList<AccountAction>{{ClearHistory, "ignored", {}},
                                                       {Subscribe, "../auth", {}},
                                                       {Unsubscribe, "UC?id", {}},
                                                       {CreatePlaylist, {}, " "},
                                                       {AddToPlaylist, "local:test", "abcdefghijk"},
                                                       {AddToPlaylist, "IVP", "device:song"},
                                                       {RemoveFromPlaylist, "IVP", ""},
                                                       {DeletePlaylist, "list/other", {}},
                                                       {RemoveHistory, "invalid", {}},
                                                       {AddHistory, "abcdefghijk", "extra"}}) {
            f.submit(target, action);
            QCOMPARE(f.results.size(), 1);
            QVERIFY(!f.results.takeFirst().isEmpty());
        }
        auto wrong = target;
        wrong.url = QUrl("https://other.example");
        f.submit(wrong, {ClearHistory, {}, {}});
        f.store.setSetting("network/language", "fr");
        f.submit(target, {ClearHistory, {}, {}});
        QCOMPARE(f.results.size(), 2);
        QVERIFY(!f.results.contains(QString{}));
        QCOMPARE(f.recording.writes, 0);
    }

    void acceptsEmptyConfirmedWrites() {
        Fixture f;
        QTRY_VERIFY(f.actions.capture("selected").has_value());
        const auto target = *f.actions.capture("selected");
        for (const int status : {200, 201, 204}) {
            f.submit(target, {AccountOperation::AddToPlaylist, "IVPtest", "abcdefghijk"});
            QVERIFY(f.recording.pending && f.recording.pending->isRunning());
            f.recording.pending->respond(status);
            QCOMPARE(f.results.size(), 1);
            QVERIFY(f.results.takeFirst().isEmpty());
        }
    }

    void missingSessionAfterConfirmation() {
        Fixture f;
        QTRY_VERIFY(f.actions.capture("selected").has_value());
        const auto target = *f.actions.capture("selected");
        auto *client = f.accounts->authenticatedClient(f.selected);
        QVERIFY(client);
        client->setCookieJar(new QNetworkCookieJar(client));
        f.submit(target, {AccountOperation::ClearHistory, {}, {}});
        QCOMPARE(f.recording.writes, 0);
        QCOMPARE(f.results.size(), 1);
        QVERIFY(!f.results.first().isEmpty());
    }

    void rejectsUnconfirmedRepliesWithoutRetry() {
        Fixture f;
        QTRY_VERIFY(f.actions.capture("selected").has_value());
        const auto target = *f.actions.capture("selected");
        const auto reject = [&](const AccountAction &action, int status, const QByteArray &body) {
            const auto previous = f.recording.writes;
            f.submit(target, action);
            QCOMPARE(f.recording.writes, previous + 1);
            f.recording.pending->respond(status, body);
            QCOMPARE(f.results.size(), 1);
            const auto message = f.results.takeFirst();
            QVERIFY(!message.isEmpty());
            QVERIFY(!message.contains("internal"));
            QCOMPARE(f.recording.writes, previous + 1);
        };
        using enum AccountOperation;
        const AccountAction create{CreatePlaylist, {}, "Test"};
        reject(create, 201, R"({"error":"internal","playlistId":"wrong"})");
        reject(create, 201, R"({"playlistId":"list","privacy":"public"})");
        reject(create, 204, {});
        reject(create, 201, R"({"playlistId":"list","success":false})");
        reject({AddToPlaylist, "list", "abcdefghijk"}, 201, R"({"videoId":"wrong"})");
        for (int status : {200, 302, 429, 500, 503, 401})
            reject({ClearHistory, {}, {}}, status, "<html>internal</html>");
    }

    void unrelatedSignInKeepsCurrentAction() {
        Fixture f;
        QTRY_VERIFY(f.actions.capture("selected").has_value());
        const auto target = *f.actions.capture("selected");
        f.submit(target, {AccountOperation::Subscribe, "UCexample", {}});
        QVERIFY(f.recording.pending && f.recording.pending->isRunning());
        emit f.accounts->sessionChanged("other", true);
        QVERIFY(f.actions.capture("selected") == target);
        QVERIFY(f.recording.pending && f.recording.pending->isRunning());
        f.recording.pending->respond(204);
        QCOMPARE(f.results.size(), 1);
        QVERIFY(f.results.first().isEmpty());
    }

    void cancellationAndProfileChange() {
        Fixture f;
        QTRY_VERIFY(f.actions.capture("selected").has_value());
        const auto target = *f.actions.capture("selected");
        const AccountAction action{AccountOperation::Subscribe, "UCexample", {}};
        {
            QObject context;
            f.submit(target, action, &context);
            QVERIFY(f.recording.pending && f.recording.pending->isRunning());
        }
        QVERIFY(f.recording.pending && f.recording.pending->isFinished());
        QVERIFY(f.results.isEmpty());
        f.submit(target, action);
        QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        QCOMPARE(f.results.size(), 1);
        QVERIFY(!f.results.first().isEmpty());
        f.submit(target, action);
        QCOMPARE(f.recording.writes, 2);
        QVERIFY(!f.actions.capture("selected"));
    }
};

QTEST_GUILESS_MAIN(ActionsTest)
#include "actions_test.moc"
