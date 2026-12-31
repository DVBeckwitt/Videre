#include "network/account_client.h"
#include "network/transport.h"

#include <QDateTime>
#include <QJsonDocument>
#include <QNetworkCookie>
#include <QNetworkCookieJar>
#include <QNetworkReply>
#include <QPointer>
#include <QTest>
#include <QTimer>
#include <QUuid>
#include <algorithm>
#include <cstring>

using namespace videre;

namespace {

const Instance selected{"first", "Fixture", QUrl("https://site.example:8443/prefix"), {}};
const QUrl signIn("https://site.example:8443/prefix/login?type=invidious");
const QUrl check("https://site.example:8443/prefix/api/v1/auth/subscriptions?fields=authorId");

QNetworkCookie fixture() {
    QNetworkCookie cookie("SID", QUuid::createUuid().toByteArray(QUuid::WithoutBraces));
    cookie.setSecure(true);
    cookie.setHttpOnly(true);
    cookie.setPath("/prefix");
    cookie.setExpirationDate(QDateTime::currentDateTimeUtc().addDays(1));
    return cookie;
}

class Reply final : public QNetworkReply {
public:
    Reply(QObject *parent, const QNetworkRequest &request, int status, const QByteArray &body, qint64 length)
        : QNetworkReply(parent), bytes(body) {
        setRequest(request);
        setUrl(request.url());
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
        if (length >= 0)
            setHeader(QNetworkRequest::ContentLengthHeader, length);
        open(ReadOnly | Unbuffered);
        if (status == 0)
            return;
        QTimer::singleShot(0, this, [this] {
            emit metaDataChanged();
            if (!isFinished())
                emit readyRead();
            if (!isFinished()) {
                setFinished(true);
                emit finished();
            }
        });
    }

    void header(const QByteArray &name, const QByteArray &value) { setRawHeader(name, value); }

    void abort() override {
        if (isFinished())
            return;
        setError(OperationCanceledError, "Stopped");
        setFinished(true);
        emit finished();
    }

    qint64 bytesAvailable() const override { return bytes.size() + QNetworkReply::bytesAvailable(); }

private:
    qint64 readData(char *data, qint64 maxSize) override {
        if (bytes.isEmpty())
            return -1;
        const auto count = std::min<qint64>(maxSize, bytes.size());
        std::memcpy(data, bytes.constData(), count);
        bytes.remove(0, count);
        return count;
    }
    QByteArray bytes;
};

class FixtureClient final : public AccountClient {
public:
    FixtureClient() : AccountClient(selected) {}
    QPointer<Reply> reply;
    QUrl target;
    QByteArray language;
    Operation method = UnknownOperation;
    int status = 200;
    QByteArray body = "[]";
    qint64 length = -1;
    bool aborted = false;

private:
    QNetworkReply *createRequest(Operation op, const QNetworkRequest &request, QIODevice *) override {
        target = request.url();
        language = request.rawHeader("Accept-Language");
        method = op;
        reply = new Reply(this, request, status, body, length);
        connect(reply, &QNetworkReply::finished, this,
                [this] { aborted = reply->error() == QNetworkReply::OperationCanceledError; });
        return reply;
    }
};

}

class AccountClientTest : public QObject {
    Q_OBJECT
private slots:
    void persistentSessionIsScoped() {
        AccountClient source(selected);
        QVERIFY(source.cookieJar()->setCookiesFromUrl({fixture()}, signIn));
        const auto data = source.savedSession();
        QVERIFY(!data.isEmpty());
        AccountClient restored(selected);
        QVERIFY(restored.restoreSession(data));
        QVERIFY(!restored.restoreSession(data));
        QVERIFY(!restored.savedSession().isEmpty());
        QVERIFY(!restored.cookieJar()->cookiesForUrl(check).isEmpty());
        QVERIFY(!restored.cookieJar()->cookiesForUrl(check.resolved(QUrl("feed"))).isEmpty());
        for (const auto &url : {"http://site.example:8443/prefix/api/v1/auth/feed",
                                "https://other.example:8443/prefix/api/v1/auth/feed",
                                "https://sub.site.example:8443/prefix/api/v1/auth/feed",
                                "https://site.example/prefix/api/v1/auth/feed",
                                "https://site.example:8443/other/api/v1/auth/feed",
                                "https://site.example:8443/prefix/api/v1/auth/../feed",
                                "https://site.example:8443/prefix/api/v1/auth/feed#fragment",
                                "https://site.example:8443/prefix/api/v1/videos/example",
                                "https://site.example:8443/prefix/videoplayback"})
            QVERIFY2(restored.cookieJar()->cookiesForUrl(QUrl(url)).isEmpty(), url);
        for (const auto &url : {"https://site.example:8443/wrong", "https://site.example/prefix",
                                "http://site.example:8443/prefix", "https://other.example:8443/prefix"}) {
            auto other = selected;
            other.url = QUrl(url);
            AccountClient client(other);
            QVERIFY(!client.restoreSession(data));
        }
        auto other = selected;
        other.id = "second";
        AccountClient differentAccount(other);
        QVERIFY(!differentAccount.restoreSession(data));
    }

    void acceptsOnlyFirstPartySignIn() {
        AccountClient client(selected);
        auto *jar = client.cookieJar();
        auto cookie = fixture();
        QVERIFY(!jar->setCookiesFromUrl({cookie}, check));
        QVERIFY(!jar->setCookiesFromUrl({cookie}, QUrl("https://other.example/login?type=invidious")));
        QVERIFY(!jar->setCookiesFromUrl({cookie}, QUrl("https://site.example:8443/prefix/login")));
        cookie.setDomain(".example");
        QVERIFY(!jar->setCookiesFromUrl({cookie}, signIn));
        cookie = fixture();
        cookie.setName("preferences");
        QVERIFY(!jar->setCookiesFromUrl({cookie}, signIn));
        QVERIFY(client.savedSession().isEmpty());
        QVERIFY(jar->cookiesForUrl(check).isEmpty());
    }

    void sessionOnlyAndExpired() {
        for (int i = 0; i < 4; ++i) {
            AccountClient client(selected);
            auto cookie = fixture();
            if (i == 0)
                cookie.setExpirationDate({});
            else if (i == 1)
                cookie.setSecure(false);
            else if (i == 2)
                cookie.setHttpOnly(false);
            else
                cookie.setExpirationDate(QDateTime::currentDateTimeUtc().addDays(-1));
            client.cookieJar()->setCookiesFromUrl({cookie}, signIn);
            QVERIFY(client.savedSession().isEmpty());
            QCOMPARE(client.cookieJar()->cookiesForUrl(check).isEmpty(), i == 3);
        }
    }

    void malformedOrExpiredRecordIsRejected() {
        AccountClient source(selected);
        QVERIFY(source.cookieJar()->setCookiesFromUrl({fixture()}, signIn));
        const auto data = source.savedSession();
        const auto good = QJsonDocument::fromJson(data).object();
        AccountClient client(selected);
        for (const auto &invalid : QList<QByteArray>{{}, "[]", "{}", data.chopped(1), QByteArray(65536, ' ')})
            QVERIFY(!client.restoreSession(invalid));
        auto version = good;
        version.insert("version", 2);
        QVERIFY(!client.restoreSession(QJsonDocument(version).toJson(QJsonDocument::Compact)));
        for (int i = 0; i < 6; ++i) {
            auto cookie = fixture();
            cookie.setDomain(selected.url.host());
            if (i == 0)
                cookie.setExpirationDate({});
            else if (i == 1)
                cookie.setExpirationDate(QDateTime::currentDateTimeUtc().addDays(-1));
            else if (i == 2)
                cookie.setDomain("elsewhere.example");
            else if (i == 3)
                cookie.setPath("/other");
            else if (i == 4)
                cookie.setSecure(false);
            else
                cookie.setHttpOnly(false);
            auto record = good;
            record.insert("session", QString::fromLatin1(cookie.toRawForm()));
            QVERIFY(!client.restoreSession(QJsonDocument(record).toJson(QJsonDocument::Compact)));
            QVERIFY(client.cookieJar()->cookiesForUrl(check).isEmpty());
        }
        QVERIFY(client.restoreSession(data));
    }

    void verifiesOnlyWithSession() {
        FixtureClient client;
        bool finished = false;
        client.verify({}, [&](bool verified, bool expired) {
            finished = true;
            QVERIFY(!verified && !expired);
        });
        QTRY_VERIFY(finished);
        QVERIFY(client.target.isEmpty());
    }

    void challengesNeverConfirmSignIn() {
        const Headers challenges{{"Retry-After", "60"},
                                 {"WWW-Authenticate", "Basic"},
                                 {"Proxy-Authenticate", "Basic"},
                                 {"Content-Type", "text/html"}};
        for (auto it = challenges.cbegin(); it != challenges.cend(); ++it) {
            FixtureClient client;
            QVERIFY(client.cookieJar()->setCookiesFromUrl({fixture()}, signIn));
            bool complete = false;
            client.verify({}, [&](bool verified, bool expired) {
                complete = true;
                QVERIFY(!verified && !expired);
            });
            QVERIFY(client.reply);
            client.reply->header(it.key(), it.value());
            QTRY_VERIFY(complete);
        }
    }

    void verification_data() {
        QTest::addColumn<int>("status");
        QTest::addColumn<QByteArray>("body");
        QTest::addColumn<qint64>("length");
        QTest::addColumn<bool>("verified");
        QTest::addColumn<bool>("expired");
        QTest::addColumn<bool>("aborted");
        for (const int status : {200, 302, 401, 403, 429, 500})
            QTest::newRow(QByteArray::number(status))
                << status << QByteArray("[]") << qint64(2) << (status == 200)
                << (status == 401 || status == 403) << false;
        QTest::newRow("object") << 200 << QByteArray("{}") << qint64(2) << false << false << false;
        QTest::newRow("declared oversized")
            << 200 << QByteArray("[]") << qint64(2 * 1024 * 1024) << false << false << true;
        QTest::newRow("actual oversized")
            << 200 << QByteArray(2 * 1024 * 1024, ' ') << qint64(-1) << false << false << true;
        QTest::newRow("deadline") << 0 << QByteArray{} << qint64(-1) << false << false << true;
    }

    void verification() {
        QFETCH(int, status);
        QFETCH(QByteArray, body);
        QFETCH(qint64, length);
        QFETCH(bool, verified);
        QFETCH(bool, expired);
        QFETCH(bool, aborted);
        FixtureClient client;
        QVERIFY(client.cookieJar()->setCookiesFromUrl({fixture()}, signIn));
        client.status = status;
        client.body = body;
        client.length = length;
        int calls = 0;
        client.verify({{"Accept-Language", "en-CA"}}, [&](bool valid, bool rejected) {
            ++calls;
            QCOMPARE(valid, verified);
            QCOMPARE(rejected, expired);
        });
        if (!status) {
            QVERIFY(client.reply);
            auto *timer = client.reply->findChild<QTimer *>();
            QVERIFY(timer && timer->isActive());
            QCOMPARE(timer->interval(), Transport::deadlineMs);
            QVERIFY(QMetaObject::invokeMethod(timer, "timeout", Qt::DirectConnection));
        }
        QTRY_COMPARE(calls, 1);
        QCOMPARE(client.aborted, aborted);
        QCOMPARE(client.target, check);
        QCOMPARE(client.language, "en-CA");
        QCOMPARE(client.method, QNetworkAccessManager::GetOperation);
    }
};

QTEST_GUILESS_MAIN(AccountClientTest)
#include "account_client_test.moc"
