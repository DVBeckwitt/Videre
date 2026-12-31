#include "download_transfer.h"
#include "download_storage.h"

#include <QFileInfo>
#include <QRegularExpression>

namespace videre {
namespace {

constexpr qint64 bufferBytes = 512 * 1024;
constexpr qint64 progressUpdatesPerSecond = 4;
constexpr qint64 maxEpisodeBytes = 1024LL * 1024 * 1024;

bool transientFailure(const QNetworkReply &reply) {
    if (reply.hasRawHeader("Retry-After") || reply.hasRawHeader("WWW-Authenticate") ||
        reply.hasRawHeader("Proxy-Authenticate"))
        return false;
    const int status = reply.attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    if (status != 0 && status != 200 && status != 206)
        return status == 502 || status == 503 || status == 504;
    return reply.error() == QNetworkReply::RemoteHostClosedError ||
           reply.error() == QNetworkReply::TimeoutError ||
           reply.error() == QNetworkReply::TemporaryNetworkFailureError;
}

bool strongTag(const QByteArray &tag) {
    if (tag.size() < 2 || tag.front() != '"' || tag.back() != '"')
        return false;
    for (qsizetype i = 1; i < tag.size() - 1; ++i) {
        auto ch = static_cast<unsigned char>(tag[i]);
        if (ch < 0x21 || ch == '"' || ch == 0x7f)
            return false;
    }
    return true;
}

}

bool DownloadProgress::canAppend(qint64 count) const {
    return !episode() || count <= maxEpisodeBytes - bytes;
}

QString mediaExtension(const QByteArray &type) {
    static const QHash<QByteArray, QString> extensions{
        {"video/mp4", "mp4"},       {"video/webm", "webm"}, {"video/x-matroska", "mkv"},
        {"video/3gpp", "3gp"},      {"video/3gpp2", "3g2"}, {"video/ogg", "ogv"},
        {"video/quicktime", "mov"}, {"video/mpeg", "mpeg"}, {"audio/mp4", "m4a"},
        {"audio/x-m4a", "m4a"},     {"audio/webm", "webm"}, {"audio/mpeg", "mp3"},
        {"audio/mp3", "mp3"},       {"audio/aac", "aac"},   {"audio/flac", "flac"},
        {"audio/x-flac", "flac"},   {"audio/ogg", "ogg"},   {"application/ogg", "ogg"},
        {"audio/opus", "opus"},     {"audio/wav", "wav"},   {"audio/x-wav", "wav"},
        {"audio/aacp", "aac"},      {"audio/x-aac", "aac"}, {"audio/m4a", "m4a"},
        {"audio/m4b", "m4b"},       {"audio/wave", "wav"},  {"audio/3gpp", "3gp"},
        {"audio/3gpp2", "3g2"},     {"video/x-m4v", "m4v"}, {"application/mp4", "mp4"}};
    const auto mime = type.split(';').first().trimmed().toLower();
    return extensions.value(mime);
}

DownloadTransfer::DownloadTransfer(const QString &partialPath, DownloadProgress previous, QObject *parent)
    : QObject(parent), file_(partialPath), progress_(std::move(previous)) {
    const QFileInfo file(partialPath);
    progress_.bytes = file.isFile() ? file.size() : 0;
    progress_.bytesPerSecond = 0;
    if (strongTag(progress_.etag) && progress_.bytes < progress_.total)
        offset_ = progress_.bytes;
}

DownloadTransfer::~DownloadTransfer() {
    cancel();
}

void DownloadTransfer::configureRequest(QNetworkRequest &request) const {
    request.setRawHeader("Accept-Encoding", "identity");
    if (offset_ > 0) {
        request.setRawHeader("Range", "bytes=" + QByteArray::number(offset_) + "-");
        request.setRawHeader("If-Range", progress_.etag);
    }
}

void DownloadTransfer::start(QNetworkReply *reply) {
    reply_ = reply;
    reply->setReadBufferSize(bufferBytes);
    connect(reply, &QNetworkReply::readyRead, this, &DownloadTransfer::drain);
    connect(reply, &QNetworkReply::finished, this, &DownloadTransfer::drain);
    drain();
}

void DownloadTransfer::cancel() {
    if (reply_) {
        reply_->disconnect(this);
        if (!reply_->isFinished())
            reply_->abort();
        reply_->deleteLater();
        reply_.clear();
    }
    file_.close();
    progress_.bytesPerSecond = 0;
}

QString DownloadTransfer::openResponse() {
    const int status = reply_->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    if (status != 200 && status != 206) {
        interrupted_ = transientFailure(*reply_);
        if (status == 416)
            progress_.etag.clear();
        return status ? tr("Download failed (HTTP %1).").arg(status)
                      : tr("The media server did not respond.");
    }
    const auto encoding = reply_->rawHeader("Content-Encoding").trimmed().toLower();
    if (!encoding.isEmpty() && encoding != "identity")
        return tr("The server returned compressed data.");
    auto mime = reply_->rawHeader("Content-Type").split(';').first().trimmed().toLower();
    const bool generic = mime == "application/octet-stream" || mime == "binary/octet-stream";
    using Content = DownloadProgress::Content;
    auto extension = generic ? progress_.extension : mediaExtension(mime);
    if (mime == "application/mp4") {
        const auto &hint = progress_.extension;
        if (hint != "mp4" && hint != "m4a" && hint != "m4b" && hint != "m4v")
            return tr("The server returned an unexpected MP4 file.");
        extension = hint;
        mime = hint == "m4a" || hint == "m4b" ? "audio/mp4" : "video/mp4";
    }
    if ((progress_.content == Content::AudioEpisode && mime.startsWith("video/")) ||
        (progress_.content == Content::VideoEpisode && mime.startsWith("audio/")))
        return tr("The media type does not match the podcast episode.");
    if (progress_.content == Content::AudioTrack && !generic && !mime.startsWith("audio/") &&
        mime != "application/ogg")
        return tr("The server did not return an audio-only track.");
    if (progress_.content == Content::VideoTrack && !generic && !mime.startsWith("video/"))
        return tr("The server did not return a video track.");
    if (extension.isEmpty())
        return tr("The server did not return a downloadable media file.");

    const auto length = reply_->rawHeader("Content-Length");
    bool valid = false;
    qint64 total = length.toLongLong(&valid);
    if (length.isEmpty())
        total = -1;
    else if (!valid || total <= 0)
        return tr("Invalid media length.");

    const auto etag = reply_->rawHeader("ETag").trimmed();
    if (status == 206) {
        static const QRegularExpression range(R"(^bytes ([0-9]+)-([0-9]+)/([0-9]+)$)");
        const auto match = range.match(QString::fromLatin1(reply_->rawHeader("Content-Range")));
        if (!offset_ || !match.hasMatch() || match.captured(1).toLongLong() != offset_ ||
            match.captured(2).toLongLong() != progress_.total - 1 ||
            match.captured(3).toLongLong() != progress_.total ||
            (total != -1 && total != progress_.total - offset_) ||
            (!etag.isEmpty() && etag != progress_.etag) || extension != progress_.extension) {
            progress_.etag.clear();
            return tr("The media changed. Retry to restart the download.");
        }
        total = progress_.total;
    } else {
        offset_ = 0;
    }
    if (progress_.episode() && total > maxEpisodeBytes)
        return tr("Podcast episodes cannot exceed 1 GiB.");
    if (total > progress_.maximumBytes)
        return tr(
            "This download exceeds the profile storage limit. Free space or raise the limit and retry.");
    const QFileInfo file(file_);
    if (file.isSymLink() || (file.exists() && !file.isFile()))
        return tr("The partial file is unavailable.");
    if (total > 0 && !downloadSpaceAvailable(file.absolutePath(), total - file.size()))
        return tr("Not enough space for this download.");
    const auto mode = offset_ ? QIODevice::Append | QIODevice::ExistingOnly : QIODevice::Truncate;
    if (!file_.open(QIODevice::WriteOnly | mode, QFile::ReadOwner | QFile::WriteOwner))
        return file_.errorString();
    if (!offset_)
        progress_.etag = strongTag(etag) ? etag : QByteArray{};
    if (file_.size() != offset_)
        return tr("The partial file changed. Retry the download.");
    progress_.extension = extension;
    progress_.total = total;
    progress_.bytes = sampledBytes_ = offset_;
    speedTimer_.start();
    return {};
}

void DownloadTransfer::drain() {
    if (!reply_)
        return;
    const QUrl redirect = reply_->attribute(QNetworkRequest::RedirectionTargetAttribute).toUrl();
    if (!redirect.isEmpty()) {
        const auto target = reply_->url().resolved(redirect);
        cancel();
        emit redirected(target);
        return;
    }
    if (!file_.isOpen() && reply_->bytesAvailable()) {
        const auto error = openResponse();
        if (!error.isEmpty())
            return complete(error);
        const QPointer<DownloadTransfer> self(this);
        emit opened();
        if (!self)
            return;
    }
    while (reply_ && reply_->bytesAvailable() > 0) {
        const auto chunk = reply_->read(bufferBytes);
        if (chunk.isEmpty())
            return complete(tr("Could not read the media stream."));
        if (progress_.total >= 0 && chunk.size() > progress_.total - progress_.bytes)
            return complete(tr("The response exceeded the declared media size."));
        if (!progress_.canAppend(chunk.size()))
            return complete(tr("Podcast episodes cannot exceed 1 GiB."));
        if (chunk.size() > progress_.maximumBytes - progress_.bytes)
            return complete(tr(
                "This download exceeds the profile storage limit. Free space or raise the limit and retry."));
        if (file_.write(chunk) != chunk.size())
            return complete(file_.errorString());
        progress_.bytes += chunk.size();
    }
    if (!reply_)
        return;
    if (reply_->isFinished()) {
        if (reply_->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt() == 416)
            progress_.etag.clear();
        if (reply_->error() != QNetworkReply::NoError) {
            interrupted_ = transientFailure(*reply_);
            return complete(tr("Network error (%1).").arg(int(reply_->error())));
        }
        if (!file_.isOpen() || progress_.bytes == 0 ||
            (progress_.total >= 0 && progress_.bytes != progress_.total))
            return complete(tr("The download ended before the file was complete."));
        if (!file_.flush())
            return complete(file_.errorString());
        progress_.total = progress_.bytes;
        return complete();
    }
    if (file_.isOpen() && speedTimer_.elapsed() >= 1000 / progressUpdatesPerSecond) {
        progress_.bytesPerSecond = (progress_.bytes - sampledBytes_) * 1000 / speedTimer_.restart();
        sampledBytes_ = progress_.bytes;
        emit advanced();
    }
}

void DownloadTransfer::complete(QString error) {
    cancel();
    emit finished(error);
}

}
