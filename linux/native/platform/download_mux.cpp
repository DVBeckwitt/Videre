#include "download_mux.h"

#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QMap>
#include <QObject>
#include <QProcess>
#include <QScopeGuard>
#include <QStandardPaths>
#include <algorithm>
#include <cerrno>
#include <cstdlib>
#include <fcntl.h>
#include <limits>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>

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

    bool openInput(const QString &path) {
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
        return input->format_whitelist && avformat_open_input(&input, nullptr, nullptr, nullptr) >= 0;
    }

    bool open(const QString &path, AVMediaType type, AVFormatContext *container, bool combined = false) {
        return openInput(path) && map(primary, type, container) &&
               (!combined || map(embedded, AVMEDIA_TYPE_AUDIO, container));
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

constexpr qint64 maximumAudioUs = 7LL * 86400 * AV_TIME_BASE;

qint64 audioDurationUs(Track &track, const AVStream &stream) {
    if (stream.time_base.num <= 0 || stream.time_base.den <= 0)
        return 0;
    const auto micros = [&](qint64 time) {
        return av_rescale_q(time, stream.time_base, AVRational{1, AV_TIME_BASE});
    };
    if (track.input->duration_estimation_method != AVFMT_DURATION_FROM_BITRATE) {
        if (stream.duration > 0)
            return micros(stream.duration);
        if (track.input->nb_streams == 1 && track.input->duration > 0)
            return track.input->duration;
    }
    // Streaming WebM can omit duration. Measure the selected track without decoding or retaining its packets.
    qint64 first = AV_NOPTS_VALUE;
    qint64 duration = 0;
    while (!LocalFile::interrupted(&track.file)) {
        const int result = av_read_frame(track.input, track.packet);
        if (result < 0)
            return result == AVERROR_EOF && track.file.io->error >= 0 ? duration : 0;
        const auto &packet = *track.packet;
        if (packet.stream_index == stream.index) {
            if ((packet.flags & AV_PKT_FLAG_CORRUPT) || packet.pts == AV_NOPTS_VALUE)
                return 0;
            if (first == AV_NOPTS_VALUE)
                first = packet.pts;
            qint64 end;
            if (__builtin_sub_overflow(packet.pts, first, &end) || end < 0 ||
                __builtin_add_overflow(end, packet.duration, &end))
                return 0;
            duration = micros(end);
            if (duration < 0 || duration > maximumAudioUs)
                return 0;
        }
        av_packet_unref(track.packet);
    }
    return 0;
}

struct AudioEdit {
    QString filter;
    qint64 retainedUs = 0;
};

AudioEdit audioEdit(Track &audio, QList<QPair<qint64, qint64>> cuts) {
    const auto &stream = *audio.primary.stream;
    const auto duration = audioDurationUs(audio, stream);
    if (duration <= 0 || duration > maximumAudioUs)
        return {};
    const auto clamp = [duration](qint64 ms) {
        return std::min(duration, std::clamp(ms, 0LL, maximumAudioUs / 1000) * 1000);
    };
    std::sort(cuts.begin(), cuts.end());
    QList<QPair<qint64, qint64>> keep;
    qint64 cursor = 0;
    for (const auto &[startMs, endMs] : std::as_const(cuts)) {
        const auto start = clamp(startMs);
        const auto end = clamp(endMs);
        if (end <= start)
            return {};
        if (start > cursor)
            keep.append({cursor, start});
        cursor = std::max(cursor, end);
    }
    if (cursor < duration)
        keep.append({cursor, duration});
    if (keep.isEmpty())
        return {};

    AudioEdit edit;
    const auto input = QString("[0:%1]asetpts=PTS-STARTPTS,").arg(stream.index);
    const auto count = keep.size();
    QStringList filters;
    QString split = input + QString("asplit=%1").arg(count);
    QString concat;
    const auto seconds = [](qint64 us) { return QString::number(double(us) / AV_TIME_BASE, 'f', 6); };
    for (qsizetype i = 0; i < count; ++i) {
        const auto [start, end] = keep.at(i);
        edit.retainedUs += end - start;
        const auto part = QString("[part%1]").arg(i);
        const auto kept = QString("[keep%1]").arg(i);
        split += part;
        concat += kept;
        filters.append((count == 1 ? input : part) +
                       QString("atrim=start=%1:end=%2,asetpts=PTS-STARTPTS").arg(seconds(start), seconds(end)) +
                       (count == 1 ? QStringLiteral("[edited]") : kept));
    }
    if (count > 1) {
        filters.prepend(split);
        filters.append(concat + QString("concat=n=%1:v=0:a=1[edited]").arg(count));
    }
    edit.filter = filters.join(';');
    return edit;
}

qint64 verifiedDurationMs(const QString &path, Container target, qint64 retainedUs,
                          const std::atomic_bool &cancelled) {
    Track output(cancelled);
    if (!output.openInput(path) || avformat_find_stream_info(output.input, nullptr) < 0 ||
        output.input->nb_streams != 1 || output.input->nb_chapters != 0)
        return 0;
    const auto &stream = *output.input->streams[0];
    if (stream.codecpar->codec_type != AVMEDIA_TYPE_AUDIO || stream.codecpar->codec_id != target.audioCodec)
        return 0;
    const auto duration = audioDurationUs(output, stream);
    constexpr qint64 encoderPaddingUs = 150000;
    if (duration <= 0 || duration > maximumAudioUs || std::abs(duration - retainedUs) > encoderPaddingUs)
        return 0;
    return (duration + 500) / 1000;
}

QString convertAudio(Track &audio, LocalFile &destination, const QString &path, Container target,
                     const std::atomic_bool &cancelled, MusicQuality quality,
                     const QMap<QString, QString> &tags, const AudioEdit &edit) {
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
                          "fd:"};
    if (edit.filter.isEmpty())
        arguments += {"-map", QString("0:%1").arg(audio.primary.stream->index)};
    else
        arguments += {"-filter_complex_threads", "1", "-filter_complex", edit.filter, "-map", "[edited]"};
    arguments += {"-map_metadata", "-1", "-map_metadata:s", "-1", "-map_chapters", "-1", "-threads", "1"};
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
                    const MediaItem &item, MusicQuality quality, const QList<QPair<qint64, qint64>> &cuts,
                    qint64 *editedDurationMs) {
    if (editedDurationMs)
        *editedDurationMs = 0;
    if (retryLocal)
        *retryLocal = !cuts.isEmpty();
    const auto failure = [&](const QString &error, bool storageError = false) {
        if (retryLocal)
            *retryLocal = storageError || !cuts.isEmpty();
        return cancelled.load() ? QObject::tr("Download cancelled.") : error;
    };
    const auto target = containerFor(format);
    const bool audioOnly = target.audioCodec != AV_CODEC_ID_NONE;
    if (!cuts.isEmpty() && (!audioOnly || cuts.size() > maxDownloadCuts))
        return failure(QObject::tr("Cannot apply these segments to the selected format."));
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
        if (!cuts.isEmpty() || quality != MusicQuality::Highest ||
            audio.primary.stream->codecpar->codec_id != target.audioCodec) {
            AudioEdit edit;
            if (!cuts.isEmpty()) {
                edit = audioEdit(audio, cuts);
                if (edit.filter.isEmpty())
                    return failure(QObject::tr("The saved segments do not fit this audio recording."));
            }
            const auto error = convertAudio(audio, destination, outputPath, target, cancelled, quality, tags, edit);
            if (!error.isEmpty() || cancelled.load())
                return failure(error, true);
            if (!cuts.isEmpty()) {
                const auto length = verifiedDurationMs(outputPath, target, edit.retainedUs, cancelled);
                if (!length || cancelled.load())
                    return failure(QObject::tr("The edited recording could not be verified."));
                if (editedDurationMs)
                    *editedDurationMs = length;
                if (retryLocal)
                    *retryLocal = false;
            }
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
