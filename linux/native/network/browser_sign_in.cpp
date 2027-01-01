#include "network/browser_sign_in.h"
#include "network/account_client.h"
#include "network/accounts.h"
#include "network/provider.h"
#include "network/transport.h"

#include <QCryptographicHash>
#include <QDesktopServices>
#include <QJsonDocument>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QPointer>
#include <QRandomGenerator>
#include <QTcpSocket>
#include <QUrlQuery>
#include <algorithm>
#include <chrono>
#include <utility>

namespace videre {
namespace {

constexpr auto browserTimeout = std::chrono::minutes(10);
constexpr qsizetype maxCodeBytes = 4096;
constexpr qsizetype maxCallbackBytes = 4 * AccountClient::maxTokenBytes;
constexpr int maxConnections = 8;
constexpr auto base64Url = QByteArray::Base64UrlEncoding | QByteArray::OmitTrailingEquals;

QByteArray randomValue() {
    quint32 words[8];
    QRandomGenerator::system()->fillRange(words);
    return QByteArray(reinterpret_cast<const char *>(words), sizeof(words)).toBase64(base64Url);
}

QByteArray callbackValue(const QByteArray &request, const QUrl &callback, bool pkce) {
    if (request.size() > maxCallbackBytes || request.indexOf("\r\n\r\n") != request.size() - 4)
        return {};
    auto headers = request.chopped(4).split('\n');
    auto line = headers.takeFirst().trimmed().split(' ');
    if (line.size() != 3 || line[0] != "GET" || line[2] != "HTTP/1.1" ||
        !line[1].startsWith(callback.path().toLatin1() + '?'))
        return {};
    bool hostFound = false;
    for (const auto &header : headers) {
        const auto colon = header.indexOf(':');
        if (colon <= 0)
            return {};
        const auto name = header.first(colon).trimmed().toLower();
        const auto value = header.sliced(colon + 1).trimmed();
        if (name == "host") {
            if (hostFound || value != callback.authority().toLatin1())
                return {};
            hostFound = true;
        } else if (name == "transfer-encoding" || (name == "content-length" && value != "0")) {
            return {};
        }
    }
    const auto target = QUrl::fromEncoded(line[1].replace("+", "%20"), QUrl::StrictMode);
    if (!hostFound || !target.isValid() || target.hasFragment())
        return {};
    const QUrlQuery query(target);
    if (query.hasQueryItem(pkce ? "token" : "code"))
        return {};
    const auto values = query.allQueryItemValues(pkce ? "code" : "token", QUrl::FullyDecoded);
    if (values.size() != 1)
        return {};
    const auto value = values.first().toUtf8();
    if (!pkce)
        return AccountClient::validToken(value) ? value : QByteArray{};
    if (value.size() > maxCodeBytes ||
        !std::all_of(value.cbegin(), value.cend(), [](char c) { return c >= '!' && c <= '~'; }))
        return {};
    return value;
}

void respond(QTcpSocket *socket, bool accepted) {
    static const QByteArray cleanup = "history.replaceState(null,'','/')";
    static const auto hash = QCryptographicHash::hash(cleanup, QCryptographicHash::Sha256).toBase64();
    const QByteArray body = accepted
        ? "<!doctype html><meta charset=utf-8><title>Videre</title>"
          "<script>" + cleanup + "</script>"
          "<p>Return to Videre to finish signing in. You can close this tab.</p>"
        : "Invalid sign-in request.";
    const QByteArray status = accepted ? "200 OK" : "400 Bad Request";
    socket->write("HTTP/1.1 " + status + "\r\nConnection: close\r\nCache-Control: no-store\r\n"
                  "Content-Type: text/html; charset=utf-8\r\nReferrer-Policy: no-referrer\r\n"
                  "Content-Security-Policy: default-src 'none'; script-src 'sha256-" + hash + "'; frame-ancestors 'none'\r\n"
                  "Content-Length: " + QByteArray::number(body.size()) + "\r\n\r\n" + body);
    socket->disconnectFromHost();
}

}

BrowserSignIn::BrowserSignIn(QObject *parent, std::unique_ptr<QNetworkAccessManager> exchange)
    : QObject(parent), server(this), deadline(this), network(std::move(exchange)) {
    server.setProxy(QNetworkProxy::NoProxy);
    connect(&server, &QTcpServer::newConnection, this, &BrowserSignIn::acceptConnection);
    deadline.setSingleShot(true);
    deadline.setTimerType(Qt::PreciseTimer);
    connect(&deadline, &QTimer::timeout, this, [this] {
        server.close();
        verifier.clear();
        emit failed(tr("Browser sign-in timed out. Start a new sign-in."));
    });
}

bool BrowserSignIn::start(const Instance &instance) {
    const auto base = normalizedInstance(instance.url.toString(QUrl::FullyEncoded));
    if (!callback.isEmpty() || instance.id.trimmed().isEmpty() || instance.url.scheme() != "https" || base.isEmpty() ||
        base.host().endsWith(".onion") || !server.listen(QHostAddress::LocalHost))
        return false;

    callback.setScheme("http");
    callback.setHost(server.serverAddress().toString());
    callback.setPort(server.serverPort());
    callback.setPath("/callback/" + QString::fromLatin1(randomValue()));
    auto url = base;
    url.setPath(base.path() + "/authorize_token");
    QUrlQuery query;
    auto scopes = QStringLiteral(":feed,:subscriptions*,:playlists*,:history*");
    if (providerInstance(instance)) {
        tokenEndpoint = base;
        tokenEndpoint.setPath("/api/v1/token");
        verifier = randomValue();
        const auto challenge = QCryptographicHash::hash(verifier, QCryptographicHash::Sha256).toBase64(base64Url);
        query.addQueryItem("code_challenge", QString::fromLatin1(challenge));
        query.addQueryItem("code_challenge_method", "S256");
        scopes += ",:api_key";
    }
    query.addQueryItem("scopes", scopes);
    query.addQueryItem("callback_url", callback.toString(QUrl::FullyEncoded));
    url.setQuery(query);
    deadline.start(browserTimeout);
    const QPointer<BrowserSignIn> guard(this);
    if (QDesktopServices::openUrl(url))
        return true;
    if (guard) {
        deadline.stop();
        server.close();
        verifier.clear();
    }
    return false;
}

void BrowserSignIn::acceptConnection() {
    auto *socket = server.nextPendingConnection();
    if (!socket)
        return;
    connect(socket, &QTcpSocket::disconnected, socket, &QTcpSocket::deleteLater);
    if (!socket->peerAddress().isLoopback() || server.findChildren<QTcpSocket *>().size() > maxConnections) {
        socket->abort();
        return;
    }
    socket->setReadBufferSize(maxCallbackBytes + 1);
    QTimer::singleShot(Transport::idleMs, socket, &QTcpSocket::abort);
    connect(socket, &QTcpSocket::readyRead, this, [this, socket] { readCallback(socket); });
}

void BrowserSignIn::readCallback(QTcpSocket *socket) {
    const auto data = socket->peek(maxCallbackBytes + 1);
    if (data.size() <= maxCallbackBytes && !data.contains("\r\n\r\n"))
        return;
    disconnect(socket, &QTcpSocket::readyRead, this, nullptr);
    socket->readAll();
    const auto value = callbackValue(data, callback, !verifier.isEmpty());
    if (!server.isListening() || deadline.remainingTime() <= 0 || value.isEmpty())
        return respond(socket, false);
    server.close();
    deadline.stop();
    respond(socket, true);
    if (verifier.isEmpty())
        emit granted(value);
    else
        exchangeCode(value);
}

void BrowserSignIn::exchangeCode(const QByteArray &code) {
    const QJsonObject payload{{"code", QString::fromLatin1(code)},
                              {"code_verifier", QString::fromLatin1(verifier)},
                              {"callback_url", callback.toString(QUrl::FullyEncoded)}};
    verifier.clear();
    if (!network)
        network = std::make_unique<QNetworkAccessManager>();
    network->setProxy(QNetworkProxy::NoProxy);
    QNetworkRequest request(tokenEndpoint);
    request.setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
    request.setRawHeader("Accept", "application/json");
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CacheLoadControlAttribute, QNetworkRequest::AlwaysNetwork);
    request.setAttribute(QNetworkRequest::CacheSaveControlAttribute, false);
    auto *reply = network->post(request, QJsonDocument(payload).toJson(QJsonDocument::Compact));
    AccountClient::bound(reply);
    connect(reply, &QNetworkReply::finished, this, [this, reply] {
        reply->deleteLater();
        const auto status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        if (status == 429)
            return emit failed(tr("Too many sign-in attempts. Wait before trying again."));
        if (status == 200 && reply->error() == QNetworkReply::NoError && reply->url() == tokenEndpoint &&
            reply->isReadable() && reply->bytesAvailable() <= AccountClient::maxTokenBytes) {
            const auto token = QJsonDocument::fromJson(reply->readAll()).object().value("token").toString().toUtf8();
            if (AccountClient::validToken(token))
                return emit granted(token);
        }
        emit failed(tr("Could not complete NerdVPN sign-in. Start a new sign-in."));
    });
}

}
