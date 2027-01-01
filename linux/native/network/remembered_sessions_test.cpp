#include "core/app.h"
#include "core/store.h"
#include "network/account_client.h"
#include "network/accounts.h"
#include "network/network.h"
#include "network/provider.h"
#include "network/remembered_sessions.h"
#include "network/session_vault.h"
#include <QDateTime>
#include <QJsonDocument>
#include <QNetworkCookie>
#include <QNetworkCookieJar>
#include <QNetworkReply>
#include <QPointer>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>
#include <QUuid>
#include <algorithm>
#include <cstring>
#include <memory>
#include <utility>

using namespace videre;

namespace {
using Action = SessionVault::Action;

class MemoryVault final : public SessionVault {
    struct Work {
        Action action;
        QString profile;
        QString entry;
        QByteArray bytes;
        QPointer<QObject> context;
        Completion done;
    };

  public:
    QList<Work> queue;
    QMap<QPair<QString, QString>, QByteArray> entries;

    void request(Action action, const QString &profile, const QString &entry, const QByteArray &bytes,
                 QObject *context, Completion done) override {
        queue.append({action, profile, entry, bytes, context, std::move(done)});
    }

    bool finish(Action expected, bool success = true) {
        if (queue.isEmpty() || queue.first().action != expected)
            return false;
        auto work = queue.takeFirst();
        const auto key = qMakePair(work.profile, work.entry);
        QByteArray bytes;
        if (success) {
            switch (work.action) {
            case Action::Read:
                bytes = entries.value(key);
                break;
            case Action::Save:
                entries.insert(key, work.bytes);
                break;
            case Action::Remove:
                entries.remove(key);
                break;
            case Action::RemoveProfile:
                for (auto it = entries.begin(); it != entries.end();) {
                    if (it.key().first == work.profile)
                        it = entries.erase(it);
                    else
                        ++it;
                }
                break;
            }
        }
        if (work.context)
            work.done(success, bytes);
        return true;
    }
};

class VerificationReply final : public QNetworkReply {
  public:
    VerificationReply(QNetworkAccessManager::Operation operation, const QNetworkRequest &request, QObject *parent)
        : QNetworkReply(parent) {
        setRequest(request);
        setOperation(operation);
        setUrl(request.url());
        open(ReadOnly | Unbuffered);
    }

    void complete(int status, const QByteArray &body = "[]") {
        if (isFinished())
            return;
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
        setRawHeader("Content-Type", "application/json");
        data = body;
        setFinished(true);
        emit readyRead();
        emit finished();
    }

    void abort() override {
        if (isFinished())
            return;
        setError(OperationCanceledError, {});
        setFinished(true);
        emit finished();
    }

    qint64 bytesAvailable() const override { return data.size() + QNetworkReply::bytesAvailable(); }

  private:
    qint64 readData(char *destination, qint64 maximum) override {
        if (data.isEmpty())
            return -1;
        const auto size = std::min<qint64>(maximum, data.size());
        std::memcpy(destination, data.constData(), size);
        data.remove(0, size);
        return size;
    }
    QByteArray data;
};

struct Verification {
    QList<QNetworkRequest> requests;
    QPointer<VerificationReply> pending;
    QNetworkAccessManager::Operation expected = QNetworkAccessManager::GetOperation;
};

class FixtureClient final : public AccountClient {
  public:
    FixtureClient(const Instance &instance, QObject *parent, Verification &verification)
        : AccountClient(instance, parent), verification(verification) {}

  private:
    QNetworkReply *sendScopedRequest(Operation operation, const QNetworkRequest &request, QIODevice *) override {
        if (operation != verification.expected)
            QTest::qFail("Unexpected account operation", __FILE__, __LINE__);
        verification.requests.append(request);
        verification.pending = new VerificationReply(operation, request, this);
        return verification.pending;
    }

    Verification &verification;
};

QByteArray testPayload(const Instance &instance) {
    Verification verification;
    FixtureClient client(instance, nullptr, verification);
    auto login = instance.url;
    login.setPath(login.path() + "/login");
    login.setQuery("type=invidious");
    QNetworkCookie opaque("SID", QUuid::createUuid().toByteArray(QUuid::WithoutBraces));
    opaque.setSecure(true);
    opaque.setHttpOnly(true);
    opaque.setPath("/");
    opaque.setExpirationDate(QDateTime::currentDateTimeUtc().addDays(1));
    if (!client.cookieJar()->setCookiesFromUrl({opaque}, login))
        return {};
    return client.savedSession();
}

QByteArray testProviderKey() {
    return QByteArray("nvpn_") + QUuid::createUuid().toByteArray(QUuid::Id128);
}

class Fixture final {
  public:
    QTemporaryDir root;
    Store store{root.path()};
    MemoryVault vault;
    Instance account{"first", "First", QUrl("https://first.example/site"), {}};
    Verification verification;
    int clients = 0;
    QObject owner;
    QStringList verified;
    std::unique_ptr<RememberedSessions> registry;

    Fixture() {
        store.setInstances({account});
        start();
    }

    RememberedSessions::Factory factory() {
        return [this](const Instance &instance, QObject *parent) {
            ++clients;
            return new FixtureClient(instance, parent, verification);
        };
    }

    void start() {
        registry = std::make_unique<RememberedSessions>(store, vault, factory());
        QObject::connect(registry.get(), &RememberedSessions::verified, registry.get(),
                         [this](const Instance &instance, AccountClient *client) {
                             client->setParent(&owner);
                             verified.append(instance.id);
                         });
        registry->update(store.instances());
    }

    void useProvider(const QUrl &base = QUrl("https://invidious.nerdvpn.de")) {
        account.url = base;
        store.setInstances({account});
        registry->update(store.instances());
    }

    bool save() {
        const auto bytes = testPayload(account);
        if (bytes.isEmpty())
            return false;
        registry->remember(account, bytes);
        return vault.finish(Action::Save) && registry->remembered(account.id);
    }

    bool switchTo(const QString &id) {
        if (!store.switchProfile(id))
            return false;
        registry->update(store.instances());
        return true;
    }
};
}

class RememberedSessionsTest final : public QObject {
    Q_OBJECT

  private slots:
    void queuedRestoreObeysRequestDeadline_data() {
        QTest::addColumn<bool>("provider");
        QTest::newRow("signed-in subscriptions") << false;
        QTest::newRow("provider listing") << true;
    }

    void queuedRestoreObeysRequestDeadline() {
        QFETCH(bool, provider);
        Fixture f;
        if (provider) {
            f.useProvider();
            f.registry->remember(f.account, testProviderKey());
            QVERIFY(f.vault.finish(Action::Save));
        } else {
            QVERIFY(f.save());
        }
        f.registry.reset();
        App app(f.store);
        constexpr int requestBudgetMs = 100;
        installNetworkWithVault(app, f.vault, requestBudgetMs);
        QCOMPARE(f.vault.queue.size(), 1);
        QSignalSpy results(&app, &App::queryFinished);
        Query query;
        query.type = provider ? QueryType::Popular : QueryType::Subscriptions;
        query.instanceId = f.account.id;
        const auto cancelled = app.query(query);
        const auto active = app.query(query);
        QTimer::singleShot(0, &app, [&] { app.cancel(cancelled); });
        QVERIFY(results.wait());
        QCOMPARE(results.size(), 1);
        QCOMPARE(results.first().first().toULongLong(), active);
        QVERIFY(results.first().at(1).value<Result>().error.contains("desktop keyring"));
        QVERIFY(f.vault.finish(Action::Read, false));
        QCoreApplication::processEvents();
        QCOMPARE(results.size(), 1);
        QVERIFY(f.vault.queue.isEmpty());
    }

    void saveThenRestoreOnce() {
        Fixture f;
        QVERIFY(f.vault.queue.isEmpty());
        QVERIFY(!f.registry->remembered(f.account.id));
        const auto bytes = testPayload(f.account);
        QVERIFY(!bytes.isEmpty());
        const auto before = f.store.exportProfile();
        f.registry->remember(f.account, bytes);
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(f.vault.finish(Action::Save));
        QVERIFY(f.registry->remembered(f.account.id));
        QVERIFY(f.store.setting("hasAccountSessions").toBool());
        QVERIFY(f.store.exportProfile() == before);
        const auto saved = f.store.setting("accountSessionBindings").toMap();
        QCOMPARE(saved.keys(), QStringList{f.account.id});
        const auto bindings = QJsonDocument::fromVariant(saved).toJson();
        QVERIFY(!bindings.contains(bytes));
        QVERIFY(!bindings.contains(bytes.toBase64()));
        QVERIFY(f.verification.requests.isEmpty());
        f.start();
        f.registry->update(f.store.instances());
        QVERIFY(f.registry->pending(f.account.id));
        QCOMPARE(f.vault.queue.size(), 1);
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(f.verification.pending);
        QVERIFY(f.verified.isEmpty());
        QCOMPARE(f.verification.requests.size(), 1);
        const auto url = f.verification.requests.first().url();
        QCOMPARE(url.host(), f.account.url.host());
        QCOMPARE(url.scheme(), "https");
        QCOMPARE(url.path(), "/site/api/v1/auth/subscriptions");
        f.verification.pending->complete(200);
        QCOMPARE(f.verified, QStringList{f.account.id});
        QVERIFY(!f.registry->pending(f.account.id));
        f.registry->update(f.store.instances());
        QVERIFY(f.vault.queue.isEmpty());
        f.registry->forget(f.account.id);
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(f.vault.finish(Action::Remove));
        QVERIFY(f.vault.entries.isEmpty());
        f.start();
        QVERIFY(f.vault.queue.isEmpty());
    }

    void nonpersistentAndPrivateSignInsDoNotUseKeyring() {
        Fixture f;
        f.registry->remember(f.account, {});
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(f.vault.queue.isEmpty());
        f.store.setSetting("incognito", true);
        const auto bytes = testPayload(f.account);
        QVERIFY(!bytes.isEmpty());
        f.registry->remember(f.account, bytes);
        QVERIFY(!f.registry->pending(f.account.id));
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(f.vault.queue.isEmpty());
    }

    void keyringFailureNeverEnablesRestoration() {
        Fixture f;
        const auto bytes = testPayload(f.account);
        QVERIFY(!bytes.isEmpty());
        f.registry->remember(f.account, bytes);
        QVERIFY(f.vault.finish(Action::Save, false));
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(!f.store.setting("hasAccountSessions", false).toBool());
        QVERIFY(!f.registry->pending(f.account.id));
        QVERIFY(!f.registry->status(f.account.id).isEmpty());
        f.start();
        QVERIFY(f.vault.queue.isEmpty());
        QVERIFY(f.verification.requests.isEmpty());
    }

    void lateSaveCannotUndoForget() {
        Fixture f;
        const auto bytes = testPayload(f.account);
        QVERIFY(!bytes.isEmpty());
        f.registry->remember(f.account, bytes);
        QVERIFY(f.registry->pending(f.account.id));
        f.registry->forget(f.account.id);
        QVERIFY(f.vault.finish(Action::Save));
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(f.vault.finish(Action::Remove));
        QVERIFY(f.vault.entries.isEmpty());
        f.start();
        QVERIFY(f.vault.queue.isEmpty());
    }

    void deletingProfileWhileSavingStillCleansUpAfterFailedRemove() {
        Fixture f;
        const auto original = f.store.profileId();
        const auto other = f.store.addProfile("Other");
        const auto bytes = testPayload(f.account);
        QVERIFY(!bytes.isEmpty());
        f.registry->remember(f.account, bytes);
        QVERIFY(f.registry->pending(f.account.id));
        QVERIFY(f.store.setting("hasAccountSessions").toBool());
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(f.switchTo(other));
        QVERIFY(f.store.removeProfile(original));
        QVERIFY(f.vault.finish(Action::Save));
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(f.vault.finish(Action::Remove, false));
        QCOMPARE(f.vault.entries.size(), 1);
        QVERIFY(f.vault.finish(Action::RemoveProfile));
        QVERIFY(f.vault.entries.isEmpty());
        QVERIFY(!f.store.setting("hasAccountSessions").toBool());
        QVERIFY(f.verification.requests.isEmpty());
    }

    void unavailableKeyringDuringForgetDisablesLocalOptIn() {
        Fixture f;
        QVERIFY(f.save());
        QSignalSpy warnings(f.registry.get(), &RememberedSessions::warning);
        f.registry->forget(f.account.id);
        QVERIFY(f.vault.finish(Action::Remove, false));
        QCOMPARE(warnings.size(), 1);
        QVERIFY(!f.registry->remembered(f.account.id));
        f.start();
        QVERIFY(f.vault.queue.isEmpty());
        QVERIFY(f.verification.requests.isEmpty());
    }

    void retryTemporaryFailuresOnlyOnRequest() {
        Fixture f;
        QVERIFY(f.save());
        f.start();
        QVERIFY(f.vault.finish(Action::Read, false));
        QVERIFY(f.registry->remembered(f.account.id));
        QVERIFY(!f.registry->pending(f.account.id));
        QVERIFY(f.verification.requests.isEmpty());
        QVERIFY(f.vault.queue.isEmpty());
        f.registry->retry(f.account.id);
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(f.verification.pending);
        f.verification.pending->complete(503);
        QVERIFY(f.verified.isEmpty());
        QVERIFY(f.registry->remembered(f.account.id));
        QVERIFY(!f.registry->pending(f.account.id));
        QVERIFY(f.vault.queue.isEmpty());
        f.registry->retry(f.account.id);
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(f.verification.pending);
        f.verification.pending->complete(200);
        QCOMPARE(f.verified, QStringList{f.account.id});
        QCOMPARE(f.verification.requests.size(), 2);
    }

    void expiredOrMissing_data() {
        QTest::addColumn<int>("status");
        QTest::newRow("missing") << 0;
        QTest::newRow("malformed") << -1;
        QTest::newRow("unauthorized") << 401;
        QTest::newRow("forbidden") << 403;
    }

    void expiredOrMissing() {
        QFETCH(int, status);
        Fixture f;
        QVERIFY(f.save());
        f.start();
        if (status == 0)
            f.vault.entries.clear();
        if (status == -1)
            f.vault.entries.first() = "{}";
        QVERIFY(f.vault.finish(Action::Read));
        if (status > 0) {
            QVERIFY(f.verification.pending);
            f.verification.pending->complete(status);
        } else {
            QVERIFY(f.verification.requests.isEmpty());
        }
        QVERIFY(f.verified.isEmpty());
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(f.vault.finish(Action::Remove));
        QVERIFY(f.vault.entries.isEmpty());
    }

    void forgetDuringRestore_data() {
        QTest::addColumn<bool>("checking");
        QTest::newRow("reading") << false;
        QTest::newRow("verifying") << true;
    }

    void forgetDuringRestore() {
        QFETCH(bool, checking);
        Fixture f;
        QVERIFY(f.save());
        f.start();
        if (checking) {
            QVERIFY(f.vault.finish(Action::Read));
            QVERIFY(f.verification.pending);
        }
        f.registry->forget(f.account.id);
        QVERIFY(!f.registry->remembered(f.account.id));
        if (!checking)
            QVERIFY(f.vault.finish(Action::Read));
        else if (f.verification.pending)
            f.verification.pending->complete(200);
        QVERIFY(f.verified.isEmpty());
        QVERIFY(!f.registry->pending(f.account.id));
        QCOMPARE(f.verification.requests.size(), checking ? 1 : 0);
        QVERIFY(f.vault.finish(Action::Remove));
        QVERIFY(f.vault.entries.isEmpty());
    }

    void profileSwitchAndDeletion() {
        Fixture f;
        const auto first = f.store.profileId();
        const auto second = f.store.addProfile("Other");
        QVERIFY(f.save());
        f.start();
        QVERIFY(f.switchTo(second));
        f.store.setInstances({f.account});
        f.registry->update(f.store.instances());
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(f.verification.requests.isEmpty());
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(f.save());
        QCOMPARE(f.vault.entries.size(), 2);
        QVERIFY(f.switchTo(first));
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(f.verification.pending);
        f.verification.pending->complete(200);
        QCOMPARE(f.verified, QStringList{f.account.id});
        QVERIFY(f.store.removeProfile(second));
        QVERIFY(f.vault.finish(Action::RemoveProfile));
        QCOMPARE(f.vault.entries.size(), 1);
        QVERIFY(f.registry->remembered(f.account.id));
    }

    void instanceOrProxyChangeRevokesOptIn_data() {
        QTest::addColumn<bool>("proxy");
        QTest::newRow("same host different path") << false;
        QTest::newRow("new proxy") << true;
    }

    void instanceOrProxyChangeRevokesOptIn() {
        QFETCH(bool, proxy);
        Fixture f;
        QVERIFY(f.save());
        f.start();
        if (proxy) {
            f.store.setSetting("network/proxyEnabled", true);
        } else {
            f.account.url.setPath("/other");
            f.store.setInstances({f.account});
        }
        f.registry->update(f.store.instances());
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(f.vault.finish(Action::Remove));
        QVERIFY(f.verified.isEmpty());
        QVERIFY(f.verification.requests.isEmpty());
    }

    void tokenRestoreRequiresVerification_data() {
        QTest::addColumn<bool>("provider");
        QTest::addColumn<bool>("wrongBinding");
        QTest::newRow("self-hosted") << false << false;
        QTest::newRow("NerdVPN") << true << false;
        QTest::newRow("self-hosted other profile") << false << true;
        QTest::newRow("NerdVPN other profile") << true << true;
    }

    void tokenRestoreRequiresVerification() {
        QFETCH(bool, provider);
        QFETCH(bool, wrongBinding);
        Fixture f;
        if (provider)
            f.useProvider();
        const auto token = QUuid::createUuid().toByteArray(QUuid::Id128);
        const auto key = testProviderKey();
        const auto before = f.store.exportProfile();
        FixtureClient client(f.account, nullptr, f.verification);
        QStringList results;
        if (provider)
            f.verification.expected = QNetworkAccessManager::PostOperation;
        client.signInWithToken(token, {}, [&](const QString &error) { results.append(error); });
        if (provider) {
            QVERIFY(f.verification.pending);
            QCOMPARE(f.verification.pending->url().path(), "/api/v1/auth/api_key");
            f.verification.expected = QNetworkAccessManager::GetOperation;
            const auto record = QJsonObject{{"api_key", QString::fromLatin1(key)}};
            f.verification.pending->complete(200, QJsonDocument(record).toJson());
        }
        QVERIFY(f.verification.pending && f.verification.pending->isRunning());
        f.verification.pending->complete(200);
        QCOMPARE(results.size(), 1);
        QVERIFY(results.first().isEmpty());
        f.registry->remember(f.account, client.savedSession());
        QVERIFY(f.vault.finish(Action::Save));
        QVERIFY(f.store.exportProfile() == before);
        const auto settings = QJsonDocument::fromVariant(f.store.setting("accountSessionBindings")).toJson();
        QVERIFY(!settings.contains(token) && !settings.contains(key));
        if (wrongBinding) {
            auto record = QJsonDocument::fromJson(f.vault.entries.first()).object();
            QVERIFY(!record.value("binding").toString().isEmpty());
            record["binding"] = "other-profile";
            f.vault.entries.first() = QJsonDocument(record).toJson(QJsonDocument::Compact);
        }
        f.registry.reset();
        f.verification.requests.clear();
        Accounts accounts(f.store, nullptr, f.vault, f.factory());
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(!accounts.authenticatedClient(f.account));
        QVERIFY(accounts.headers(f.account).isEmpty());
        if (wrongBinding) {
            QVERIFY(f.verification.requests.isEmpty());
            QVERIFY(f.vault.finish(Action::Remove));
            QVERIFY(f.vault.entries.isEmpty());
            return;
        }
        QCOMPARE(f.verification.requests.size(), 1);
        const auto check = f.verification.requests.first();
        QVERIFY(check.url().path().endsWith("/api/v1/auth/subscriptions"));
        QVERIFY(check.rawHeader("Authorization") == "Bearer " + token);
        QVERIFY(f.verification.pending && f.verification.pending->isRunning());
        f.verification.pending->complete(200);
        auto *active = accounts.authenticatedClient(f.account);
        QVERIFY(active);
        QVERIFY(!accounts.needsProviderKey(f.account));
        QVERIFY(!accounts.headers(f.account).contains("Authorization"));
        QCOMPARE(accounts.headers(f.account).size(), provider ? 1 : 0);
        if (provider)
            QVERIFY(accounts.headers(f.account).value("X-Invidious-Token") == key);
        active->get(QNetworkRequest(check.url()));
        f.verification.pending->complete(401);
        QTRY_VERIFY(!accounts.authenticatedClient(f.account));
        QVERIFY(accounts.headers(f.account).isEmpty());
        QVERIFY(f.vault.finish(Action::Remove));
        QVERIFY(f.vault.entries.isEmpty());
    }

    void providerRestoresWithoutAccountVerification() {
        Fixture f;
        f.useProvider();
        const auto key = testProviderKey();
        QVERIFY(providerInstance(f.account));
        QVERIFY(providerKeyValid(key));
        const auto before = f.store.exportProfile();
        QByteArray preferences;
        connect(&f.store, &Store::settingChanged, f.registry.get(), [&](const QString &setting) {
            const auto value = QJsonValue::fromVariant(f.store.setting(setting));
            preferences += QJsonDocument(QJsonObject{{setting, value}}).toJson();
        });
        f.registry->remember(f.account, key);
        QVERIFY(f.vault.finish(Action::Save));
        QVERIFY(f.registry->remembered(f.account.id));
        QVERIFY(!preferences.isEmpty());
        QVERIFY(!preferences.contains(key));
        QVERIFY(!preferences.contains(key.toBase64()));
        QVERIFY(f.store.exportProfile() == before);

        f.start();
        int restored = 0;
        connect(f.registry.get(), &RememberedSessions::providerReady, f.registry.get(),
                [&](const Instance &selected, const QByteArray &value) {
                    QCOMPARE(selected.id, f.account.id);
                    QCOMPARE(selected.url, f.account.url);
                    QVERIFY(value == key);
                    ++restored;
                });
        QVERIFY(f.vault.finish(Action::Read));
        QCOMPARE(restored, 1);
        QCOMPARE(f.clients, 0);
        QVERIFY(f.verification.requests.isEmpty());
        QVERIFY(f.verified.isEmpty());
        QVERIFY(!f.registry->pending(f.account.id));
        f.registry->update(f.store.instances());
        QVERIFY(f.vault.queue.isEmpty());
    }

    void providerHeadersStayWithinActiveAccount() {
        Fixture f;
        f.useProvider();
        const auto key = testProviderKey();
        f.registry->remember(f.account, key);
        QVERIFY(f.vault.finish(Action::Save));
        f.registry.reset();
        Accounts accounts(f.store, nullptr, f.vault, f.factory());
        QSignalSpy sessions(&accounts, &Accounts::sessionChanged);
        QTRY_COMPARE(f.vault.queue.size(), 1);
        QVERIFY(f.vault.finish(Action::Read));
        const auto scoped = accounts.headers(f.account);
        QCOMPARE(scoped.size(), 1);
        QVERIFY(scoped.value("X-Invidious-Token") == key);
        QVERIFY(!accounts.authenticatedClient(f.account));
        auto other = f.account;
        other.id = "other";
        QVERIFY(accounts.headers(other).isEmpty());
        other = f.account;
        other.url.setHost("other.example");
        QVERIFY(accounts.headers(other).isEmpty());
        other = f.account;
        other.url.setPath("/other");
        QVERIFY(!providerInstance(other));
        QVERIFY(accounts.headers(other).isEmpty());

        const auto original = f.store.profileId();
        f.store.setSetting("incognito", true);
        QVERIFY(accounts.headers(f.account).isEmpty());
        QVERIFY(f.vault.queue.isEmpty());
        QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        f.store.setInstances({f.account});
        QVERIFY(accounts.headers(f.account).isEmpty());
        QVERIFY(f.vault.queue.isEmpty());
        QVERIFY(f.store.removeProfile(original));
        QVERIFY(f.vault.finish(Action::RemoveProfile));
        QVERIFY(f.vault.entries.isEmpty());
        QVERIFY(sessions.isEmpty());
        QCOMPARE(f.clients, 0);
        QVERIFY(f.verification.requests.isEmpty());
    }

    void onionProviderNeedsProfileProxy() {
        Fixture f;
        f.useProvider(QUrl("http://nerdvpneaggggfdiurknszkbmhvjndks5z5k3g5yp4nhphflh3n3boad.onion"));
        const auto key = testProviderKey();
        QVERIFY(providerInstance(f.account));
        f.registry->remember(f.account, key);
        QVERIFY(!f.registry->pending(f.account.id));
        QVERIFY(f.vault.queue.isEmpty());
        f.store.setSetting("network/proxyEnabled", true);
        f.registry->update(f.store.instances());
        f.registry->remember(f.account, key);
        QVERIFY(f.vault.finish(Action::Save));
        f.registry.reset();
        Accounts accounts(f.store, nullptr, f.vault, f.factory());
        QTRY_COMPARE(f.vault.queue.size(), 1);
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(accounts.headers(f.account).value("X-Invidious-Token") == key);
        f.store.setSetting("network/proxyEnabled", false);
        QVERIFY(accounts.headers(f.account).isEmpty());
        QVERIFY(f.vault.finish(Action::Remove));
        QVERIFY(f.vault.entries.isEmpty());
        QCOMPARE(f.clients, 0);
        QVERIFY(f.verification.requests.isEmpty());
    }

    void providerRejectsRecordsSwappedBetweenAccounts() {
        Fixture f;
        f.useProvider();
        auto second = f.account;
        second.id = "second";
        f.store.setInstances({f.account, second});
        f.registry->update(f.store.instances());
        for (const auto &account : {f.account, second}) {
            f.registry->remember(account, testProviderKey());
            QVERIFY(f.vault.finish(Action::Save));
            QVERIFY(f.registry->remembered(account.id));
        }
        QCOMPARE(f.vault.entries.size(), 2);
        f.vault.entries.first().swap(f.vault.entries.last());
        f.start();
        int restored = 0;
        connect(f.registry.get(), &RememberedSessions::providerReady, f.registry.get(), [&] { ++restored; });
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(f.vault.finish(Action::Read));
        QCOMPARE(restored, 0);
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(!f.registry->remembered(second.id));
        QVERIFY(f.vault.finish(Action::Remove));
        QVERIFY(f.vault.finish(Action::Remove));
        QVERIFY(f.vault.entries.isEmpty());
        QCOMPARE(f.clients, 0);
        QVERIFY(f.verification.requests.isEmpty());
    }

    void providerBindingChangeCancelsPendingRestore() {
        Fixture f;
        f.useProvider();
        f.registry->remember(f.account, testProviderKey());
        QVERIFY(f.vault.finish(Action::Save));
        f.start();
        int restored = 0;
        connect(f.registry.get(), &RememberedSessions::providerReady, f.registry.get(), [&] { ++restored; });
        auto replacement = f.account;
        replacement.id = "other";
        f.store.setInstances({replacement});
        f.registry->update(f.store.instances());
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(f.vault.finish(Action::Remove));
        QVERIFY(f.vault.entries.isEmpty());
        QVERIFY(!f.registry->remembered(f.account.id));
        QVERIFY(!f.registry->remembered(replacement.id));
        QCOMPARE(restored, 0);
        QCOMPARE(f.clients, 0);
        QVERIFY(f.verification.requests.isEmpty());
    }

    void activeAccountExpiry_data() {
        QTest::addColumn<int>("status");
        QTest::newRow("unauthorized") << 401;
        QTest::newRow("forbidden") << 403;
    }

    void activeAccountExpiry() {
        QFETCH(int, status);
        Fixture f;
        QVERIFY(f.save());
        f.registry.reset();
        Accounts accounts(f.store, nullptr, f.vault, f.factory());
        QSignalSpy sessions(&accounts, &Accounts::sessionChanged);
        QVERIFY(!accounts.authenticatedClient(f.account));
        QTRY_COMPARE(f.vault.queue.size(), 1);
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(f.verification.pending);
        f.verification.pending->complete(200);
        QTRY_COMPARE(sessions.size(), 1);
        QCOMPARE(sessions.first().at(0).toString(), f.account.id);
        QVERIFY(sessions.first().at(1).toBool());
        auto *client = dynamic_cast<FixtureClient *>(accounts.authenticatedClient(f.account));
        QVERIFY(client);
        const auto check = f.verification.requests.first().url();
        auto *reply = client->get(QNetworkRequest(check));
        QVERIFY(reply == f.verification.pending.data());
        f.verification.pending->complete(status);
        QTRY_COMPARE(sessions.size(), 2);
        QCOMPARE(sessions.last().at(0).toString(), f.account.id);
        QVERIFY(!sessions.last().at(1).toBool());
        QVERIFY(!accounts.authenticatedClient(f.account));
        QVERIFY(!f.store.setting("accountSessionBindings").toMap().contains(f.account.id));
        QVERIFY(f.vault.finish(Action::Remove));
        QVERIFY(f.vault.entries.isEmpty());
    }

    void activeAccountFollowsPrivacyAndProfile() {
        Fixture f;
        QVERIFY(f.save());
        f.registry.reset();
        Accounts accounts(f.store, nullptr, f.vault, f.factory());
        QSignalSpy sessions(&accounts, &Accounts::sessionChanged);
        QTRY_COMPARE(f.vault.queue.size(), 1);
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(f.verification.pending);
        f.verification.pending->complete(200);
        QTRY_COMPARE(sessions.size(), 1);
        QVERIFY(accounts.authenticatedClient(f.account));
        f.store.setSetting("incognito", true);
        QTRY_COMPARE(sessions.size(), 2);
        QVERIFY(!sessions.last().at(1).toBool());
        QVERIFY(!accounts.authenticatedClient(f.account));
        QVERIFY(f.vault.queue.isEmpty());
        f.store.setSetting("incognito", false);
        QTRY_COMPARE(f.vault.queue.size(), 1);
        QVERIFY(f.vault.finish(Action::Read));
        QCOMPARE(f.verification.requests.size(), 2);
        QVERIFY(f.verification.pending);
        f.verification.pending->complete(200);
        QTRY_COMPARE(sessions.size(), 3);
        QVERIFY(accounts.authenticatedClient(f.account));
        QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        QTRY_COMPARE(sessions.size(), 4);
        QVERIFY(!sessions.last().at(1).toBool());
        QVERIFY(!accounts.authenticatedClient(f.account));
        QVERIFY(f.vault.queue.isEmpty());
        QCOMPARE(f.vault.entries.size(), 1);
    }

    void privateModeCancelsActiveVerification() {
        Fixture f;
        QVERIFY(f.save());
        f.start();
        QVERIFY(f.vault.finish(Action::Read));
        const auto previous = f.verification.pending;
        QVERIFY(previous && previous->isRunning());
        f.store.setSetting("incognito", true);
        QVERIFY(!previous || previous->isFinished());
        QVERIFY(!f.registry->pending(f.account.id));
        QVERIFY(f.registry->remembered(f.account.id));
        f.store.setSetting("incognito", false);
        QVERIFY(f.vault.finish(Action::Read));
        if (previous)
            previous->complete(200);
        QVERIFY(f.verified.isEmpty());
        QVERIFY(f.verification.pending && f.verification.pending != previous);
        f.verification.pending->complete(200);
        QCOMPARE(f.verified, QStringList{f.account.id});
    }

    void privateModeSuppressesRestore() {
        Fixture f;
        QVERIFY(f.save());
        f.start();
        QVERIFY(f.registry->pending(f.account.id));
        f.store.setSetting("incognito", true);
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(!f.registry->pending(f.account.id));
        QVERIFY(f.verification.requests.isEmpty());
        f.start();
        QVERIFY(f.vault.queue.isEmpty());
        QVERIFY(f.registry->remembered(f.account.id));
        f.store.setSetting("incognito", false);
        QVERIFY(f.vault.finish(Action::Read));
        QVERIFY(f.verification.pending);
        f.verification.pending->complete(200);
        QCOMPARE(f.verified, QStringList{f.account.id});
    }
};

QTEST_GUILESS_MAIN(RememberedSessionsTest)
#include "remembered_sessions_test.moc"
