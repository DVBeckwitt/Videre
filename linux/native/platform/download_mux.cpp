#include "download_mux.h"

#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QMap>
#include <QObject>
#include <QProcess>
#include <QScopeGuard>
#include <QStandardPaths>
#include <cerrno>
#include <fcntl.h>
#include <limits>
#include <sys/stat.h>
#include <unistd.h>

extern "C" {
#include <libavformat/avformat.h>
#include <libavutil/mathematics.h>
#include <libavutil/mem.h>
}

namespace videre {

DownloadFormat downloadFormat(const QString &extension) {
    if (extension == "mkv")
        return DownloadFormat::Matroska;
    if (extension == "mp4")
        return DownloadFormat::Mp4;
    if (extension == "webm")
        return DownloadFormat::WebM;
    if (extension == "m4a")
        return DownloadFormat::M4a;
    if (extension == "opus" || extension == "ogg")
        return DownloadFormat::Opus;
    if (extension == "mp3")
        return DownloadFormat::Mp3;
    return DownloadFormat::Original;
}

QString downloadExtension(DownloadFormat format) {
    switch (format) {
    case DownloadFormat::Matroska:
        return "mkv";
    case DownloadFormat::Mp4:
        return "mp4";
    case DownloadFormat::WebM:
        return "webm";
    case DownloadFormat::M4a:
        return "m4a";
    case DownloadFormat::Opus:
        return "ogg";
    case DownloadFormat::Mp3:
        return "mp3";
    case DownloadFormat::Original:
        return "original";
    }
    return {};
}

bool matchesDownloadFormat(DownloadFormat format, const QString &mime) {
    const auto type = mime.section(';', 0, 0).trimmed().toLower();
    switch (format) {
    case DownloadFormat::Mp4:
        if (type == "video/mp4" || type == "video/x-m4v")
            return true;
        [[fallthrough]];
    case DownloadFormat::M4a:
        return type == "audio/mp4" || type == "audio/m4a" || type == "audio/x-m4a" || type == "audio/aac";
    case DownloadFormat::WebM:
        return type == "audio/webm" || type == "video/webm";
    case DownloadFormat::Opus:
        return type == "audio/opus" || type == "audio/webm" || type == "audio/ogg";
    case DownloadFormat::Mp3:
        return type == "audio/mp3" || type == "audio/mpeg";
    case DownloadFormat::Original:
    case DownloadFormat::Matroska:
        return type.startsWith("audio/") || type.startsWith("video/");
    }
    return false;
}

namespace {

struct Container {
    const char *name = nullptr;
    AVCodecID audioCodec = AV_CODEC_ID_NONE;
};

Container containerFor(DownloadFormat format) {
    switch (format) {
    case DownloadFormat::Matroska:
        return {"matroska"};
    case DownloadFormat::Mp4:
        return {"mp4"};
    case DownloadFormat::WebM:
        return {"webm"};
    case DownloadFormat::M4a:
        return {"ipod", AV_CODEC_ID_AAC};
    case DownloadFormat::Opus:
        return {"opus", AV_CODEC_ID_OPUS};
    case DownloadFormat::Mp3:
        return {"mp3", AV_CODEC_ID_MP3};
    case DownloadFormat::Original:
        return {};
    }
    return {};
}

constexpr auto allowedFormats = "mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,aac,mp3,ogg,flac";

class LocalFile {
public:
    explicit LocalFile(const std::atomic_bool &cancelled) : cancelled_(cancelled) {}
    ~LocalFile() {
        if (io) {
            av_freep(&io->buffer);
            avio_context_free(&io);
        }
    }

    bool open(const QString &path, bool writing) {
        const int mode = writing ? O_WRONLY | O_CREAT | O_EXCL : O_RDONLY;
        const int fd = ::open(QFile::encodeName(path).constData(), mode | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK,
                              S_IRUSR | S_IWUSR);
        if (fd < 0)
            return false;
        struct stat info{};
        const auto access = writing ? QFile::WriteOnly : QFile::ReadOnly;
        if (::fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) ||
            !file.open(fd, access | QFile::Unbuffered, QFileDevice::AutoCloseHandle)) {
            ::close(fd);
            if (writing)
                QFile::remove(path);
            return false;
        }
        constexpr int bufferSize = 64 * 1024;
        auto *buffer = static_cast<unsigned char *>(av_malloc(bufferSize));
        if (!buffer)
            return false;
        io = avio_alloc_context(buffer, bufferSize, writing, this, read, write, seek);
        if (!io)
            av_free(buffer);
        return io;
    }

    static int interrupted(void *self) {
        return static_cast<LocalFile *>(self)->cancelled_.load(std::memory_order_relaxed);
    }

    QFile file;
    AVIOContext *io = nullptr;

private:
    const std::atomic_bool &cancelled_;

    static int read(void *self, unsigned char *data, int size) {
        if (interrupted(self))
            return AVERROR_EXIT;
        auto &file = static_cast<LocalFile *>(self)->file;
        const auto bytes = file.read(reinterpret_cast<char *>(data), size);
        if (bytes < 0)
            return AVERROR(EIO);
        return bytes ? int(bytes) : AVERROR_EOF;
    }

    static int write(void *self, auto *data, int size) {
        if (interrupted(self))
            return AVERROR_EXIT;
        auto &file = static_cast<LocalFile *>(self)->file;
        return file.write(reinterpret_cast<const char *>(data), size) == size ? size : AVERROR(EIO);
    }

    static int64_t seek(void *self, int64_t offset, int whence) {
        if (interrupted(self))
            return AVERROR_EXIT;
        auto &file = static_cast<LocalFile *>(self)->file;
        whence &= ~AVSEEK_FORCE;
        if (whence == AVSEEK_SIZE)
            return file.size();
        if (whence != SEEK_SET && whence != SEEK_CUR && whence != SEEK_END)
            return AVERROR(EINVAL);
        const auto base = whence == SEEK_SET ? 0 : whence == SEEK_CUR ? file.pos() : file.size();
        int64_t target;
        if (__builtin_add_overflow(base, offset, &target) || target < 0 || !file.seek(target))
            return AVERROR(EIO);
        return target;
    }
};

struct Track {
    explicit Track(const std::atomic_bool &cancelled) : file(cancelled) {}
    ~Track() {
        av_packet_free(&packet);
        avformat_close_input(&input);
    }

    LocalFile file;
    AVFormatContext *input = nullptr;
    struct Mapping {
        AVStream *stream = nullptr;
        AVStream *output = nullptr;
        bool written = false;
    };

    Mapping primary;
    Mapping embedded;
    AVPacket *packet = av_packet_alloc();

    bool open(const QString &path, AVMediaType type, AVFormatContext *container, bool combined = false) {
        if (!packet || !file.open(path, false))
            return false;
        input = avformat_alloc_context();
        if (!input)
            return false;
        input->pb = file.io;
        input->flags |= AVFMT_FLAG_CUSTOM_IO;
        input->interrupt_callback = {LocalFile::interrupted, &file};
        input->io_open = [](AVFormatContext *, AVIOContext **, const char *, int, AVDictionary **) {
            return AVERROR(EACCES);
        };
        input->format_whitelist = av_strdup(allowedFormats);
        if (!input->format_whitelist || avformat_open_input(&input, nullptr, nullptr, nullptr) < 0)
            return false;
        return map(primary, type, container) && (!combined || map(embedded, AVMEDIA_TYPE_AUDIO, container));
    }

    bool map(Mapping &mapping, AVMediaType type, AVFormatContext *container) {
        int index = av_find_best_stream(input, type, -1, -1, nullptr, 0);
        if (index < 0 || (type == AVMEDIA_TYPE_VIDEO && input->streams[index]->codecpar->width <= 0)) {
            if (avformat_find_stream_info(input, nullptr) < 0)
                return false;
            index = av_find_best_stream(input, type, -1, -1, nullptr, 0);
        }
        if (index < 0)
            return false;
        auto *stream = input->streams[index];
        constexpr int pictures =
            AV_DISPOSITION_ATTACHED_PIC | AV_DISPOSITION_TIMED_THUMBNAILS | AV_DISPOSITION_STILL_IMAGE;
        if (type == AVMEDIA_TYPE_VIDEO && (stream->disposition & pictures))
            return false;
        auto *output = avformat_new_stream(container, nullptr);
        if (!output || avcodec_parameters_copy(output->codecpar, stream->codecpar) < 0)
            return false;
        output->codecpar->codec_tag = 0;
        output->time_base = stream->time_base;
        output->avg_frame_rate = stream->avg_frame_rate;
        output->sample_aspect_ratio = stream->sample_aspect_ratio;
        mapping = {stream, output, false};
        return true;
    }

    int next() {
        while (!LocalFile::interrupted(&file)) {
            const int result = av_read_frame(input, packet);
            if (result < 0)
                return file.io->error < 0 ? file.io->error : result;
            auto &mapping = packet->stream_index == primary.stream->index ? primary : embedded;
            if (!mapping.stream || packet->stream_index != mapping.stream->index) {
                av_packet_unref(packet);
                continue;
            }
            if ((packet->flags & AV_PKT_FLAG_CORRUPT) || packet->pts == AV_NOPTS_VALUE)
                return AVERROR_INVALIDDATA;
            av_packet_rescale_ts(packet, mapping.stream->time_base, mapping.output->time_base);
            packet->stream_index = mapping.output->index;
            mapping.written = true;
            packet->pos = -1;
            return 0;
        }
        return AVERROR_EXIT;
    }

    bool complete() const { return !input || (primary.written && (!embedded.stream || embedded.written)); }

    int64_t timestamp() const { return packet->dts == AV_NOPTS_VALUE ? packet->pts : packet->dts; }
};

bool setChapters(AVFormatContext *output, const MediaItem &item) {
    if (item.durationMs <= 0 || item.durationMs > std::numeric_limits<qint64>::max() / 1000000)
        return true;
    QMap<qint64, QString> titles;
    const auto chapters = item.extra.value("chapters").toArray();
    for (const auto &value : chapters) {
        const auto row = value.toObject();
        const auto start = row.value("startMs").toInteger(-1);
        if (start < 0 || start >= item.durationMs || titles.contains(start))
            continue;
        auto title = row.value("title").toString();
        title.remove(QChar::Null).replace("\r\n", "\n").replace('\r', '\n');
        if (!title.trimmed().isEmpty())
            titles.insert(start, title.trimmed());
    }
    if (titles.isEmpty())
        return true;
    output->chapters = static_cast<AVChapter **>(av_calloc(titles.size(), sizeof(AVChapter *)));
    if (!output->chapters)
        return false;
    for (auto it = titles.cbegin(); it != titles.cend(); ++it) {
        auto *chapter = static_cast<AVChapter *>(av_mallocz(sizeof(AVChapter)));
        if (!chapter)
            return false;
        output->chapters[output->nb_chapters++] = chapter;
        chapter->id = output->nb_chapters;
        chapter->time_base = {1, 1000};
        chapter->start = it.key();
        const auto next = std::next(it);
        chapter->end = next == titles.cend() ? item.durationMs : next.key();
        if (av_dict_set(&chapter->metadata, "title", it.value().toUtf8().constData(), 0) < 0)
            return false;
    }
    return true;
}

QMap<QString, QString> musicTags(const MediaItem &item) {
    QMap<QString, QString> tags;
    const auto add = [&tags](const QString &key, QString value) {
        value.remove(QChar::Null);
        value = value.trimmed();
        if (!value.isEmpty())
            tags.insert(key, value);
    };
    add("title", item.title);
    add("artist", item.author);
    add("album", item.album);
    return tags;
}

QString convertAudio(Track &audio, LocalFile &destination, const QString &path, Container target,
                     const std::atomic_bool &cancelled, MusicQuality quality,
                     const QMap<QString, QString> &tags) {
    const auto program = QStandardPaths::findExecutable("ffmpeg");
    if (program.isEmpty())
        return QObject::tr("This format requires FFmpeg. Install it or choose Original.");
    const int input = audio.file.file.handle();
    const int output = destination.file.handle();
    if (input < 3 || output < 3 || !audio.file.file.seek(0))
        return QObject::tr("Could not prepare the downloaded audio for conversion.");
    QStringList arguments{"-v",
                          "error",
                          "-nostdin",
                          "-xerror",
                          "-abort_on",
                          "empty_output",
                          "-protocol_whitelist",
                          "fd",
                          "-format_whitelist",
                          allowedFormats,
                          "-threads",
                          "1",
                          "-i",
                          "fd:",
                          "-map",
                          QString("0:%1").arg(audio.primary.stream->index),
                          "-map_metadata",
                          "-1",
                          "-map_metadata:s",
                          "-1",
                          "-map_chapters",
                          "-1",
                          "-threads",
                          "1"};
    const bool highest = quality == MusicQuality::Highest;
    const auto rate = QString::number(static_cast<int>(quality));
    switch (target.audioCodec) {
    case AV_CODEC_ID_AAC:
        arguments += {"-c:a", "aac", "-b:a", highest ? QStringLiteral("320k") : rate};
        break;
    case AV_CODEC_ID_OPUS:
        arguments += {"-c:a", "libopus", "-b:a", highest ? QStringLiteral("256k") : rate, "-vbr", "on"};
        break;
    case AV_CODEC_ID_MP3:
        arguments += {"-c:a", "libmp3lame", highest ? "-q:a" : "-b:a", highest ? QStringLiteral("0") : rate};
        break;
    default:
        return QObject::tr("Unsupported audio format.");
    }
    for (auto it = tags.cbegin(); it != tags.cend(); ++it)
        arguments += {"-metadata", it.key() + '=' + it.value()};
    arguments += {"-f", target.name, "fd:"};
    QProcess process;
    QProcessEnvironment environment;
    environment.insert("LC_ALL", "C");
    process.setProcessEnvironment(environment);
    process.setWorkingDirectory(QFileInfo(path).absolutePath());
    process.setStandardErrorFile(QProcess::nullDevice());
    process.setChildProcessModifier([input, output] {
        if (::dup2(input, STDIN_FILENO) < 0 || ::dup2(output, STDOUT_FILENO) < 0)
            ::_exit(1);
    });
    process.start(program, arguments);
    if (!process.waitForStarted())
        return QObject::tr("Could not start FFmpeg for audio conversion.");
    constexpr int cancellationPollMs = 100;
    while (process.state() != QProcess::NotRunning) {
        if (cancelled.load()) {
            process.kill();
            process.waitForFinished();
            return QObject::tr("Download cancelled.");
        }
        process.waitForFinished(cancellationPollMs);
    }
    if (process.exitStatus() != QProcess::NormalExit || process.exitCode() != 0 ||
        !destination.file.flush() || destination.file.size() <= 0)
        return QObject::tr("FFmpeg could not convert this audio. Check codecs and free space. If the "
                           "recording is damaged, remove it and download it again.");
    return {};
}

}

QString muxDownload(const QString &videoPath, const QString &audioPath, const QString &outputPath,
                    const std::atomic_bool &cancelled, bool *retryLocal, DownloadFormat format,
                    const MediaItem &item, MusicQuality quality) {
    if (retryLocal)
        *retryLocal = false;
    const auto failure = [&](const QString &error, bool storageError = false) {
        if (retryLocal)
            *retryLocal = storageError;
        return cancelled.load() ? QObject::tr("Download cancelled.") : error;
    };
    const auto target = containerFor(format);
    const bool audioOnly = target.audioCodec != AV_CODEC_ID_NONE;
    if (!target.name || videoPath.isEmpty() != audioOnly || (audioOnly && audioPath.isEmpty()))
        return QObject::tr("Invalid download format or tracks.");
    AVFormatContext *container = nullptr;
    if (avformat_alloc_output_context2(&container, nullptr, target.name, nullptr) < 0)
        return failure(QObject::tr("Could not create the requested media container."), true);
    Track video(cancelled);
    Track audio(cancelled);
    LocalFile destination(cancelled);
    const auto release = qScopeGuard([&] { avformat_free_context(container); });
    if (cancelled.load() ||
        (!audioOnly && !video.open(videoPath, AVMEDIA_TYPE_VIDEO, container, audioPath.isEmpty())) ||
        (!audioPath.isEmpty() && !audio.open(audioPath, AVMEDIA_TYPE_AUDIO, container)))
        return failure(QObject::tr("Could not read the downloaded tracks."));
    if (!audioOnly && !setChapters(container, item))
        return failure(QObject::tr("Could not prepare the video chapters."), true);
    auto cleanup = qScopeGuard([&] {
        if (destination.file.isOpen())
            QFile::remove(outputPath);
    });
    if (!destination.open(outputPath, true))
        return failure(QObject::tr("Could not create the combined download."), true);
    if (audioOnly) {
        const auto tags = musicTags(item);
        if (quality != MusicQuality::Highest || audio.primary.stream->codecpar->codec_id != target.audioCodec) {
            const auto error = convertAudio(audio, destination, outputPath, target, cancelled, quality, tags);
            if (!error.isEmpty() || cancelled.load())
                return failure(error, true);
            cleanup.dismiss();
            return {};
        }
        auto **metadata = format == DownloadFormat::Opus ? &audio.primary.output->metadata : &container->metadata;
        for (auto it = tags.cbegin(); it != tags.cend(); ++it)
            if (av_dict_set(metadata, it.key().toUtf8().constData(), it.value().toUtf8().constData(), 0) < 0)
                return failure(QObject::tr("Could not prepare the audio tags."), true);
    }
    container->pb = destination.io;
    container->flags |= AVFMT_FLAG_CUSTOM_IO;
    if (avformat_write_header(container, nullptr) < 0)
        return failure(QObject::tr("These tracks cannot be stored in the selected format."),
                       destination.io->error < 0);
    int nextVideo = video.input ? video.next() : AVERROR_EOF;
    int nextAudio = audio.input ? audio.next() : AVERROR_EOF;
    while (!cancelled.load()) {
        if ((nextVideo < 0 && nextVideo != AVERROR_EOF) || (nextAudio < 0 && nextAudio != AVERROR_EOF))
            return failure(QObject::tr("The downloaded tracks are damaged or incomplete."));
        if (nextVideo == AVERROR_EOF && nextAudio == AVERROR_EOF)
            break;
        const bool writeVideo =
            nextAudio == AVERROR_EOF ||
            (nextVideo == 0 && av_compare_ts(video.timestamp(), video.primary.output->time_base,
                                             audio.timestamp(), audio.primary.output->time_base) <= 0);
        Track &track = writeVideo ? video : audio;
        if (av_write_frame(container, track.packet) < 0 || destination.io->error < 0)
            return failure(QObject::tr("Could not write the combined download."), destination.io->error < 0);
        av_packet_unref(track.packet);
        (writeVideo ? nextVideo : nextAudio) = track.next();
    }
    if (cancelled.load() || !video.complete() || !audio.complete() || av_write_trailer(container) < 0)
        return failure(QObject::tr("Could not finish combining the downloaded tracks."),
                       destination.io->error < 0);
    avio_flush(destination.io);
    if (cancelled.load() || destination.io->error < 0 || !destination.file.flush())
        return failure(QObject::tr("Could not save the combined download."), true);
    cleanup.dismiss();
    return {};
}

}
