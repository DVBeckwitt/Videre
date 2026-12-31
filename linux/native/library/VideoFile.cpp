#include "VideoFile.h"

#include "FileRevision.h"

#include <QObject>
#include <QScopeGuard>
#include <algorithm>
#include <cerrno>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
}

namespace videre::library {
namespace {

std::nullopt_t fail(QString *error, const QString &message) {
    if (error) *error = message;
    return std::nullopt;
}

class VideoHandle {
public:
    explicit VideoHandle(const QString &path)
        : fd(::open(QFile::encodeName(path).constData(), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)) {}
    VideoHandle(const VideoHandle &) = delete;
    VideoHandle &operator=(const VideoHandle &) = delete;
    ~VideoHandle() {
        if (fd >= 0) ::close(fd);
    }

    bool current(const QString &path, const FileRevision &expected) const {
        struct stat status{};
        return fd >= 0 && ::fstat(fd, &status) == 0 && S_ISREG(status.st_mode) && status.st_nlink == 1 &&
               status.st_dev == expected.device && status.st_ino == expected.inode &&
               status.st_size == expected.bytes && fileRevision(path) == expected;
    }

    const int fd;
};

int readVideo(void *opaque, uint8_t *data, int bytes) {
    const int fd = static_cast<VideoHandle *>(opaque)->fd;
    ssize_t count;
    do {
        count = ::read(fd, data, bytes);
    } while (count < 0 && errno == EINTR);
    return count < 0 ? AVERROR(errno) : count == 0 ? AVERROR_EOF : int(count);
}

int64_t seekVideo(void *opaque, int64_t offset, int whence) {
    const int fd = static_cast<VideoHandle *>(opaque)->fd;
    whence &= ~AVSEEK_FORCE;
    if (whence == AVSEEK_SIZE) {
        struct stat status{};
        return ::fstat(fd, &status) == 0 ? status.st_size : AVERROR(errno);
    }
    if (whence != SEEK_SET && whence != SEEK_CUR && whence != SEEK_END) return AVERROR(EINVAL);
    const auto position = ::lseek(fd, offset, whence);
    return position < 0 ? AVERROR(errno) : position;
}

bool videoStream(const AVStream &stream) {
    const auto *codec = stream.codecpar;
    constexpr int pictures =
        AV_DISPOSITION_ATTACHED_PIC | AV_DISPOSITION_TIMED_THUMBNAILS | AV_DISPOSITION_STILL_IMAGE;
    return codec->codec_type == AVMEDIA_TYPE_VIDEO && !(stream.disposition & pictures) && codec->width > 0 &&
           codec->height > 0 && avcodec_find_decoder(codec->codec_id);
}

qint64 videoDuration(const AVFormatContext &format, const AVStream &stream) {
    if (stream.duration > 0 && stream.time_base.num > 0 && stream.time_base.den > 0) {
        const auto ms = av_rescale_q(stream.duration, stream.time_base, {1, 1000});
        if (ms > 0) return ms;
    }
    return format.duration > 0 ? av_rescale(format.duration, 1000, AV_TIME_BASE) : 0;
}

bool containsVideo(VideoHandle &file, qint64 &durationMs) {
    constexpr int bufferBytes = 32 * 1024;
    auto *buffer = static_cast<unsigned char *>(av_malloc(bufferBytes));
    if (!buffer) return false;
    auto *io = avio_alloc_context(buffer, bufferBytes, 0, &file, readVideo, nullptr, seekVideo);
    if (!io) {
        av_free(buffer);
        return false;
    }
    const auto releaseIo = qScopeGuard([&] {
        av_freep(&io->buffer);
        avio_context_free(&io);
    });
    auto *format = avformat_alloc_context();
    if (!format) return false;
    const auto closeInput = qScopeGuard([&] { avformat_close_input(&format); });
    format->pb = io;
    format->flags |= AVFMT_FLAG_CUSTOM_IO;
    format->io_open = [](AVFormatContext *, AVIOContext **, const char *, int, AVDictionary **) {
        return AVERROR(EACCES);
    };
    format->format_whitelist =
        av_strdup("asf,avi,flv,matroska,webm,mov,mp4,m4v,3gp,3g2,mj2,ogg,mpeg,mpegts,yuv4mpegpipe");
    if (!format->format_whitelist || avformat_open_input(&format, "", nullptr, nullptr) < 0 ||
        avformat_find_stream_info(format, nullptr) < 0)
        return false;
    if (!format->nb_streams || !std::any_of(format->streams, format->streams + format->nb_streams,
                                            [](const AVStream *stream) { return videoStream(*stream); }))
        return false;

    // A container header alone can advertise a video stream in a truncated file.
    auto *packet = av_packet_alloc();
    if (!packet) return false;
    const auto releasePacket = qScopeGuard([&] { av_packet_free(&packet); });
    auto remaining = format->probesize;
    while (remaining > 0 && av_read_frame(format, packet) == 0) {
        const auto index = unsigned(packet->stream_index);
        if (index < format->nb_streams && packet->size > 0 && !(packet->flags & AV_PKT_FLAG_CORRUPT) &&
            videoStream(*format->streams[index])) {
            durationMs = videoDuration(*format, *format->streams[index]);
            return true;
        }
        remaining -= std::max(1, packet->size);
        av_packet_unref(packet);
    }
    return false;
}

}

std::optional<FileRevision> inspectVideo(const QString &path, QString *error, qint64 *durationMs) {
    if (durationMs) *durationMs = 0;
    if (error) error->clear();
    const auto revision = fileRevision(path);
    if (!revision) return fail(error, QObject::tr("Choose a readable, nonempty local video file without links."));
    VideoHandle file(path);
    if (!file.current(path, *revision))
        return fail(error, QObject::tr("The video changed, is linked or could not be opened."));
    qint64 length = 0;
    if (!containsVideo(file, length))
        return fail(error, QObject::tr("No supported video stream was found in this file."));
    if (!file.current(path, *revision))
        return fail(error, QObject::tr("The video changed during inspection. Choose it again."));
    if (durationMs) *durationMs = length;
    return revision;
}

std::optional<Source> openVideo(const VideoPairing &pairing, QString *error) {
    if (error) error->clear();
    if (pairing.offsetMs < -maxVideoOffsetMs || pairing.offsetMs > maxVideoOffsetMs)
        return fail(error, QObject::tr("The video offset must be within one day."));
    if (pairing.durationMs < 0)
        return fail(error, QObject::tr("Invalid paired video duration. Choose the video again."));
    if (fileRevision(pairing.path) != pairing.revision)
        return fail(error, QObject::tr("The paired video changed or is unavailable. Choose it again."));
    auto file = std::make_shared<VideoHandle>(pairing.path);
    if (!file->current(pairing.path, pairing.revision))
        return fail(error, QObject::tr("Cannot open the paired video safely. Choose it again."));
    const auto path = QStringLiteral("/proc/self/fd/%1").arg(file->fd);
    struct stat status{};
    if (::stat(QFile::encodeName(path).constData(), &status) != 0 || status.st_dev != pairing.revision.device ||
        status.st_ino != pairing.revision.inode)
        return fail(error, QObject::tr("The video file handle is unavailable for playback."));
    Source source;
    source.item.durationMs = pairing.durationMs;
    source.url = QUrl::fromLocalFile(path);
    source.lease = std::move(file);
    source.extra.insert("offsetMs", pairing.offsetMs);
    return source;
}

}
