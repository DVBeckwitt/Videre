#include "share.h"
#include "mixes.h"

#include <QFile>
#include <QJsonDocument>
#include <QNetworkProxy>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <algorithm>
#include <utility>

namespace videre::mixes {
namespace {

constexpr int maxConnections = 16;
constexpr int maxGuests = 12;
constexpr int maxJoinsPerMinute = 24;
constexpr int maxRequests = 128;
constexpr int maxPending = 4;
constexpr int maxResults = 12;
constexpr int retainedResults = 3 * maxResults;
constexpr int maxBody = 1024;
constexpr int maxHeader = 8192;
constexpr qint64 minimumSearchIntervalMs = 4000;
constexpr auto invitationLifetime = std::chrono::minutes(10);

QString makeSecret() {
    quint32 words[6];
    QRandomGenerator::system()->fillRange(words);
    const auto bytes = QByteArray::fromRawData(reinterpret_cast<const char *>(words), sizeof(words));
    return QString::fromLatin1(bytes.toBase64(QByteArray::Base64UrlEncoding | QByteArray::OmitTrailingEquals));
}

QByteArray statusLine(int status) {
    switch (status) {
    case 200: return "200 OK";
    case 400: return "400 Bad Request";
    case 401: return "401 Unauthorized";
    case 403: return "403 Forbidden";
    case 404: return "404 Not Found";
    case 405: return "405 Method Not Allowed";
    case 408: return "408 Request Timeout";
    case 409: return "409 Conflict";
    case 410: return "410 Gone";
    case 422: return "422 Unprocessable Entity";
    case 429: return "429 Too Many Requests";
    default: return "503 Service Unavailable";
    }
}

void respond(QTcpSocket *client, int status, const QByteArray &body, const QByteArray &type) {
    if (!client || client->state() != QAbstractSocket::ConnectedState)
        return;
    const auto header = "HTTP/1.1 " + statusLine(status) + "\r\nContent-Type: " + type +
        "\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n"
        "Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; "
        "connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'\r\n"
        "Connection: close\r\nContent-Length: " + QByteArray::number(body.size()) + "\r\n\r\n";
    client->write(header);
    client->write(body);
    client->disconnectFromHost();
}

void reply(QTcpSocket *client, int status, const QJsonObject &data = {}) {
    respond(client, status, QJsonDocument(data).toJson(QJsonDocument::Compact), "application/json");
}

void serve(QTcpSocket *client, const QByteArray &path) {
    QString file;
    QByteArray type;
    if (path == "/") {
        file = "queue.html";
        type = "text/html";
    } else if (path == "/queue.js") {
        file = "queue.js";
        type = "text/javascript";
    } else if (path == "/queue.css") {
        file = "queue.css";
        type = "text/css";
    } else {
        return reply(client, 404);
    }
    QFile asset(":/queue/" + file);
    if (!asset.open(QIODevice::ReadOnly))
        return reply(client, 503);
    respond(client, 200, asset.readAll(), type + "; charset=utf-8");
}

bool allowed(const MediaItem &item) {
    static const QRegularExpression id(R"(\A[A-Za-z0-9_-]{11}\z)");
    return item.isPublic && item.kind == Kind::Song && !item.live && id.match(item.id).hasMatch() &&
           !item.url.isLocalFile() && !item.extra.value("isUpcoming").toBool() &&
           !item.extra.value("authenticated").toBool() && item.extra.value("isListed").toBool(true);
}

}

SharedQueue::SharedQueue(App &app, QObject *parent) : QObject(parent), app(app) {
    server.setProxy(QNetworkProxy::NoProxy);
    expiry.setSingleShot(true);
    expiry.setTimerType(Qt::PreciseTimer);
    expiry.setInterval(invitationLifetime);
    connect(&expiry, &QTimer::timeout, this, &SharedQueue::changed);
    connect(&server, &QTcpServer::newConnection, this, &SharedQueue::accept);
    connect(&app, &App::queryFinished, this, &SharedQueue::completeSearch);
    connect(&app, &App::resolved, this, &SharedQueue::completeAdd);
    connect(&app.store(), &Store::profileAboutToChange, this, &SharedQueue::stop);
    connect(&app.store(), &Store::instancesChanged, this, &SharedQueue::stop);
    connect(&app, &App::accountSessionChanged, this, &SharedQueue::stop);
    connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
        if (key == "incognito" || key.startsWith("network/"))
            stop();
    });
}

SharedQueue::~SharedQueue() { stop(); }

bool SharedQueue::local(const QHostAddress &address) {
    if (address.protocol() != QAbstractSocket::IPv4Protocol)
        return false;
    return address.isLoopback() || address.isInSubnet(QHostAddress("10.0.0.0"), 8) ||
           address.isInSubnet(QHostAddress("172.16.0.0"), 12) ||
           address.isInSubnet(QHostAddress("192.168.0.0"), 16) ||
           address.isInSubnet(QHostAddress("169.254.0.0"), 16);
}

bool SharedQueue::start(const QHostAddress &address) {
    if (active() || !local(address) || app.store().setting("incognito", false).toBool() ||
        !server.listen(address, 0))
        return false;
    elapsed.start();
    pin = QString("%1").arg(QRandomGenerator::system()->bounded(100000000), 8, 10, QChar('0'));
    secret = makeSecret();
    expiry.start();
    emit changed();
    return true;
}

void SharedQueue::stop() {
    if (!active())
        return;
    server.close();
    expiry.stop();
    pin.clear();
    secret.clear();
    participants.clear();
    joins.clear();
    nextGuest = 0;
    if (searchId)
        app.cancel(std::exchange(searchId, 0));
    if (resolveId)
        app.cancel(std::exchange(resolveId, 0));
    adding.clear();
    searching.clear();
    searchSocket.clear();
    const auto clients = connections.values();
    for (auto *client : clients)
        client->abort();
    emit changed();
}

bool SharedQueue::active() const { return server.isListening(); }

bool SharedQueue::canInvite() const {
    return active() && elapsed.elapsed() < std::chrono::duration_cast<std::chrono::milliseconds>(invitationLifetime).count();
}

QString SharedQueue::address() const {
    if (!active())
        return {};
    return "http://" + server.serverAddress().toString() + ":" + QString::number(server.serverPort());
}

QString SharedQueue::invitation() const { return canInvite() ? address() + "/#" + secret : QString(); }
QString SharedQueue::code() const { return canInvite() ? pin : QString(); }

QList<int> SharedQueue::guests() const {
    QList<int> numbers;
    for (const auto &guest : participants)
        numbers.append(guest.number);
    std::sort(numbers.begin(), numbers.end());
    return numbers;
}

void SharedQueue::revoke(int guest) {
    for (auto it = participants.begin(); it != participants.end(); ++it) {
        if (it->number == guest) {
            participants.erase(it);
            break;
        }
    }
    if (searchId && !participants.contains(searching)) {
        app.cancel(std::exchange(searchId, 0));
        reply(searchSocket, 401);
        searchSocket.clear();
        searching.clear();
    }
    if (!adding.isEmpty() && !participants.contains(adding.first().guest)) {
        if (resolveId)
            app.cancel(std::exchange(resolveId, 0));
        startNext();
    }
    emit changed();
}

void SharedQueue::accept() {
    while (auto *client = server.nextPendingConnection()) {
        connect(client, &QTcpSocket::disconnected, this, [this, client] {
            connections.remove(client);
            client->deleteLater();
        });
        if (!local(client->peerAddress())) {
            reply(client, 403);
            continue;
        }
        if (connections.size() >= maxConnections) {
            reply(client, 429);
            continue;
        }
        connections.insert(client);
        client->setReadBufferSize(maxHeader + maxBody + 1);
        auto *timer = new QTimer(client);
        timer->setSingleShot(true);
        connect(timer, &QTimer::timeout, client, [client] { reply(client, 408); });
        timer->start(std::chrono::seconds(4));
        connect(client, &QTcpSocket::readyRead, this, [this, client, timer] { read(client, timer); });
        if (client->bytesAvailable())
            read(client, timer);
    }
}

void SharedQueue::read(QTcpSocket *client, QTimer *timeout) {
    const auto bytes = client->peek(maxHeader + maxBody + 1);
    const auto end = bytes.indexOf("\r\n\r\n");
    if (end < 0 && bytes.size() < maxHeader)
        return;
    if (end < 0 || end + 4 > maxHeader)
        return reply(client, 400);
    const auto lines = bytes.first(end).split('\n');
    const auto request = lines.first().trimmed().split(' ');
    if (request.size() != 3 || request.at(2) != "HTTP/1.1")
        return reply(client, 400);
    QHash<QByteArray, QByteArray> headers;
    for (qsizetype i = 1; i < lines.size(); ++i) {
        const auto &line = lines.at(i);
        const auto colon = line.indexOf(':');
        if (colon < 1)
            return reply(client, 400);
        const auto key = line.first(colon).toLower();
        if (headers.contains(key))
            return reply(client, 400);
        headers.insert(key, line.mid(colon + 1).trimmed());
    }
    if (headers.value("host") != address().mid(7).toLatin1() || headers.contains("transfer-encoding"))
        return reply(client, 403);
    if (request.first() == "GET")
        return serve(client, request.at(1));
    if (request.first() != "POST")
        return reply(client, 405);
    if (headers.value("origin") != address().toLatin1())
        return reply(client, 403);
    bool ok = false;
    const int length = headers.value("content-length").toInt(&ok);
    if (!ok || length < 2 || length > maxBody ||
        headers.value("content-type").split(';').first().trimmed().toLower() != "application/json")
        return reply(client, 400);
    if (bytes.size() < end + 4 + length)
        return;
    const auto json = QJsonDocument::fromJson(bytes.mid(end + 4, length));
    if (!json.isObject() || bytes.size() != end + 4 + length)
        return reply(client, 400);
    QObject::disconnect(client, &QTcpSocket::readyRead, this, nullptr);
    timeout->start(std::chrono::seconds(30));
    post(client, request.at(1), QString::fromLatin1(headers.value("x-queue-guest")), json.object());
}

void SharedQueue::post(QTcpSocket *client, const QByteArray &path, const QString &key,
                       const QJsonObject &data) {
    const qint64 now = elapsed.elapsed();
    if (path == "/join") {
        if (!canInvite())
            return reply(client, 410);
        while (!joins.isEmpty() && now - joins.first() >= 60000)
            joins.removeFirst();
        if (joins.size() >= maxJoinsPerMinute || participants.size() >= maxGuests)
            return reply(client, 429);
        joins.append(now);
        const auto code = data.value("code").toString();
        if (code != pin && code != secret)
            return reply(client, 403);
        const auto token = makeSecret();
        participants[token].number = ++nextGuest;
        reply(client, 200, {{"key", token}});
        emit changed();
        return;
    }

    auto it = participants.find(key);
    if (it == participants.end())
        return reply(client, 401);
    Guest &guest = it.value();
    if (path == "/search") {
        const auto term = data.value("query").toString().trimmed();
        if (term.size() < 2 || !validName(term, 100))
            return reply(client, 400);
        if (searchId || !adding.isEmpty() ||
            (guest.lastQuery >= 0 && now - guest.lastQuery < minimumSearchIntervalMs))
            return reply(client, 429);
        guest.lastQuery = now;
        Query query;
        query.type = QueryType::MusicSearch;
        query.text = term;
        query.options = {{"type", "songs"}};
        searchSocket = client;
        searching = key;
        searchId = app.query(query);
        QTimer::singleShot(std::chrono::seconds(20), this, [this, id = searchId] {
            if (id != searchId)
                return;
            app.cancel(std::exchange(searchId, 0));
            reply(searchSocket, 503);
            searchSocket.clear();
            searching.clear();
        });
        return;
    }

    if (path != "/add")
        return reply(client, 404);
    static const QRegularExpression requestId(R"(\A[A-Za-z0-9_-]{16,64}\z)");
    const auto request = data.value("requestId").toString();
    const auto token = data.value("candidate").toString();
    if (!requestId.match(request).hasMatch() || token.isEmpty())
        return reply(client, 400);
    const auto previous = guest.requests.constFind(request);
    if (previous != guest.requests.constEnd()) {
        if (previous->candidate != token)
            return reply(client, 409);
        if (previous->result)
            return reply(client, previous->result);
        for (auto &pending : adding) {
            if (pending.guest == key && pending.request == request) {
                pending.clients.append(client);
                return;
            }
        }
        return reply(client, 503);
    }
    const auto song = guest.candidates.constFind(token);
    if (song == guest.candidates.constEnd())
        return reply(client, 404);
    if (adding.size() >= maxPending || guest.requests.size() >= maxRequests)
        return reply(client, 429);
    guest.requests.insert(request, Guest::Request{token, 0});
    adding.append(Pending{key, request, song.value(), {client}});
    startNext();
}

static bool visibleSong(const Store &store, const MediaItem &song) {
    if (!allowed(song) || store.contains("hidden", song))
        return false;
    if (song.authorId.isEmpty())
        return true;
    MediaItem author;
    author.id = song.authorId;
    for (const auto kind : {Kind::Artist, Kind::Channel}) {
        author.kind = kind;
        if (store.contains("blockedChannels", author))
            return false;
    }
    return true;
}

void SharedQueue::completeSearch(quint64 id, const Result &result) {
    if (!id || id != searchId)
        return;
    searchId = 0;
    auto client = searchSocket;
    searchSocket.clear();
    auto it = participants.find(searching);
    searching.clear();
    if (it == participants.end())
        return reply(client, 401);
    if (!result.error.isEmpty())
        return reply(client, 503);
    auto &guest = it.value();
    QSet<QString> seen;
    QJsonArray rows;
    for (const auto &song : result.items) {
        if (seen.contains(song.id) || !visibleSong(app.store(), song))
            continue;
        seen.insert(song.id);
        const auto token = makeSecret();
        guest.candidates.insert(token, song);
        guest.order.append(token);
        rows.append(QJsonObject{{"candidate", token}, {"title", song.title}, {"artist", song.author}});
        if (rows.size() == maxResults)
            break;
    }
    while (guest.order.size() > retainedResults)
        guest.candidates.remove(guest.order.takeFirst());
    reply(client, 200, {{"results", rows}});
}

void SharedQueue::startNext() {
    if (resolveId)
        return;
    while (!adding.isEmpty() && !participants.contains(adding.first().guest)) {
        const auto removed = adding.takeFirst();
        for (const auto &client : removed.clients)
            reply(client, 401);
    }
    if (adding.isEmpty())
        return;
    resolveId = app.resolve(adding.first().item, true);
    QTimer::singleShot(std::chrono::seconds(20), this, [this, id = resolveId] {
        if (id != resolveId)
            return;
        app.cancel(std::exchange(resolveId, 0));
        const auto expired = adding.takeFirst();
        auto guest = participants.find(expired.guest);
        if (guest != participants.end())
            guest->requests.remove(expired.request);
        for (const auto &client : expired.clients)
            reply(client, 503);
        startNext();
    });
}

void SharedQueue::completeAdd(quint64 id, const Source &source) {
    if (!id || id != resolveId)
        return;
    resolveId = 0;
    const auto pending = adding.takeFirst();
    auto it = participants.find(pending.guest);
    int status = 401;
    if (it != participants.end()) {
        bool playable = source.error.isEmpty() && source.item.id == pending.item.id &&
                        source.url.isValid() && !source.url.isEmpty() &&
                        visibleSong(app.store(), pending.item);
        status = playable ? 200 : 422;
        it->requests[pending.request].result = status;
        if (playable)
            app.enqueue(pending.item);
    }
    for (const auto &client : pending.clients)
        reply(client, status);
    startNext();
}

}
