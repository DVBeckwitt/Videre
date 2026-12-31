#include "relay.h"

#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QRegularExpression>
#include <QTimer>

namespace videre::cast {
namespace {

constexpr qint64 windowBytes = 64 * 1024;
constexpr qint64 maximumCaptionBytes = 256 * 1024;
constexpr auto idleTimeout = std::chrono::seconds(30);
constexpr auto cors = "Access-Control-Allow-Origin: *\r\n"
                      "Access-Control-Expose-Headers: Content-Length, Content-Range, Accept-Ranges\r\n";

QByteArray headers(int status, const QByteArray &mime) {
    QByteArray line = "HTTP/1.1 200 OK\r\n";
    if (status == 206)
        line = "HTTP/1.1 206 Partial Content\r\n";
    else if (status == 416)
        line = "HTTP/1.1 416 Range Not Satisfiable\r\n";
    return line + "Connection: close\r\nCache-Control: no-store\r\nContent-Type: " + mime + "\r\n" + cors;
}

class Transfer final : public QObject {
public:
    Transfer(QTcpSocket *socket, const LocalRequest &request, const Stream &track,
             QNetworkAccessManager &network, bool &served)
        : QObject(socket), socket_(socket), served_(served), head_(request.method == "HEAD"),
          mime_(track.mime.toLatin1()) {
        timeout_.setSingleShot(true);
        connect(&timeout_, &QTimer::timeout, socket, &QTcpSocket::abort);
        connect(socket, &QTcpSocket::disconnected, this, &Transfer::cancel);
        connect(socket, &QTcpSocket::bytesWritten, this, &Transfer::pump);
        timeout_.start(idleTimeout);
        if (track.url.isLocalFile()) {
            file_.setFileName(track.url.toLocalFile());
            if (!file_.open(QIODevice::ReadOnly) || file_.size() != track.size) {
                fail();
                return;
            }
            beginFile(request.range);
            return;
        }
        auto upstream = singleRequest(track.url);
        upstream.setRawHeader("Accept-Encoding", "identity");
        if (!request.range.isEmpty() && mime_ != "text/vtt")
            upstream.setRawHeader("Range", request.range);
        reply_ = head_ ? network.head(upstream) : network.get(upstream);
        reply_->setReadBufferSize(mime_ == "text/vtt" ? maximumCaptionBytes + 1 : windowBytes);
        connect(reply_, &QNetworkReply::metaDataChanged, this, &Transfer::pump);
        connect(reply_, &QNetworkReply::readyRead, this, &Transfer::pump);
        connect(reply_, &QNetworkReply::finished, this, &Transfer::pump);
    }

private:
    void cancel() {
        timeout_.stop();
        if (reply_) {
            auto *reply = std::exchange(reply_, nullptr);
            reply->disconnect(this);
            if (!reply->isFinished())
                reply->abort();
            reply->deleteLater();
        }
        file_.close();
    }

    void fail() {
        cancel();
        if (sent_) {
            socket_->abort();
            return;
        }
        socket_->write("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        socket_->disconnectFromHost();
    }

    void beginFile(const QByteArray &range) {
        const auto length = file_.size();
        const auto size = QByteArray::number(length);
        qint64 start = 0;
        qint64 end = length - 1;
        auto response = headers(range.isEmpty() ? 200 : 206, mime_) + "Accept-Ranges: bytes\r\n";
        if (!range.isEmpty()) {
            const auto values = range.sliced(6).split('-');
            bool valid;
            if (values[0].isEmpty()) {
                const auto suffix = values[1].toLongLong(&valid);
                start = qMax<qint64>(0, length - suffix);
            } else {
                start = values[0].toLongLong(&valid);
                if (valid && !values[1].isEmpty())
                    end = qMin(end, values[1].toLongLong(&valid));
            }
            if (!valid || start > end || !file_.seek(start)) {
                socket_->write(headers(416, mime_) + "Content-Range: bytes */" + size +
                               "\r\nContent-Length: 0\r\n\r\n");
                cancel();
                socket_->disconnectFromHost();
                return;
            }
            response += "Content-Range: bytes " + QByteArray::number(start) + "-" + QByteArray::number(end) +
                        "/" + size + "\r\n";
        }
        remaining_ = end - start + 1;
        socket_->write(response + "Content-Length: " + QByteArray::number(remaining_) + "\r\n\r\n");
        sent_ = true;
        pump();
    }

    bool beginStream() {
        const auto status = reply_->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        if (!status && !reply_->isFinished())
            return false;
        if (mime_ == "text/vtt" && !head_) {
            if (reply_->bytesAvailable() > maximumCaptionBytes) {
                fail();
                return false;
            }
            if (!reply_->isFinished())
                return false;
            const auto header = reply_->peek(8);
            if (status != 200 || reply_->error() != QNetworkReply::NoError ||
                (!header.startsWith("WEBVTT\n") && !header.startsWith("WEBVTT\r\n"))) {
                fail();
                return false;
            }
        }
        const auto type = reply_->rawHeader("Content-Type").split(';').first().trimmed().toLower();
        if ((status != 200 && status != 206 && status != 416) ||
            (status != 416 && type != mime_ && type != "application/octet-stream" &&
             !(mime_ == "text/vtt" && type == "text/plain"))) {
            fail();
            return false;
        }
        auto response = headers(status, mime_);
        for (const auto *name : {"Content-Length", "Content-Range", "Accept-Ranges"}) {
            const auto value = reply_->rawHeader(name);
            if (!value.isEmpty() && !value.contains('\r') && !value.contains('\n'))
                response += QByteArray(name) + ": " + value + "\r\n";
        }
        socket_->write(response + "\r\n");
        sent_ = true;
        if (status == 416)
            head_ = true;
        return true;
    }

    void pump() {
        if (!reply_ && !file_.isOpen())
            return;
        if (!sent_ && !beginStream())
            return;
        timeout_.start(idleTimeout);
        while (!head_ && socket_->bytesToWrite() < windowBytes) {
            const auto available = reply_ ? reply_->bytesAvailable() : remaining_;
            if (!available)
                break;
            const auto length = qMin(available, windowBytes - socket_->bytesToWrite());
            const auto bytes = reply_ ? reply_->read(length) : file_.read(length);
            if (bytes.isEmpty() || socket_->write(bytes) != bytes.size())
                return fail();
            if (mime_ != "text/vtt")
                served_ = true;
            if (!reply_)
                remaining_ -= bytes.size();
        }
        const bool complete = reply_ ? reply_->isFinished() && !reply_->bytesAvailable() : remaining_ == 0;
        if (head_ || complete) {
            if (!head_ && reply_ && reply_->error() != QNetworkReply::NoError)
                return fail();
            cancel();
            socket_->disconnectFromHost();
        }
    }

    QTcpSocket *socket_;
    bool &served_;
    bool head_;
    QByteArray mime_;
    QTimer timeout_;
    QFile file_;
    QNetworkReply *reply_ = nullptr;
    qint64 remaining_ = 0;
    bool sent_ = false;
};

}

QString Media::mime() const {
    return manifest.isEmpty() ? tracks.first().mime : QStringLiteral("application/dash+xml");
}

bool leasedTrack(const Stream &track, const Source &source) {
    const auto &url = track.url;
    static const QRegularExpression path(R"(\A/[a-zA-Z0-9_-]+(?:\.vtt)?\z)");
    return source.lease && source.url.scheme() == "http" && source.url.host() == "127.0.0.1" &&
           url.isValid() && url.scheme() == "http" && url.host() == "127.0.0.1" && url.port() > 0 &&
           url.port() == source.url.port() && url.userInfo().isEmpty() && !url.hasQuery() &&
           !url.hasFragment() && path.match(url.path(QUrl::FullyEncoded)).hasMatch() &&
           track.headers.isEmpty() && source.headers.isEmpty();
}

std::optional<Media> progressiveMedia(const Source &source) {
    if (source.item.live || !source.error.isEmpty() ||
        (source.item.kind != Kind::Video && source.item.kind != Kind::LocalVideo))
        return std::nullopt;
    if (source.url.isLocalFile() && source.url == source.item.url) {
        const QFileInfo info(source.url.toLocalFile());
        if (info.isFile() && info.isReadable() && info.size() > 0 &&
            info.canonicalFilePath() == info.absoluteFilePath() &&
            info.suffix().compare("mp4", Qt::CaseInsensitive) == 0) {
            Stream track;
            track.url = source.url;
            track.mime = "video/mp4";
            track.size = info.size();
            return Media{{{"source.mp4", track}}, {}, source};
        }
    }
    const auto metadata = source.extra.value("castTracks").toArray();
    for (qsizetype index = 0; index < source.formats.size(); ++index) {
        const auto &track = source.formats.at(index);
        if (track.videoOnly || track.audioOnly || track.mime != "video/mp4" || !leasedTrack(track, source))
            continue;
        if (index < metadata.size()) {
            const auto type = metadata.at(index).toObject().value("type").toString();
            if (type.contains("codecs=") && (!type.contains("avc1.") || !type.contains("mp4a.")))
                continue;
        }
        return Media{{{"source.mp4", track}}, {}, source};
    }
    return std::nullopt;
}

Relay::Relay(QObject *parent) : LocalServer(parent) {
    client_.setProxy(QNetworkProxy::NoProxy);
}

Relay::~Relay() {
    stop();
}

QUrl Relay::open(const QHostAddress &local, const QHostAddress &peer, Media media) {
    if (isListening() || media.tracks.isEmpty() || !localAddress(local) || !localAddress(peer) ||
        local.protocol() != peer.protocol() || local.isLoopback() != peer.isLoopback() || !listen(local))
        return {};
    served_ = false;
    media_ = std::move(media);
    peer_ = peer;
    prefix_ = "/" + sessionId() + "/";
    auto url = Endpoint{local, serverPort()}.url();
    url.setPath(QString::fromLatin1(prefix_ + (media_.manifest.isEmpty() ? "source.mp4" : "manifest.mpd")));
    return url;
}

void Relay::stop() {
    stopListening();
    media_ = {};
    prefix_.clear();
    client_.clearConnectionCache();
}

bool Relay::accepts(const QHostAddress &peer) const {
    return isListening() && peer == peer_;
}

void Relay::received(QTcpSocket *socket, const LocalRequest &request) {
    if (!request.path.startsWith(prefix_) || !request.body.isEmpty())
        return respond(socket, 404);
    const auto name = request.path.sliced(prefix_.size());
    const auto found = media_.tracks.constFind(name);
    const bool manifest = name == "manifest.mpd" && !media_.manifest.isEmpty();
    if (found == media_.tracks.cend() && !manifest)
        return respond(socket, 404);
    if (request.method == "OPTIONS") {
        socket->write(
            "HTTP/1.1 204 No Content\r\nConnection: close\r\n"
            "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: GET, HEAD\r\n"
            "Access-Control-Allow-Headers: Range\r\nAccess-Control-Allow-Private-Network: true\r\n\r\n");
        socket->disconnectFromHost();
    } else if (request.method != "GET" && request.method != "HEAD") {
        respond(socket, 405);
    } else if (manifest) {
        socket->write(headers(200, "application/dash+xml") +
                      "Content-Length: " + QByteArray::number(media_.manifest.size()) + "\r\n\r\n");
        if (request.method == "GET")
            socket->write(media_.manifest);
        socket->disconnectFromHost();
    } else {
        new Transfer(socket, request, found.value(), client_, served_);
    }
}

}
