#include "localhttp.h"

#include <QNetworkProxy>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <QTimer>

namespace videre::cast {
namespace {

constexpr qsizetype maxRequest = 16 * 1024;
constexpr qsizetype maxBody = 1024;
constexpr int maxClients = 6;
constexpr int requestTimeoutMs = 5000;

enum class Parse { More, Complete, Invalid };

Parse parseChunks(QByteArrayView data, QByteArray &body) {
    while (true) {
        const auto end = data.indexOf("\r\n");
        if (end == -1)
            return Parse::More;
        bool valid;
        const auto length = data.first(end).toInt(&valid, 16);
        if (!valid || length < 0 || length > maxBody - body.size())
            return Parse::Invalid;
        data = data.sliced(end + 2);
        if (data.size() < length + 2)
            return Parse::More;
        if (data.sliced(length, 2) != "\r\n")
            return Parse::Invalid;
        if (length == 0)
            return data.size() == 2 ? Parse::Complete : Parse::Invalid;
        body.append(data.first(length));
        data = data.sliced(length + 2);
    }
}

Parse parse(const QByteArray &data, LocalRequest &request) {
    const auto end = data.indexOf("\r\n\r\n");
    if (end < 0)
        return Parse::More;
    auto headers = data.first(end).split('\n');
    const auto line = headers.takeFirst().trimmed().split(' ');
    if (line.size() != 3 || !line[1].startsWith('/') || (line[2] != "HTTP/1.1" && line[2] != "HTTP/1.0"))
        return Parse::Invalid;
    request.method = line[0];
    request.path = line[1];
    bool chunks = false;
    int length = -1;
    for (const auto &header : headers) {
        const auto colon = header.indexOf(':');
        if (colon <= 0)
            return Parse::Invalid;
        const auto key = header.first(colon).trimmed().toLower();
        const auto value = header.sliced(colon + 1).trimmed();
        if (key == "content-length") {
            if (length >= 0 || chunks)
                return Parse::Invalid;
            bool valid;
            length = value.toInt(&valid);
            if (!valid || length < 0 || length > maxBody)
                return Parse::Invalid;
        } else if (key == "transfer-encoding") {
            if (chunks || length >= 0 || value.toLower() != "chunked")
                return Parse::Invalid;
            chunks = true;
        } else if (key == "origin") {
            request.hasOrigin = true;
        } else if (key == "authorization") {
            if (!request.authorization.isEmpty())
                return Parse::Invalid;
            request.authorization = value;
        } else if (key == "range") {
            static const QRegularExpression range(R"(^bytes=(?:[0-9]+-[0-9]*|-[0-9]+)$)");
            if (!request.range.isEmpty() || !range.match(QString::fromLatin1(value)).hasMatch())
                return Parse::Invalid;
            request.range = value;
        }
    }
    const auto body = QByteArrayView(data).sliced(end + 4);
    if (chunks)
        return parseChunks(body, request.body);
    length = qMax(0, length);
    if (body.size() < length)
        return Parse::More;
    if (body.size() != length)
        return Parse::Invalid;
    request.body = body.toByteArray();
    return Parse::Complete;
}

}

QUrl Endpoint::url() const {
    QUrl url;
    url.setScheme("http");
    url.setHost(address.toString());
    url.setPort(port);
    return url;
}

bool localAddress(const QHostAddress &address) {
    if (address.isLoopback())
        return true;
    if (address.protocol() == QAbstractSocket::IPv6Protocol)
        return (address.toIPv6Address()[0] & 0xfe) == 0xfc && address.scopeId().isEmpty();
    if (address.protocol() != QAbstractSocket::IPv4Protocol)
        return false;
    const auto ip = address.toIPv4Address();
    return (ip >> 24) == 10 || (ip >> 20) == 0xac1 || (ip >> 16) == 0xc0a8;
}

std::optional<Endpoint> parseEndpoint(const QString &text, quint16 defaultPort) {
    QString address = text.trimmed();
    if (defaultPort && address.contains("://"))
        return std::nullopt;
    if (address.startsWith("http://", Qt::CaseInsensitive))
        address.remove(0, 7);
    if (address.endsWith('/'))
        address.chop(1);
    const QHostAddress literal(address);
    if (defaultPort && literal.protocol() == QAbstractSocket::IPv6Protocol && localAddress(literal))
        return Endpoint{literal, defaultPort};
    static const QRegularExpression pattern(
        R"(^(\[[0-9a-fA-F:]+\]|[0-9]{1,3}(?:\.[0-9]{1,3}){3})(?::([0-9]{1,5}))?$)");
    const auto match = pattern.match(address);
    if (!match.hasMatch())
        return std::nullopt;
    auto host = match.captured(1);
    if (host.startsWith('['))
        host = host.mid(1, host.size() - 2);
    const QHostAddress ip(host);
    const int port = match.captured(2).isEmpty() ? defaultPort : match.captured(2).toInt();
    if (!localAddress(ip) || port < 1 || port > 65535 ||
        (ip.protocol() == QAbstractSocket::IPv4Protocol && ip.toString() != host))
        return std::nullopt;
    return Endpoint{ip, static_cast<quint16>(port)};
}

QNetworkRequest singleRequest(const QUrl &url) {
    QNetworkRequest request(url);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
    request.setTransferTimeout(15000);
    return request;
}

QByteArray sessionId() {
    quint32 random[8];
    QRandomGenerator::system()->fillRange(random);
    return QByteArray(reinterpret_cast<const char *>(random), sizeof(random))
        .toBase64(QByteArray::Base64UrlEncoding | QByteArray::OmitTrailingEquals);
}

LocalServer::LocalServer(QObject *parent) : QTcpServer(parent) {
    setProxy(QNetworkProxy::NoProxy);
}

void LocalServer::stopListening() {
    close();
    const auto clients = std::exchange(clients_, {});
    for (auto *client : clients)
        client->abort();
}

void LocalServer::incomingConnection(qintptr descriptor) {
    auto *client = new QTcpSocket(this);
    client->setReadBufferSize(maxRequest);
    if (!client->setSocketDescriptor(descriptor) || clients_.size() >= maxClients ||
        !accepts(client->peerAddress())) {
        client->abort();
        client->deleteLater();
        return;
    }
    clients_.insert(client);
    connect(client, &QTcpSocket::disconnected, this, [this, client] {
        clients_.remove(client);
        client->deleteLater();
    });
    auto *timeout = new QTimer(client);
    timeout->setSingleShot(true);
    connect(timeout, &QTimer::timeout, client, &QTcpSocket::abort);
    timeout->start(requestTimeoutMs);
    connect(client, &QTcpSocket::readyRead, this, [this, client, timeout] {
        const auto data = client->peek(maxRequest);
        LocalRequest request;
        const auto result = parse(data, request);
        if (result == Parse::More && data.size() < maxRequest)
            return;
        timeout->stop();
        QObject::disconnect(client, &QTcpSocket::readyRead, this, nullptr);
        client->readAll();
        if (result != Parse::Complete) {
            respond(client, 400);
            return;
        }
        received(client, request);
    });
}

void LocalServer::respond(QTcpSocket *socket, int status, const QByteArray &body) {
    const auto code = QByteArray::number(status);
    socket->write("HTTP/1.1 " + code + (status == 200 ? " OK" : " Error") +
                  "\r\nConnection: close\r\nContent-Type: application/json\r\n"
                  "Cache-Control: no-store\r\nContent-Length: " +
                  QByteArray::number(body.size()) + "\r\n\r\n" + body);
    socket->disconnectFromHost();
}

}
