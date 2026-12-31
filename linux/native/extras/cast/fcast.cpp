#include "fcast.h"

#include <QJsonDocument>
#include <QNetworkProxy>
#include <QtEndian>
#include <cmath>

namespace videre::cast {
namespace {
using namespace std::chrono_literals;
constexpr quint32 maximumPacket = 32000;
constexpr auto connectTimeout = 4s;
constexpr auto startupTimeout = 14s;
constexpr auto pingInterval = 3s;
constexpr auto heartbeatLimit = 9s;
constexpr auto sessionLimit = 8h;
constexpr qint64 progressThresholdMs = 200;
constexpr qint64 initialToleranceMs = 20000;
constexpr qint64 maximumPositionMs = 365LL * 24 * 3600 * 1000;

enum Op : quint8 {
    Play = 1,
    Pause = 2,
    Resume = 3,
    Stop = 4,
    Seek = 5,
    PlaybackUpdate = 6,
    PlaybackError = 9,
    Version = 11,
    Ping = 12,
    Pong = 13,
    Initial = 14,
    PlayUpdate = 15
};
}

Fcast::Fcast(QObject *parent) : QObject(parent) {
    socket_.setProxy(QNetworkProxy::NoProxy);
    socket_.setReadBufferSize(maximumPacket + 4);
    deadline_.setSingleShot(true);
    connect(&deadline_, &QTimer::timeout, this, [this] {
        if (active_)
            finish(tr("The casting session expired."), true);
        else if (content_.isEmpty())
            finish(tr("The FCast receiver did not respond. Check its IP address."));
        else
            retry();
    });
    connect(&heartbeat_, &QTimer::timeout, this, [this] {
        if (lastPacket_.hasExpired(heartbeatLimit / 1ms))
            finish(tr("Lost connection to the FCast receiver."));
        else
            send(Ping);
    });
    connect(&socket_, &QTcpSocket::connected, this, [this] {
        lastPacket_.start();
        deadline_.start(connectTimeout);
        heartbeat_.start(pingInterval);
        send(Version, {{"version", 3}});
        send(Ping);
    });
    connect(&socket_, &QTcpSocket::readyRead, this, &Fcast::read);
    connect(&socket_, &QTcpSocket::errorOccurred, this,
            [this] { finish(tr("Could not reach the FCast receiver.")); });
    connect(&socket_, &QTcpSocket::disconnected, this,
            [this] { finish(tr("The FCast receiver disconnected.")); });
}

Fcast::~Fcast() {
    if (!closed_) {
        disconnect(this, nullptr, nullptr, nullptr);
        stop();
    }
}

void Fcast::start(const Endpoint &endpoint, Media media, const QString &title, qint64 positionMs,
                  std::optional<Media> fallback) {
    if (started_ || closed_)
        return;
    started_ = true;
    if (!localAddress(endpoint.address) || !endpoint.port || media.tracks.isEmpty() || positionMs < 0 ||
        positionMs > maximumPositionMs)
        return finish(tr("Select a compatible video and a private receiver address."));
    media_ = std::move(media);
    fallback_ = std::move(fallback);
    title_ = title.left(512);
    positionMs_ = positionMs;
    deadline_.start(connectTimeout);
    socket_.connectToHost(endpoint.address, endpoint.port);
}

void Fcast::send(quint8 opcode, const QJsonObject &body) {
    const auto payload = body.isEmpty() ? QByteArray{} : QJsonDocument(body).toJson(QJsonDocument::Compact);
    const auto length = payload.size() + 1;
    if (length > maximumPacket || socket_.bytesToWrite() > maximumPacket)
        return finish(tr("Cannot send the FCast instruction."));
    QByteArray packet(5, '\0');
    qToLittleEndian<quint32>(length, packet.data());
    packet[4] = static_cast<char>(opcode);
    packet += payload;
    if (socket_.write(packet) != packet.size())
        finish(tr("The FCast receiver disconnected."));
}

void Fcast::read() {
    while (!closed_ && socket_.bytesAvailable() >= 4) {
        const auto size = qFromLittleEndian<quint32>(socket_.peek(4).constData());
        if (!size || size > maximumPacket)
            return finish(tr("Invalid FCast message."));
        if (socket_.bytesAvailable() < size + 4)
            return;
        const auto packet = socket_.read(size + 4);
        lastPacket_.restart();
        handle(static_cast<quint8>(packet[4]), packet.sliced(5));
    }
}

void Fcast::handle(quint8 opcode, const QByteArray &payload) {
    if (opcode == Ping)
        return send(Pong);
    if (opcode == Pong && content_.isEmpty())
        return load();
    if (opcode == PlaybackError && !content_.isEmpty())
        return retry();
    if (opcode != Version && opcode != PlayUpdate && opcode != PlaybackUpdate)
        return;
    const auto json = QJsonDocument::fromJson(payload);
    if (!json.isObject())
        return finish(tr("Invalid FCast response."));
    const auto body = json.object();
    if (opcode == Version) {
        if (body.value("version").toInt() >= 3)
            send(Initial, {{"appName", "Videre"}});
        return;
    }
    if (content_.isEmpty())
        return;
    if (opcode == PlayUpdate) {
        const auto url =
            body.value("playData").toObject().value("url").toString(body.value("url").toString());
        if (!url.isEmpty() && url != content_)
            return finish(tr("Another sender is using the receiver."));
        if (url == content_)
            verified_ = true;
        return;
    }
    const int state = body.value("state").toInt(-1);
    if (state == 0 && active_) {
        playing_ = false;
        return finish({});
    }
    const double seconds = body.value("time").toDouble(-1);
    if ((state != 1 && state != 2) || !std::isfinite(seconds) || seconds < 0 ||
        seconds > maximumPositionMs / 1000.0)
        return;
    const auto ms = qRound64(seconds * 1000);
    if (!active_) {
        if (state != 1 || !relay_.servedMedia() || ms < positionMs_ || ms - positionMs_ > initialToleranceMs)
            return;
        if (firstProgress_ < 0)
            firstProgress_ = ms;
        if (ms - firstProgress_ < progressThresholdMs)
            return;
        active_ = true;
        deadline_.start(sessionLimit);
        fallback_.reset();
        positionMs_ = ms;
        playing_ = true;
        emit activated();
        if (!closed_)
            emit progress(positionMs_, playing_);
        return;
    }
    positionMs_ = ms;
    playing_ = state == 1;
    emit progress(positionMs_, playing_);
}

void Fcast::load() {
    const auto mime = media_.mime();
    const auto relay = relay_.open(socket_.localAddress(), socket_.peerAddress(), std::move(media_));
    if (relay.isEmpty())
        return finish(tr("Could not open a local media connection to this receiver."));
    content_ = relay.toString();
    firstProgress_ = -1;
    verified_ = false;
    deadline_.start(startupTimeout);
    send(Play, {{"url", content_},
                {"container", mime},
                {"time", positionMs_ / 1000.0},
                {"metadata", QJsonObject{{"type", 0}, {"title", title_}}}});
}

void Fcast::retry() {
    if (active_ || !fallback_)
        return finish(tr("The FCast receiver could not play this video."), true);
    relay_.stop();
    media_ = std::move(*fallback_);
    fallback_.reset();
    load();
}

void Fcast::pause(bool paused) {
    if (active_) {
        send(paused ? Pause : Resume);
        if (!closed_) {
            playing_ = !paused;
            emit progress(positionMs_, playing_);
        }
    }
}

void Fcast::seek(qint64 ms) {
    if (active_ && ms >= 0 && ms <= maximumPositionMs)
        send(Seek, {{"time", ms / 1000.0}});
}

void Fcast::stop() {
    finish({}, true);
}

void Fcast::finish(const QString &error, bool stopReceiver) {
    if (closed_)
        return;
    closed_ = true;
    deadline_.stop();
    heartbeat_.stop();
    if (stopReceiver && (verified_ || active_) && socket_.state() == QAbstractSocket::ConnectedState) {
        send(Stop);
        socket_.flush();
        socket_.disconnectFromHost();
    } else {
        socket_.abort();
    }
    relay_.stop();
    fallback_.reset();
    media_ = {};
    active_ = false;
    emit finished(error);
}

}
