#include "tv.h"

#include <QJsonDocument>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QRandomGenerator>
#include <QRegularExpression>

namespace videre::cast {
namespace {

constexpr int pairingMinutes = 5;
constexpr int attemptsPerMinute = 6;
constexpr int commandIntervalMs = 150;
constexpr int maximumPositionSeconds = 7 * 24 * 60 * 60;
constexpr int maximumReplyBytes = 1024;

}

bool validVideoId(const QString &id) {
    static const QRegularExpression pattern("^[A-Za-z0-9_-]{11}$");
    return id.size() == 11 && pattern.match(id).hasMatch();
}

TvReceiver::TvReceiver(QObject *parent) : LocalServer(parent) {
    expiry_.setSingleShot(true);
    connect(&expiry_, &QTimer::timeout, this, &TvReceiver::stop);
}

bool TvReceiver::start(const QHostAddress &local) {
    if (isListening() || !localAddress(local) || !listen(local))
        return false;
    const auto random = QRandomGenerator::system()->bounded(1000000);
    code_ = QString::number(random).rightJustified(6, '0');
    expiry_.start(std::chrono::minutes(pairingMinutes));
    elapsed_.start();
    emit changed();
    return true;
}

void TvReceiver::clear() {
    expiry_.stop();
    attempts_.clear();
    lastCommand_.invalidate();
    sender_.clear();
    session_.clear();
    code_.clear();
}

void TvReceiver::stop() {
    stopListening();
    clear();
    emit changed();
}

bool TvReceiver::accepts(const QHostAddress &peer) const {
    return isListening() && localAddress(peer) && serverAddress().isLoopback() == peer.isLoopback() &&
           (!paired() || peer == sender_);
}

void TvReceiver::received(QTcpSocket *socket, const LocalRequest &request) {
    if (!accepts(socket->peerAddress()) || request.hasOrigin)
        return respond(socket, 403);
    if (request.method != "POST")
        return respond(socket, 405);
    const auto json = QJsonDocument::fromJson(request.body);
    if (!json.isObject())
        return respond(socket, 400);
    const auto body = json.object();
    if (request.path == "/pair") {
        const auto now = elapsed_.elapsed();
        while (!attempts_.isEmpty() && now - attempts_.first() >= 60000)
            attempts_.removeFirst();
        if (attempts_.size() >= attemptsPerMinute)
            return respond(socket, 429);
        attempts_.append(now);
        if (paired() || code_.isEmpty() || now >= pairingMinutes * 60000 ||
            body.value("code").toString() != code_)
            return respond(socket, 401);
        expiry_.stop();
        code_.clear();
        sender_ = socket->peerAddress();
        session_ = sessionId();
        const QJsonObject result{{"token", QString::fromLatin1(session_)}};
        respond(socket, 200, QJsonDocument(result).toJson(QJsonDocument::Compact));
        emit changed();
        return;
    }
    if (request.path != "/command")
        return respond(socket, 404);
    if (!paired() || request.authorization != "Bearer " + session_)
        return respond(socket, 401);
    const auto action = body.value("action").toString();
    if (action == "disconnect") {
        respond(socket, 200);
        close();
        clear();
        emit changed();
        return;
    }
    if (lastCommand_.isValid() && lastCommand_.elapsed() < commandIntervalMs)
        return respond(socket, 429);
    if (action == "load") {
        const auto id = body.value("videoId").toString();
        const auto position = body.value("position").toInt(-1);
        const auto playing = body.value("playing");
        if (!validVideoId(id) || position < 0 || position > maximumPositionSeconds || !playing.isBool())
            return respond(socket, 400);
        lastCommand_.start();
        respond(socket, 200);
        emit loadRequested(id, position * 1000LL, playing.toBool());
    } else if (action == "play" || action == "pause") {
        lastCommand_.start();
        respond(socket, 200);
        emit pauseRequested(action == "pause");
    } else {
        respond(socket, 400);
    }
}

TvSender::TvSender(QObject *parent) : QObject(parent) {
    client_.setProxy(QNetworkProxy::NoProxy);
}

void TvSender::pair(const QString &address, const QString &code) {
    if (busy() || paired())
        return;
    const auto endpoint = parseEndpoint(address);
    if (!endpoint)
        return emit failed(tr("Enter the private IP address and port shown on the TV."));
    static const QRegularExpression digits("^[0-9]{6}$");
    if (code.size() != 6 || !digits.match(code).hasMatch())
        return emit failed(tr("Enter the six-digit code shown on the TV."));
    url_ = endpoint->url();
    post({{"code", code}});
}

void TvSender::load(const QString &id, qint64 positionMs, bool play) {
    if (!paired() || busy())
        return;
    if (!validVideoId(id) || positionMs < 0 || positionMs / 1000 > maximumPositionSeconds)
        return emit failed(tr("Select a Videre video to send to the TV."));
    post({{"action", "load"}, {"videoId", id}, {"position", positionMs / 1000}, {"playing", play}});
}

void TvSender::pause(bool paused) {
    if (paired() && !busy())
        post({{"action", paused ? "pause" : "play"}});
}

void TvSender::disconnectFromTv() {
    if (paired() && !busy())
        post({{"action", "disconnect"}});
    else
        reset();
}

void TvSender::reset() {
    if (pending_) {
        auto *pending = std::exchange(pending_, nullptr);
        pending->abort();
    }
    session_.clear();
    url_.clear();
    client_.clearConnectionCache();
    emit changed();
}

void TvSender::post(const QJsonObject &body) {
    const auto action = body.value("action").toString("pair");
    QUrl url = url_;
    url.setPath(action == "pair" ? "/pair" : "/command");
    auto request = singleRequest(url);
    request.setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
    if (paired())
        request.setRawHeader("Authorization", "Bearer " + session_);
    auto *reply = client_.post(request, QJsonDocument(body).toJson(QJsonDocument::Compact));
    pending_ = reply;
    reply->setReadBufferSize(maximumReplyBytes + 1);
    connect(reply, &QNetworkReply::readyRead, reply, [reply] {
        if (reply->bytesAvailable() > maximumReplyBytes)
            reply->abort();
    });
    connect(reply, &QNetworkReply::finished, this, [this, reply, action] {
        reply->deleteLater();
        if (reply != pending_)
            return;
        pending_ = nullptr;
        const auto status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const auto result = reply->isReadable() ? QJsonDocument::fromJson(reply->readAll()) : QJsonDocument();
        bool success = reply->error() == QNetworkReply::NoError && status == 200 && result.isObject();
        if (action == "pair" && success) {
            const auto value = result.object().value("token").toString();
            static const QRegularExpression tokenPattern(R"(\A[A-Za-z0-9_-]{32,128}={0,2}\z)");
            success = tokenPattern.match(value).hasMatch();
            if (success)
                session_ = value.toLatin1();
        }
        if (action == "disconnect" || status == 401 || (action == "pair" && !success))
            reset();
        else
            emit changed();
        if (success)
            emit sent(action);
        else if (status == 401)
            emit failed(tr("Pairing expired or the code was incorrect. Start receiving again."));
        else if (status == 429)
            emit failed(tr("The TV is busy. Wait a moment and try again."));
        else
            emit failed(tr("The TV could not accept the request. Check the address and connection."));
    });
    emit changed();
}

}
