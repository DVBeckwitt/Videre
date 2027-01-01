#include "network/browser_sign_in.h"

#include <QCryptographicHash>
#include <QDesktopServices>
#include <QJsonDocument>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QPointer>
#include <QSignalSpy>
#include <QTcpSocket>
#include <QTest>
#include <QUrlQuery>
#include <cstring>
#include <utility>

using namespace videre;

namespace {

const Instance ordinary{"first", "Fixture", QUrl("https://example.org:8443/site"), {}};
const Instance provider{"second", "Fixture", QUrl("https://invidious.nerdvpn.de"), {}};

class Reply final : public QNetworkReply {
public:
    Reply(QObject *parent, const QNetworkRequest &request, int status, QByteArray body)
        : QNetworkReply(parent), body(std::move(body)) {
        setRequest(request);
        setUrl(request.url());
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
        setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
        open(ReadOnly | Unbuffered);
        QTimer::singleShot(0, this, [this] {
            emit readyRead();
            if (!isFinished()) {
                setFinished(true);
                emit finished();
            }
        });
    }

    void abort() override {
        setError(OperationCanceledError, "Cancelled");
        setFinished(true);
        emit finished();
    }

    qint64 bytesAvailable() const override { return body.size() + QNetworkReply::bytesAvailable(); }

private:
    qint64 readData(char *data, qint64 length) override {
        if (body.isEmpty())
            return -1;
        const auto count = qMin(length, qint64(body.size()));
        std::memcpy(data, body.constData(), count);
        body.remove(0, count);
        return count;
    }

    QByteArray body;
};

class Exchange final : public QNetworkAccessManager {
public:
    int posts = 0;
    int status = 200;
    QByteArray body;
    QNetworkRequest request;
    QJsonObject payload;

private:
    QNetworkReply *createRequest(Operation operation, const QNetworkRequest &outgoing, QIODevice *data) override {
        if (operation == PostOperation)
            ++posts;
        request = outgoing;
        if (data)
            payload = QJsonDocument::fromJson(data->readAll()).object();
        return new Reply(this, request, status, body);
    }
};

QUrl callbackUrl(const QUrl &authorization) {
    return QUrl(QUrlQuery(authorization).queryItemValue("callback_url", QUrl::FullyDecoded));
}

void sendCallback(const QUrl &callback, const QByteArray &query, int status, QByteArray host = {}) {
    QCOMPARE(callback.host(), "127.0.0.1");
    QVERIFY(callback.port() > 0);
    QTcpSocket socket;
    socket.setProxy(QNetworkProxy::NoProxy);
    socket.connectToHost(QHostAddress::LocalHost, callback.port());
    if (host.isEmpty())
        host = callback.authority().toLatin1();
    socket.write("GET " + callback.path().toLatin1() + "?" + query + " HTTP/1.1\r\nHost: " + host + "\r\n\r\n");
    QTRY_COMPARE(socket.state(), QAbstractSocket::UnconnectedState);
    const auto response = socket.readAll();
    QVERIFY(response.startsWith("HTTP/1.1 " + QByteArray::number(status)));
    QVERIFY(response.contains("Cache-Control: no-store"));
    QVERIFY(response.contains("Referrer-Policy: no-referrer"));
    QVERIFY(!response.contains(query));
}

}

class BrowserSignInTest : public QObject {
    Q_OBJECT
signals:
    void opened(const QUrl &url);

private slots:
    void initTestCase() {
        for (const auto &scheme : {"https", "http"})
            QDesktopServices::setUrlHandler(scheme, this, "opened");
    }

    void cleanupTestCase() {
        for (const auto &scheme : {"https", "http"})
            QDesktopServices::unsetUrlHandler(scheme);
    }

    void invalidInstanceNeverOpensBrowser() {
        QSignalSpy launched(this, &BrowserSignInTest::opened);
        BrowserSignIn login;
        QVERIFY(!login.start({}));
        for (const auto *url : {"example.org", "http://example.org", "https://example.onion", "https://example.onion.",
                                "https://user@example.org", "https://example.org/?instance=1",
                                "https://example.org/#fragment", "https://example.org/a/../b"})
            QVERIFY(!login.start({"id", {}, QUrl(url), {}}));
        QVERIFY(launched.isEmpty());
    }

    void tokenCallbackRequiresExactAttemptAndDecodesOnce() {
        QSignalSpy launched(this, &BrowserSignInTest::opened);
        BrowserSignIn login;
        QSignalSpy granted(&login, &BrowserSignIn::granted);
        QVERIFY(login.start(ordinary));
        QVERIFY(!login.start(ordinary));
        QCOMPARE(launched.size(), 1);
        const auto url = launched.first().first().toUrl();
        QCOMPARE(url.adjusted(QUrl::RemoveQuery), QUrl("https://example.org:8443/site/authorize_token"));
        const QUrlQuery params(url);
        QCOMPARE(params.queryItemValue("scopes"), ":feed,:subscriptions*,:playlists*,:history*");
        QVERIFY(!params.hasQueryItem("code_challenge"));
        const auto callback = callbackUrl(url);
        QCOMPARE(callback.scheme(), "http");
        QVERIFY(callback.path().startsWith("/callback/"));
        auto wrong = callback;
        wrong.setPath(callback.path() + "/other");
        sendCallback(wrong, "token=wrong", 400);
        sendCallback(callback, "token=wrong", 400, "example.org");
        for (const auto *query : {"code=wrong", "token=", "token=first&tok%65n=second", "token=x&code=y",
                                  "token=bad%0D%0A", "token=%ZZ", "token=fragment#invalid"})
            sendCallback(callback, query, 400);
        QVERIFY(granted.isEmpty());
        sendCallback(callback, "token=fixture%252Ftoken%2B%3D&username=ignored", 200);
        QCOMPARE(granted.size(), 1);
        QCOMPARE(granted.first().first().toByteArray(), "fixture%2Ftoken+=");
        QVERIFY(!login.findChild<QTcpServer *>()->isListening());
        QVERIFY(!login.start(ordinary));
    }

    void browserTimeoutClosesListener() {
        BrowserSignIn login;
        QSignalSpy failed(&login, &BrowserSignIn::failed);
        QSignalSpy granted(&login, &BrowserSignIn::granted);
        QVERIFY(login.start(ordinary));
        auto *timer = login.findChild<QTimer *>(QString(), Qt::FindDirectChildrenOnly);
        QVERIFY(timer && timer->isActive());
        timer->start(0);
        QTRY_COMPARE(failed.size(), 1);
        QVERIFY(granted.isEmpty());
        QVERIFY(!login.findChild<QTcpServer *>()->isListening());
    }

    void closingDialogRetiresAttempt() {
        QSignalSpy launched(this, &BrowserSignInTest::opened);
        auto dialog = std::make_unique<QObject>();
        auto *previous = new BrowserSignIn(dialog.get());
        QVERIFY(previous->start(ordinary));
        QCOMPARE(launched.size(), 1);
        const auto oldCallback = callbackUrl(launched.takeFirst().first().toUrl());
        QPointer<QTcpServer> listener = previous->findChild<QTcpServer *>();
        QVERIFY(listener && listener->isListening());
        dialog.reset();
        QVERIFY(!listener);

        BrowserSignIn next;
        QSignalSpy granted(&next, &BrowserSignIn::granted);
        QVERIFY(next.start(ordinary));
        QCOMPARE(launched.size(), 1);
        const auto current = callbackUrl(launched.takeFirst().first().toUrl());
        QVERIFY(current.path() != oldCallback.path());
        auto stale = current;
        stale.setPath(oldCallback.path());
        sendCallback(stale, "token=stale", 400);
        QVERIFY(granted.isEmpty());
        sendCallback(current, "token=valid", 200);
        QCOMPARE(granted.size(), 1);
    }

    void nerdVpnUsesSingleBoundCodeExchange_data() {
        QTest::addColumn<int>("status");
        QTest::addColumn<QByteArray>("body");
        QTest::addColumn<bool>("success");
        QTest::newRow("approved") << 200 << QByteArray(R"({"token":"fixture-token"})") << true;
        QTest::newRow("redirect") << 302 << QByteArray(R"({"token":"fixture-token"})") << false;
        QTest::newRow("malformed") << 200 << QByteArray(R"({"token":"a\r\nb"})") << false;
        QTest::newRow("rate limit") << 429 << QByteArray("fixture-message") << false;
        QTest::newRow("unavailable") << 503 << QByteArray("fixture-message") << false;
    }

    void nerdVpnUsesSingleBoundCodeExchange() {
        QFETCH(int, status);
        QFETCH(QByteArray, body);
        QFETCH(bool, success);
        QSignalSpy launched(this, &BrowserSignInTest::opened);
        auto manager = std::make_unique<Exchange>();
        auto *exchange = manager.get();
        exchange->status = status;
        exchange->body = body;
        BrowserSignIn login(nullptr, std::move(manager));
        QSignalSpy granted(&login, &BrowserSignIn::granted);
        QSignalSpy failed(&login, &BrowserSignIn::failed);
        QVERIFY(login.start(provider));
        QCOMPARE(launched.size(), 1);
        const auto url = launched.first().first().toUrl();
        QCOMPARE(url.adjusted(QUrl::RemoveQuery), provider.url.resolved(QUrl("/authorize_token")));
        const QUrlQuery params(url);
        QCOMPARE(params.queryItemValue("scopes"), ":feed,:subscriptions*,:playlists*,:history*,:api_key");
        QCOMPARE(params.queryItemValue("code_challenge_method"), "S256");
        const auto callback = callbackUrl(url);
        sendCallback(callback, "token=direct", 400);
        sendCallback(callback, "code=first&code=second", 400);
        sendCallback(callback, "code=first&token=direct", 400);
        QCOMPARE(exchange->posts, 0);
        sendCallback(callback, "code=fixture-code", 200);
        QTRY_COMPARE(granted.size() + failed.size(), 1);
        QCOMPARE(exchange->posts, 1);
        QCOMPARE(exchange->request.url(), provider.url.resolved(QUrl("/api/v1/token")));
        QCOMPARE(exchange->request.attribute(QNetworkRequest::RedirectPolicyAttribute).toInt(),
                 int(QNetworkRequest::ManualRedirectPolicy));
        for (auto attr : {QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::CookieSaveControlAttribute,
                          QNetworkRequest::AuthenticationReuseAttribute})
            QCOMPARE(exchange->request.attribute(attr).toInt(), int(QNetworkRequest::Manual));
        QVERIFY(!exchange->request.hasRawHeader("Cookie") && !exchange->request.hasRawHeader("Authorization"));
        QCOMPARE(exchange->payload["callback_url"].toString(), callback.toString());
        QCOMPARE(exchange->payload["code"].toString(), "fixture-code");
        const auto verifier = exchange->payload["code_verifier"].toString().toLatin1();
        QCOMPARE(verifier.size(), 43);
        QVERIFY(!url.toEncoded().contains(verifier));
        const auto challenge = QCryptographicHash::hash(verifier, QCryptographicHash::Sha256)
                                   .toBase64(QByteArray::Base64UrlEncoding | QByteArray::OmitTrailingEquals);
        QCOMPARE(params.queryItemValue("code_challenge").toLatin1(), challenge);
        QCOMPARE(!granted.isEmpty(), success);
        if (success)
            QCOMPARE(granted.first().first().toByteArray(), "fixture-token");
        else
            QVERIFY(!failed.first().first().toString().contains("fixture"));
    }
};

QTEST_MAIN(BrowserSignInTest)
#include "browser_sign_in_test.moc"
