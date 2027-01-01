#pragma once

#include <QDeadlineTimer>
#include <QFile>
#include <QImage>
#include <QList>
#include <QPromise>
#include <QUrl>

#include <algorithm>
#include <array>
#include <cerrno>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/pixdesc.h>
}

namespace videre {

struct SeekFrame {
    qint64 positionMs;
    QImage image;
};

using SeekFrames = QList<SeekFrame>;

namespace seek_detail {

struct Color {
    bool rgb;
    bool fullRange;
    double scale;
    double red;
    double blue;

    QRgb pixel(int a, int b, int c) const
    {
        const auto channel = [](double value) { return std::clamp(qRound(value), 0, 255); };
        if (rgb) return qRgb(channel(a * scale), channel(b * scale), channel(c * scale));
        const double y = fullRange ? a * scale : (a * scale - 16) * 255 / 219;
        const double chroma = fullRange ? 1 : 255.0 / 224;
        const double dr = (c * scale - 128) * chroma * 2 * (1 - red);
        const double db = (b * scale - 128) * chroma * 2 * (1 - blue);
        const double dg = -(red * dr + blue * db) / (1 - red - blue);
        return qRgb(channel(y + dr), channel(y + dg), channel(y + db));
    }
};

inline Color colorFor(const AVFrame &frame, const AVPixFmtDescriptor &format)
{
    const bool rgb = format.flags & AV_PIX_FMT_FLAG_RGB;
    const bool full = rgb || frame.color_range == AVCOL_RANGE_JPEG;
    const int depth = format.comp[0].depth;
    const double scale = full ? 255.0 / ((1 << depth) - 1) : 1.0 / (1 << (depth - 8));
    if (frame.colorspace == AVCOL_SPC_BT2020_NCL) return {rgb, full, scale, 0.2627, 0.0593};
    if (frame.colorspace == AVCOL_SPC_BT709 ||
        (frame.colorspace == AVCOL_SPC_UNSPECIFIED && frame.height > 576))
        return {rgb, full, scale, 0.2126, 0.0722};
    return {rgb, full, scale, 0.299, 0.114};
}

inline QSize thumbnailSize(const AVFrame &frame)
{
    const auto aspect = frame.sample_aspect_ratio;
    const double ratio = aspect.num > 0 && aspect.den > 0 ? av_q2d(aspect) : 1;
    const double displayWidth = frame.width * ratio;
    const double scale = std::min({1.0, 1 / ratio, 192 / displayWidth, 108.0 / frame.height});
    return {qRound(displayWidth * scale), qRound(frame.height * scale)};
}

class PreviewDecoder {
public:
    explicit PreviewDecoder(QPromise<SeekFrames> &work) : work(work) {}
    PreviewDecoder(const PreviewDecoder &) = delete;
    PreviewDecoder &operator=(const PreviewDecoder &) = delete;

    ~PreviewDecoder()
    {
        av_frame_free(&previous);
        av_frame_free(&frame);
        av_packet_free(&packet);
        avcodec_free_context(&codec);
        avformat_close_input(&input);
        if (io) av_freep(&io->buffer);
        avio_context_free(&io);
        if (fd >= 0) ::close(fd);
    }

    SeekFrames load(const QByteArray &path, qint64 positionMs, qint64 durationMs)
    {
        if (stopped()) return {};
        fd = ::open(path.constData(), O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
        struct stat file{};
        if (fd < 0 || ::fstat(fd, &file) || !S_ISREG(file.st_mode) || file.st_size <= 0) return {};
        fileBytes = file.st_size;
        const auto interval = std::min<qint64>(2000, durationMs / 4);
        if (interval && positionMs >= interval) targets.append(positionMs - interval);
        targets.append(positionMs);
        if (interval && durationMs - positionMs >= interval) targets.append(positionMs + interval);
        if (!openInput() || !openVideo() || !decode() || stopped()) return {};
        struct stat current{};
        if (::lstat(path.constData(), &current) || current.st_dev != file.st_dev ||
            current.st_ino != file.st_ino || current.st_size != file.st_size ||
            current.st_mtim.tv_sec != file.st_mtim.tv_sec || current.st_mtim.tv_nsec != file.st_mtim.tv_nsec ||
            current.st_ctim.tv_sec != file.st_ctim.tv_sec || current.st_ctim.tv_nsec != file.st_ctim.tv_nsec)
            return {};
        return images;
    }

private:
    static constexpr int maxDimension = 8192;
    static constexpr int maxPixels = 4096 * 2160;
    static constexpr int maxFrames = 600;
    static constexpr int maxPackets = 8192;
    static constexpr AVRational milliseconds{1, 1000};

    QPromise<SeekFrames> &work;
    QDeadlineTimer deadline{2000};
    int bytesLeft = 64 * 1024 * 1024;
    int framesLeft = maxFrames;
    int fd = -1;
    qint64 fileBytes = 0;
    AVIOContext *io = nullptr;
    AVFormatContext *input = nullptr;
    AVCodecContext *codec = nullptr;
    AVStream *video = nullptr;
    AVPacket *packet = nullptr;
    AVFrame *frame = nullptr;
    AVFrame *previous = nullptr;
    int64_t origin = 0;
    QList<qint64> targets;
    SeekFrames images;

    bool stopped() const { return work.isCanceled() || deadline.hasExpired(); }

    static int readFile(void *opaque, uint8_t *data, int count)
    {
        auto &self = *static_cast<PreviewDecoder *>(opaque);
        if (self.stopped() || !self.bytesLeft) return AVERROR_EXIT;
        const auto n = ::read(self.fd, data, std::min(count, self.bytesLeft));
        if (n < 0) return AVERROR(errno);
        self.bytesLeft -= int(n);
        return n ? int(n) : AVERROR_EOF;
    }

    static int64_t seekFile(void *opaque, int64_t offset, int whence)
    {
        auto &self = *static_cast<PreviewDecoder *>(opaque);
        if (self.stopped()) return AVERROR_EXIT;
        whence &= ~AVSEEK_FORCE;
        if (whence == AVSEEK_SIZE) return self.fileBytes;
        if (whence != SEEK_SET && whence != SEEK_CUR && whence != SEEK_END) return AVERROR(EINVAL);
        const auto pos = ::lseek(self.fd, offset, whence);
        return pos < 0 ? AVERROR(errno) : pos;
    }

    bool openInput()
    {
        constexpr int bufferSize = 32 * 1024;
        auto *buffer = static_cast<uint8_t *>(av_malloc(bufferSize));
        if (!buffer) return false;
        io = avio_alloc_context(buffer, bufferSize, 0, this, readFile, nullptr, seekFile);
        if (!io) {
            av_free(buffer);
            return false;
        }
        input = avformat_alloc_context();
        if (!input) return false;
        input->pb = io;
        input->flags |= AVFMT_FLAG_CUSTOM_IO;
        input->max_streams = 32;
        input->format_whitelist = av_strdup("asf,avi,flv,matroska,webm,mov,mp4,m4a,3gp,3g2,mj2,ogg,yuv4mpegpipe");
        input->io_open = [](AVFormatContext *, AVIOContext **, const char *, int, AVDictionary **) {
            return AVERROR(EACCES);
        };
        input->interrupt_callback = {[](void *self) -> int {
            return static_cast<PreviewDecoder *>(self)->stopped();
        }, this};
        return input->format_whitelist && avformat_open_input(&input, nullptr, nullptr, nullptr) >= 0;
    }

    static bool allowedSize(int width, int height)
    {
        return width > 0 && height > 0 && width <= maxDimension && height <= maxDimension &&
               width * height <= maxPixels;
    }

    bool openVideo()
    {
        const int index = av_find_best_stream(input, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
        if (index < 0) return false;
        video = input->streams[index];
        const auto *parameters = video->codecpar;
        constexpr int pictures = AV_DISPOSITION_ATTACHED_PIC | AV_DISPOSITION_TIMED_THUMBNAILS |
                                 AV_DISPOSITION_STILL_IMAGE;
        if (video->disposition & pictures || !allowedSize(parameters->width, parameters->height) ||
            video->time_base.num <= 0 || video->time_base.den <= 0) return false;
        const auto *decoder = avcodec_find_decoder(parameters->codec_id);
        if (!decoder) return false;
        codec = avcodec_alloc_context3(decoder);
        if (!codec || avcodec_parameters_to_context(codec, parameters) < 0) return false;
        codec->thread_count = 1;
        codec->max_pixels = maxPixels;
        codec->pkt_timebase = video->time_base;
        if (avcodec_open2(codec, decoder, nullptr) < 0) return false;
        packet = av_packet_alloc();
        frame = av_frame_alloc();
        previous = av_frame_alloc();
        return packet && frame && previous;
    }

    QImage thumbnail(const AVFrame &source) const
    {
        const auto *format = av_pix_fmt_desc_get(static_cast<AVPixelFormat>(source.format));
        constexpr auto unsupported = AV_PIX_FMT_FLAG_HWACCEL | AV_PIX_FMT_FLAG_FLOAT |
                                     AV_PIX_FMT_FLAG_PAL | AV_PIX_FMT_FLAG_BITSTREAM | AV_PIX_FMT_FLAG_BAYER;
        if (!format || format->nb_components < 3 || (format->flags & unsupported)) return {};
        const int depth = format->comp[0].depth;
        if (depth < 8 || depth > 16) return {};
        for (int c = 0; c < 3; ++c) {
            if (format->comp[c].depth != depth || !source.data[format->comp[c].plane]) return {};
        }

        const auto size = thumbnailSize(source);
        if (size.isEmpty()) return {};
        const int width = std::min(source.width, size.width() * 2);
        const int height = std::min(source.height, size.height() * 2);
        QImage sample(width, height, QImage::Format_RGB32);
        if (sample.isNull()) return {};
        const auto color = colorFor(source, *format);
        const uint8_t *planes[] = {source.data[0], source.data[1], source.data[2], source.data[3]};
        std::array<std::array<uint16_t, maxDimension>, 3> rows;
        for (int y = 0; y < height; ++y) {
            if (stopped()) return {};
            const int sy = (2 * y + 1) * source.height / (2 * height);
            for (int c = 0; c < 3; ++c) {
                const int shift = c ? format->log2_chroma_w : 0;
                const int count = ((source.width - 1) >> shift) + 1;
                av_read_image_line(rows[c].data(), planes, source.linesize, format, 0,
                                   c ? sy >> format->log2_chroma_h : sy, c, count, 0);
            }
            auto *line = reinterpret_cast<QRgb *>(sample.scanLine(y));
            for (int x = 0; x < width; ++x) {
                const int sx = (2 * x + 1) * source.width / (2 * width);
                const int chroma = sx >> format->log2_chroma_w;
                line[x] = color.pixel(rows[0][sx], rows[1][chroma], rows[2][chroma]);
            }
        }
        return sample.scaled(size, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
    }

    bool complete() const { return images.size() == targets.size(); }
    qint64 target() const { return targets.at(images.size()); }

    bool capture(const AVFrame &source, qint64 throughMs)
    {
        if (complete() || target() > throughMs) return true;
        const auto image = thumbnail(source);
        if (image.isNull()) return false;
        while (!complete() && target() <= throughMs)
            images.append(SeekFrame{target(), image});
        return true;
    }

    qint64 relativeMs(int64_t timestamp) const
    {
        return av_rescale_q(av_sat_sub64(timestamp, origin), video->time_base, milliseconds);
    }

    bool collect()
    {
        if (--framesLeft < 0 || !allowedSize(frame->width, frame->height) ||
            (frame->flags & AV_FRAME_FLAG_CORRUPT) || frame->best_effort_timestamp == AV_NOPTS_VALUE)
            return false;
        const auto time = relativeMs(frame->best_effort_timestamp);
        if (previous->data[0] && time > target() && !capture(*previous, time - 1)) return false;
        if (!capture(*frame, time)) return false;
        av_frame_unref(previous);
        av_frame_move_ref(previous, frame);
        return true;
    }

    bool finish()
    {
        if (!previous->data[0]) return false;
#if LIBAVUTIL_VERSION_MAJOR >= 58
        const auto duration = previous->duration;
#else
        const auto duration = previous->pkt_duration;
#endif
        const auto end = av_sat_add64(previous->best_effort_timestamp, duration);
        return duration > 0 && capture(*previous, relativeMs(end)) && complete();
    }

    bool decode()
    {
        origin = video->start_time == AV_NOPTS_VALUE ? 0 : video->start_time;
        if (target() > 0) {
            const auto start = av_rescale_q_rnd(target(), milliseconds, video->time_base, AV_ROUND_DOWN);
            if (start < 0 || av_seek_frame(input, video->index, av_sat_add64(origin, start),
                                           AVSEEK_FLAG_BACKWARD) < 0) return false;
        }
        for (int i = 0; i < maxPackets && !stopped(); ++i) {
            const auto status = av_read_frame(input, packet);
            const bool eof = status == AVERROR_EOF;
            if (status < 0 && !eof) return false;
            if (eof || packet->stream_index == video->index) {
                if (stopped() || avcodec_send_packet(codec, eof ? nullptr : packet) < 0) return false;
                while (!stopped()) {
                    const int result = avcodec_receive_frame(codec, frame);
                    if (result == AVERROR(EAGAIN)) break;
                    if (result == AVERROR_EOF) return finish();
                    if (result < 0 || !collect()) return false;
                    if (complete()) return true;
                }
            }
            av_packet_unref(packet);
            if (eof) return finish();
        }
        return false;
    }
};

}

inline SeekFrames seekFrames(const QUrl &localFile, qint64 positionMs, qint64 durationMs,
                             QPromise<SeekFrames> &work)
{
    if (!localFile.isValid() || !localFile.isLocalFile() || !localFile.authority().isEmpty() ||
        localFile.hasQuery() || localFile.hasFragment() || durationMs <= 0 ||
        positionMs < 0 || positionMs > durationMs || work.isCanceled()) return {};
    const auto path = localFile.toLocalFile();
    if (!path.startsWith('/') || path.startsWith("//") || path.contains(QChar::Null)) return {};
    return seek_detail::PreviewDecoder(work).load(QFile::encodeName(path), positionMs, durationMs);
}

}
