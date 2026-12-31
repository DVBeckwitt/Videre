#include "waveform_slider.h"

#include <QCache>
#include <QDataStream>
#include <QFile>
#include <QMouseEvent>
#include <QPainter>
#include <QPromise>
#include <QStyleOptionSlider>
#include <QThreadPool>

#include <algorithm>
#include <cmath>
#include <fcntl.h>
#include <memory>
#include <sys/stat.h>
#include <unistd.h>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
}

namespace videre {
namespace {

constexpr int binCount = 256;
constexpr int cachedRecordings = 24;
using Peaks = QVector<float>;

struct WaveformSource {
    QString profile;
    QByteArray path;
    qint64 startMs;
    qint64 endMs;
};

QByteArray cacheKey(const WaveformSource &source, const struct stat &info)
{
    QByteArray key;
    QDataStream stream(&key, QIODevice::WriteOnly);
    stream << source.profile << source.path << source.startMs << source.endMs
           << quint64(info.st_dev) << quint64(info.st_ino) << qint64(info.st_size)
           << qint64(info.st_mtim.tv_sec) << qint64(info.st_mtim.tv_nsec)
           << qint64(info.st_ctim.tv_sec) << qint64(info.st_ctim.tv_nsec);
    return key;
}

template<typename T>
float peak(const AVFrame &frame, int begin, int end, bool planar)
{
    const int channels = frame.ch_layout.nb_channels;
    const int stride = planar ? 1 : channels;
    double maximum = 0;
    for (int plane = 0; plane < (planar ? channels : 1); ++plane) {
        const auto *samples = reinterpret_cast<const T *>(frame.extended_data[plane]);
        for (int i = begin * stride; i < end * stride; ++i) {
            double value = samples[i];
            if constexpr (std::is_same_v<T, uint8_t>) value -= 128;
            if constexpr (std::is_floating_point_v<T>) {
                if (!std::isfinite(value)) continue;
            }
            maximum = std::max(maximum, std::abs(value));
        }
    }
    if constexpr (std::is_integral_v<T>) maximum = std::ldexp(maximum, 1 - int(sizeof(T) * 8));
    return float(std::min(1.0, maximum));
}

class Decoder {
public:
    explicit Decoder(QPromise<Peaks> &work) : work(work) {}
    Decoder(const Decoder &) = delete;
    Decoder &operator=(const Decoder &) = delete;

    ~Decoder()
    {
        av_frame_free(&frame);
        av_packet_free(&packet);
        avcodec_free_context(&codec);
        avformat_close_input(&input);
        if (io) av_freep(&io->buffer);
        avio_context_free(&io);
        if (fd >= 0) ::close(fd);
    }

    Peaks load(const WaveformSource &source, QCache<QByteArray, Peaks> &cache)
    {
        fd = ::open(source.path.constData(), O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
        struct stat info{};
        if (fd < 0 || fstat(fd, &info) || !S_ISREG(info.st_mode) || info.st_size <= 0) return {};
        const auto key = cacheKey(source, info);
        if (const auto *cached = cache.object(key)) return *cached;
        if (!openInput() || !decode(source) || !hasSamples || work.isCanceled()) return {};
        if (::stat(source.path.constData(), &info) || cacheKey(source, info) != key) return {};
        cache.insert(key, new Peaks(bins));
        return bins;
    }

private:
    QPromise<Peaks> &work;
    int fd = -1;
    AVIOContext *io = nullptr;
    AVFormatContext *input = nullptr;
    AVCodecContext *codec = nullptr;
    AVFrame *frame = nullptr;
    AVPacket *packet = nullptr;
    AVStream *audio = nullptr;
    Peaks bins = Peaks(binCount);
    qint64 start = 0;
    qint64 end = 0;
    qint64 cursor = 0;
    bool hasSamples = false;

    static int readFile(void *opaque, uint8_t *data, int count)
    {
        const auto n = ::read(static_cast<Decoder *>(opaque)->fd, data, count);
        return n < 0 ? AVERROR(errno) : n == 0 ? AVERROR_EOF : int(n);
    }

    static int64_t seekFile(void *opaque, int64_t offset, int whence)
    {
        const int file = static_cast<Decoder *>(opaque)->fd;
        whence &= ~AVSEEK_FORCE;
        if (whence == AVSEEK_SIZE) {
            struct stat info{};
            return fstat(file, &info) ? AVERROR(errno) : info.st_size;
        }
        const auto pos = lseek(file, offset, whence);
        return pos < 0 ? AVERROR(errno) : pos;
    }

    bool selectAudio()
    {
        audio = nullptr;
        for (unsigned i = 0; i < input->nb_streams; ++i) {
            auto *stream = input->streams[i];
            if (stream->codecpar->codec_type != AVMEDIA_TYPE_AUDIO) continue;
            if (audio) return false;
            audio = stream;
        }
        return true;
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
        input->format_whitelist = av_strdup("aac,ac3,aiff,ape,asf,caf,eac3,flac,matroska,webm,"
                                            "mov,mp4,m4a,3gp,3g2,mj2,mp3,ogg,opus,wav,wv");
        if (!input->format_whitelist) return false;
        // Only the admitted file descriptor can supply bytes, including for nested resources.
        input->io_open = [](AVFormatContext *, AVIOContext **, const char *, int, AVDictionary **) {
            return AVERROR(EACCES);
        };
        input->interrupt_callback = {[](void *p) -> int {
            return static_cast<Decoder *>(p)->work.isCanceled();
        }, this};
        if (avformat_open_input(&input, nullptr, nullptr, nullptr) < 0 || !selectAudio()) return false;
        if (!audio || audio->codecpar->sample_rate <= 0 || audio->codecpar->ch_layout.nb_channels <= 0 ||
            (audio->duration <= 0 && input->duration <= 0)) {
            if (avformat_find_stream_info(input, nullptr) < 0 || !selectAudio() || !audio) return false;
        }
        const auto *decoder = avcodec_find_decoder(audio->codecpar->codec_id);
        if (!decoder) return false;
        codec = avcodec_alloc_context3(decoder);
        if (!codec || avcodec_parameters_to_context(codec, audio->codecpar) < 0) return false;
        codec->thread_count = 1;
        codec->pkt_timebase = audio->time_base;
        return avcodec_open2(codec, decoder, nullptr) >= 0 && codec->sample_rate > 0;
    }

    bool decode(const WaveformSource &source)
    {
        const AVRational milliseconds{1, 1000};
        const AVRational sampleTime{1, codec->sample_rate};
        start = av_rescale_q(source.startMs, milliseconds, sampleTime);
        end = audio->duration > 0 ? av_rescale_q(audio->duration, audio->time_base, sampleTime)
                                  : av_rescale_q(input->duration, AV_TIME_BASE_Q, sampleTime);
        if (source.endMs > 0) {
            const auto clipEnd = av_rescale_q(source.endMs, milliseconds, sampleTime);
            if (end <= 0 || clipEnd < end) end = clipEnd;
        }
        if (start < 0 || end <= start) return false;
        const auto origin = audio->start_time == AV_NOPTS_VALUE ? 0 : audio->start_time;
        if (start > 0) {
            const auto timestamp = av_rescale_q(start, sampleTime, audio->time_base);
            if (av_seek_frame(input, audio->index, av_sat_add64(origin, timestamp),
                              AVSEEK_FLAG_BACKWARD) < 0) return false;
        }
        cursor = start;
        frame = av_frame_alloc();
        packet = av_packet_alloc();
        if (!frame || !packet) return false;
        while (!work.isCanceled()) {
            const int status = av_read_frame(input, packet);
            if (status < 0 && status != AVERROR_EOF) return false;
            const bool eof = status == AVERROR_EOF;
            if (eof || packet->stream_index == audio->index) {
                if (avcodec_send_packet(codec, eof ? nullptr : packet) < 0) return false;
                while (!work.isCanceled()) {
                    const int result = avcodec_receive_frame(codec, frame);
                    if (result == AVERROR(EAGAIN) || result == AVERROR_EOF) break;
                    if (result < 0 || frame->sample_rate != sampleTime.den) return false;
                    if (frame->best_effort_timestamp != AV_NOPTS_VALUE) {
                        const auto relative = av_sat_sub64(frame->best_effort_timestamp, origin);
                        cursor = av_rescale_q(relative, audio->time_base, sampleTime);
                    }
                    if (!collect()) return false;
                    cursor = av_sat_add64(cursor, frame->nb_samples);
                    if (cursor >= end) return true;
                }
            }
            av_packet_unref(packet);
            if (eof) return true;
        }
        return false;
    }

    bool collect()
    {
        const auto format = static_cast<AVSampleFormat>(frame->format);
        const bool planar = av_sample_fmt_is_planar(format);
        const auto channels = frame->ch_layout.nb_channels;
        if (channels <= 0 || channels > 32) return false;
        using Measure = float (*)(const AVFrame &, int, int, bool);
        Measure measure;
        switch (av_get_packed_sample_fmt(format)) {
        case AV_SAMPLE_FMT_U8: measure = peak<uint8_t>; break;
        case AV_SAMPLE_FMT_S16: measure = peak<int16_t>; break;
        case AV_SAMPLE_FMT_S32: measure = peak<int32_t>; break;
        case AV_SAMPLE_FMT_S64: measure = peak<int64_t>; break;
        case AV_SAMPLE_FMT_FLT: measure = peak<float>; break;
        case AV_SAMPLE_FMT_DBL: measure = peak<double>; break;
        default: return false;
        }
        qint64 left = std::max(cursor, start);
        const qint64 right = std::min<qint64>(av_sat_add64(cursor, frame->nb_samples), end);
        const qint64 length = end - start;
        while (left < right) {
            const int bin = int(av_rescale_rnd(left - start, binCount, length, AV_ROUND_DOWN));
            const auto boundary = start + av_rescale_rnd(bin + 1, length, binCount, AV_ROUND_UP);
            const auto stop = std::min(right, boundary);
            const auto amplitude = measure(*frame, int(left - cursor), int(stop - cursor), planar);
            bins[bin] = std::max(bins[bin], amplitude);
            hasSamples = true;
            left = stop;
        }
        return true;
    }
};

struct WaveformWorker {
    QCache<QByteArray, Peaks> cache{cachedRecordings};
    QThreadPool pool;
    WaveformWorker() { pool.setMaxThreadCount(1); }
};

}

WaveformSlider::WaveformSlider(QWidget *parent) : QSlider(Qt::Horizontal, parent)
{
    setMouseTracking(true);
    setAccessibleName(tr("Playback position"));
    connect(&decoder, &QFutureWatcher<Peaks>::finished, this, [this] {
        if (decoder.isCanceled()) return;
        samples = decoder.result();
        update();
        emit waveformReady(!samples.isEmpty());
    });
}

WaveformSlider::~WaveformSlider()
{
    decoder.cancel();
}

void WaveformSlider::setSource(const QUrl &localFile, qint64 startMs, qint64 endMs,
                               const QString &profileId)
{
    decoder.cancel();
    samples.clear();
    update();
    const QString path = localFile.toLocalFile();
    if (!localFile.isLocalFile() || !localFile.authority().isEmpty() ||
        localFile.hasQuery() || localFile.hasFragment() || !path.startsWith('/') ||
        path.contains(QChar::Null) || startMs < 0 || (endMs != -1 && endMs <= startMs)) {
        decoder.setFuture({});
        return;
    }
    static WaveformWorker worker;
    const WaveformSource source{profileId, QFile::encodeName(path), startMs, endMs};
    auto work = std::make_shared<QPromise<Peaks>>();
    work->start();
    decoder.setFuture(work->future());
    worker.pool.start([work, source] {
        if (!work->isCanceled()) work->addResult(Decoder(*work).load(source, worker.cache));
        work->finish();
    });
}

QSize WaveformSlider::sizeHint() const
{
    return QSlider::sizeHint().expandedTo({0, 36});
}

int WaveformSlider::positionAt(int x) const
{
    QStyleOptionSlider option;
    initStyleOption(&option);
    const auto handle = style()->subControlRect(QStyle::CC_Slider, &option,
                                                QStyle::SC_SliderHandle, this);
    return QStyle::sliderValueFromPosition(minimum(), maximum(), x - handle.width() / 2,
                                           width() - handle.width(), option.upsideDown);
}

void WaveformSlider::mousePressEvent(QMouseEvent *event)
{
    if (event->button() != Qt::LeftButton || minimum() == maximum()) {
        QSlider::mousePressEvent(event);
        return;
    }
    setSliderDown(true);
    setSliderPosition(positionAt(event->position().toPoint().x()));
    event->accept();
}

void WaveformSlider::mouseMoveEvent(QMouseEvent *event)
{
    hoverX = event->position().toPoint().x();
    if (isSliderDown()) setSliderPosition(positionAt(hoverX));
    update();
    event->accept();
}

void WaveformSlider::mouseReleaseEvent(QMouseEvent *event)
{
    if (event->button() == Qt::LeftButton && isSliderDown()) {
        setSliderPosition(positionAt(event->position().toPoint().x()));
        setSliderDown(false);
        event->accept();
        return;
    }
    QSlider::mouseReleaseEvent(event);
}

void WaveformSlider::leaveEvent(QEvent *event)
{
    hoverX = -1;
    update();
    QSlider::leaveEvent(event);
}

void WaveformSlider::paintEvent(QPaintEvent *event)
{
    if (samples.isEmpty()) QSlider::paintEvent(event);
    QStyleOptionSlider option;
    initStyleOption(&option);
    const auto handle = style()->subControlRect(QStyle::CC_Slider, &option,
                                                QStyle::SC_SliderHandle, this);
    QPainter painter(this);
    const auto highlight = palette().highlight().color();
    if (!samples.isEmpty()) {
        const int span = width() - handle.width();
        const int bars = std::min(binCount, span / 3);
        const int center = height() / 2;
        for (int i = 0; i < bars; ++i) {
            const auto from = samples.cbegin() + i * binCount / bars;
            const auto to = samples.cbegin() + (i + 1) * binCount / bars;
            const float amplitude = *std::max_element(from, to);
            const int half = qMax(1, qRound(std::sqrt(amplitude) * (center - 2)));
            const int left = i * span / bars;
            const int right = (i + 1) * span / bars;
            const int x = handle.width() / 2 + (option.upsideDown ? span - right : left);
            const bool played = option.upsideDown ? x >= handle.center().x() : x < handle.center().x();
            painter.fillRect(x, center - half, right - left - 1, 2 * half,
                             played ? highlight : palette().mid().color());
        }
        option.subControls = QStyle::SC_SliderHandle;
        style()->drawComplexControl(QStyle::CC_Slider, &option, &painter, this);
    }
    if (isEnabled() && hoverX >= 0)
        painter.fillRect(hoverX, 2, 1, height() - 4, palette().text());
}

}
