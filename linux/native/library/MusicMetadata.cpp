#include "MusicMetadata.h"
#include "FileRevision.h"

#include <QBuffer>
#include <QFileInfo>
#include <QHash>
#include <QImageReader>
#include <QRegularExpression>
#include <QScopeGuard>
#include <QSet>
#include <QtEndian>
#include <algorithm>
#include <cstring>

#include <cmath>
#include <fcntl.h>
#include <limits>
#include <sys/stat.h>
#include <tuple>
#include <unistd.h>

extern "C" {
#include <libavformat/avformat.h>
#include <libavutil/replaygain.h>
}

namespace videre::library {
namespace {

constexpr int maxArtBytes = 8 * 1024 * 1024;
constexpr int maxLyricsBytes = 512 * 1024;

bool fail(QString *error, const QString &message) {
    if (error) *error = message;
    return false;
}

bool openFile(QFile &file, const QString &path) {
    const int fd = ::open(QFile::encodeName(path).constData(), O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW);
    if (fd < 0) return false;
    struct stat info{};
    if (::fstat(fd, &info) == 0 && S_ISREG(info.st_mode) && info.st_size > 0 &&
        file.open(fd, QIODevice::ReadOnly | QIODevice::Unbuffered, QFileDevice::AutoCloseHandle)) {
        return true;
    }
    ::close(fd);
    return false;
}

bool current(const Track &track) {
    return fileRevision(track.path) == track.revision;
}

class AudioInput {
public:
    explicit AudioInput(std::function<bool()> cancelled = {}) : cancelled(std::move(cancelled)) {}
    bool interrupted() const { return cancelled && cancelled(); }
    int descriptor() const { return file.handle(); }
    AudioInput(const AudioInput &) = delete;
    AudioInput &operator=(const AudioInput &) = delete;

    ~AudioInput() {
        avformat_close_input(&format);
        if (io) {
            av_freep(&io->buffer);
            avio_context_free(&io);
        }
    }

    enum class Read { AudioDetails, TagsOnly };

    bool open(const QString &path, QString *error, Read purpose = Read::AudioDetails) {
        if (interrupted()) return fail(error, "Metadata read cancelled.");
        if (!openFile(file, path)) return fail(error, "Cannot open the audio file.");
        constexpr int bufferBytes = 32 * 1024;
        auto *buffer = static_cast<unsigned char *>(av_malloc(bufferBytes));
        if (!buffer) return fail(error, "Cannot allocate an audio buffer.");
        io = avio_alloc_context(buffer, bufferBytes, 0, this, read, nullptr, seek);
        if (!io) {
            av_free(buffer);
            return fail(error, "Cannot initialize audio input.");
        }
        format = avformat_alloc_context();
        if (!format) return fail(error, "Cannot initialize media reader.");
        format->interrupt_callback = {
            [](void *opaque) { return int(static_cast<AudioInput *>(opaque)->interrupted()); }, this};
        format->pb = io;
        format->flags |= AVFMT_FLAG_CUSTOM_IO;
        format->io_open = [](AVFormatContext *, AVIOContext **, const char *, int, AVDictionary **) {
            return AVERROR(EACCES);
        };
        format->format_whitelist =
            av_strdup("aac,aiff,ape,asf,flac,matroska,webm,mov,mp4,m4a,3gp,3g2,mj2,mp3,ogg,wav,wv");
        if (!format->format_whitelist) return fail(error, "Cannot configure media reader.");
        const auto *flac = avio_rb32(io) == MKBETAG('f', 'L', 'a', 'C') ? av_find_input_format("flac") : nullptr;
        if (avio_seek(io, 0, SEEK_SET) != 0 ||
            avformat_open_input(&format, QFile::encodeName(path).constData(), flac, nullptr) < 0)
            return fail(error, "Unsupported or damaged audio file.");
        if (!collectStreams(error)) return false;
        if (purpose == Read::TagsOnly && audio) return true;
        if (flac && audio && durationMs() > 0 && audio->codecpar->codec_id == AV_CODEC_ID_FLAC &&
            audio->codecpar->extradata_size == 34) {
            return flacStreamInfo(error);
        }
        if (!audio || audio->codecpar->sample_rate <= 0 || audio->codecpar->ch_layout.nb_channels <= 0 ||
            durationMs() <= 0) {
            if (avformat_find_stream_info(format, nullptr) < 0 || !collectStreams(error))
                return fail(error, "Cannot identify the audio stream.");
        }
        if (flac && audio && durationMs() <= 0 && !measureFlacDuration())
            return fail(error, "Cannot determine the FLAC duration.");
        if (!audio || audio->codecpar->codec_id == AV_CODEC_ID_NONE || durationMs() <= 0)
            return fail(error, "No playable audio found.");
        return true;
    }

    qint64 durationMs() const {
        if (format->duration > 0) return av_rescale(format->duration, 1000, AV_TIME_BASE);
        if (!audio || audio->duration <= 0) return 0;
        return av_rescale_q(audio->duration, audio->time_base, {1, 1000});
    }

    AVFormatContext *format = nullptr;
    AVStream *audio = nullptr;
    AVPacket *art = nullptr;

private:
    std::function<bool()> cancelled;
    QFile file;
    AVIOContext *io = nullptr;

    bool measureFlacDuration() {
        // Streaming encoders may leave STREAMINFO's total sample count at zero.
        auto *packet = av_packet_alloc();
        if (!packet) return false;
        auto cleanup = qScopeGuard([&] { av_packet_free(&packet); });
        qint64 ticks = 0;
        int status;
        while ((status = av_read_frame(format, packet)) == 0) {
            if (interrupted()) return false;
            if (packet->stream_index == audio->index &&
                (packet->duration <= 0 || __builtin_add_overflow(ticks, packet->duration, &ticks)))
                return false;
            av_packet_unref(packet);
        }
        if (status != AVERROR_EOF || ticks <= 0) return false;
        audio->duration = ticks;
        return true;
    }

    bool flacStreamInfo(QString *error) {
        // FLAC STREAMINFO packs the sample rate, channel count minus one, bit depth minus one
        // and total samples into a single big-endian word after the block and frame sizes.
        auto *codec = audio->codecpar;
        const auto info = qFromBigEndian<quint64>(codec->extradata + 10);
        const int rate = int(info >> 44);
        const int channels = int((info >> 41) & 7) + 1;
        const auto samples = info & ((quint64(1) << 36) - 1);
        if (!rate || !samples || audio->time_base.num != 1 || audio->time_base.den != rate ||
            audio->duration != qint64(samples) || io->error || avio_tell(io) > file.size() - 6 ||
            (avio_rb16(io) & 0xfffe) != 0xfff8)
            return fail(error, "Invalid FLAC stream information or missing audio.");
        codec->sample_rate = rate;
        if (!codec->ch_layout.nb_channels) av_channel_layout_default(&codec->ch_layout, channels);
        if (!codec->bit_rate) codec->bit_rate = av_rescale(file.size(), 8 * rate, samples);
        return true;
    }

    static int read(void *opaque, uint8_t *data, int bytes) {
        auto *input = static_cast<AudioInput *>(opaque);
        if (input->interrupted()) return AVERROR_EXIT;
        const auto count = input->file.read(reinterpret_cast<char *>(data), bytes);
        return count > 0 ? int(count) : count == 0 ? AVERROR_EOF : AVERROR(EIO);
    }

    static int64_t seek(void *opaque, int64_t offset, int whence) {
        auto *input = &static_cast<AudioInput *>(opaque)->file;
        whence &= ~AVSEEK_FORCE;
        if (whence == AVSEEK_SIZE) return input->size();
        if (whence != SEEK_SET && whence != SEEK_CUR && whence != SEEK_END) return AVERROR(EINVAL);
        const qint64 base = whence == SEEK_CUR ? input->pos() : whence == SEEK_END ? input->size() : 0;
        if (base < 0 || offset < -base || offset > std::numeric_limits<qint64>::max() - base)
            return AVERROR(EINVAL);
        return input->seek(base + offset) ? base + offset : AVERROR(EIO);
    }

    bool collectStreams(QString *error) {
        for (unsigned i = 0; i < format->nb_streams; i++) {
            AVStream *stream = format->streams[i];
            if (stream->codecpar->codec_type == AVMEDIA_TYPE_AUDIO && !audio) audio = stream;
            if (stream->codecpar->codec_type != AVMEDIA_TYPE_VIDEO) continue;
            if (!(stream->disposition & AV_DISPOSITION_ATTACHED_PIC))
                return fail(error, "The selected file contains video.");
            auto &picture = stream->attached_pic;
            if (!picture.data || picture.size <= 0 || picture.size > maxArtBytes) continue;
            const auto *type = av_dict_get(stream->metadata, "comment", nullptr, 0);
            if (!art || (type && qstricmp(type->value, "Cover (front)") == 0)) art = &picture;
        }
        return true;
    }
};

class Tags {
public:
    explicit Tags(const AudioInput &input) : separateTotals(input.audio->codecpar->codec_id != AV_CODEC_ID_MP3) {
        for (auto *dict : {input.audio->metadata, input.format->metadata}) {
            const AVDictionaryEntry *entry = nullptr;
            while ((entry = av_dict_get(dict, "", entry, AV_DICT_IGNORE_SUFFIX))) {
                if (strnlen(entry->key, 128) == 128 || strnlen(entry->value, 4097) > 4096) continue;
                const auto key =
                    QByteArray(entry->key).toLower().replace("_", "").replace("-", "").replace(" ", "");
                values.insert(key, entry->value);
            }
        }
    }

    QString value(const char *name, const char *alternate = nullptr) const {
        const char *data = values.value(name);
        if (!data && alternate) data = values.value(alternate);
        if (!data) return {};
        auto text = QString::fromUtf8(data).simplified();
        if (text.size() > 1024 || text.compare("<unknown>", Qt::CaseInsensitive) == 0) return {};
        return text;
    }

    std::pair<int, int> position(const char *name, const char *alternate, const char *totalName,
                                 const char *alternateTotal) const {
        const auto parse = [](const QString &text) {
            if (!std::all_of(text.cbegin(), text.cend(), [](QChar c) { return c >= '0' && c <= '9'; }))
                return 0;
            const auto n = text.toInt();
            return n <= maxPosition ? n : 0;
        };
        const auto field = value(name, alternate);
        const auto number = parse(field.section('/', 0, 0).trimmed());
        if (!number || (!separateTotals && !field.contains('/'))) return {number, 0};
        const auto total = parse(field.contains('/') ? field.section('/', 1).trimmed()
                                                     : value(totalName, alternateTotal));
        return {number, validPosition(number, total) ? total : 0};
    }

    bool contains(const char *name) const { return values.contains(name); }

    std::optional<double> gain(const char *name, bool peak = false) const {
        auto text = value(name);
        if (text.isEmpty()) return {};
        if (!peak && text.endsWith("dB", Qt::CaseInsensitive)) text = text.chopped(2).trimmed();
        static const QRegularExpression decimal(R"(^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$)");
        if (!decimal.match(text).hasMatch()) return {};
        bool ok = false;
        const auto number = text.toDouble(&ok);
        if (!ok || !std::isfinite(number) || (peak && number <= 0)) return {};
        return number;
    }

private:
    const bool separateTotals;
    QHash<QByteArray, const char *> values;
};

const uint8_t *gainSideData(const auto *stream) {
    if constexpr (requires { stream->codecpar->coded_side_data; }) {
        const auto *codec = stream->codecpar;
        const auto *entry = av_packet_side_data_get(codec->coded_side_data, codec->nb_coded_side_data,
                                                    AV_PKT_DATA_REPLAYGAIN);
        return entry && entry->size >= sizeof(AVReplayGain) ? entry->data : nullptr;
    } else {
        size_t size = 0;
        const auto *data = av_stream_get_side_data(stream, AV_PKT_DATA_REPLAYGAIN, &size);
        return size >= sizeof(AVReplayGain) ? data : nullptr;
    }
}

void readGain(Track &track, AVStream *audio, const Tags &tags) {
    track.trackGainDb = tags.gain("replaygaintrackgain");
    track.albumGainDb = tags.gain("replaygainalbumgain");
    track.trackPeak = tags.gain("replaygaintrackpeak", true);
    track.albumPeak = tags.gain("replaygainalbumpeak", true);
    const auto *data = gainSideData(audio);
    if (!data) return;
    AVReplayGain gain;
    memcpy(&gain, data, sizeof(gain));
    constexpr double unitsPerDb = 100000;
    if (!tags.contains("replaygaintrackgain") && gain.track_gain != INT32_MIN)
        track.trackGainDb = gain.track_gain / unitsPerDb;
    if (!tags.contains("replaygainalbumgain") && gain.album_gain != INT32_MIN)
        track.albumGainDb = gain.album_gain / unitsPerDb;
    if (!tags.contains("replaygaintrackpeak") && gain.track_peak) track.trackPeak = gain.track_peak / unitsPerDb;
    if (!tags.contains("replaygainalbumpeak") && gain.album_peak) track.albumPeak = gain.album_peak / unitsPerDb;
}

QImage decodeCover(const QByteArray &bytes, int maxSide) {
    QBuffer input;
    input.setData(bytes);
    input.open(QIODevice::ReadOnly);
    QImageReader reader(&input);
    const auto format = reader.format();
    if (format != "jpeg" && format != "png" && format != "webp") return {};
    const QSize size = reader.size();
    constexpr qint64 maxPixels = 32 * 1024 * 1024;
    if (size.isEmpty() || qint64(size.width()) * size.height() > maxPixels) return {};
    if (size.width() > maxSide || size.height() > maxSide)
        reader.setScaledSize(size.scaled(maxSide, maxSide, Qt::KeepAspectRatio));
    reader.setAutoTransform(true);
    return reader.read();
}

}

bool isAudioFile(const QString &path) {
    static const QSet<QString> extensions = {"aac", "aif", "aiff", "alac", "ape", "flac", "m4a", "m4b",
                                             "mp3", "oga", "ogg",  "opus", "wav", "webm", "wma", "wv"};
    return extensions.contains(QFileInfo(path).suffix().toLower());
}

std::optional<Track> readMetadata(const QString &path, QString *error, std::function<bool()> cancelled) {
    if (error) error->clear();
    const auto revision = fileRevision(path);
    if (!revision || !isAudioFile(path)) {
        fail(error, "Choose a regular local audio file.");
        return {};
    }
    AudioInput input(std::move(cancelled));
    if (!input.open(path, error)) return {};
    const auto *codec = input.audio->codecpar;
    const auto bitrate = codec->bit_rate > 0 ? codec->bit_rate : input.format->bit_rate;
    const Tags tags(input);
    Track track;
    track.path = path;
    track.revision = *revision;
    track.durationMs = input.durationMs();
    track.codec = QString::fromLatin1(avcodec_get_name(codec->codec_id));
    track.sampleRateHz = codec->sample_rate;
    track.channels = codec->ch_layout.nb_channels;
    track.bitrateBps = int(std::clamp<int64_t>(bitrate, 0, INT_MAX));
    track.title = tags.value("title");
    if (track.title.isEmpty()) track.title = QFileInfo(path).completeBaseName();
    track.artist = tags.value("artist");
    track.album = tags.value("album");
    track.albumArtist = tags.value("albumartist");
    track.genre = tags.value("genre");
    // The MOV demuxer reports iTunes rtng as rating. Other formats use rating for stars.
    const bool mp4 = input.format->iformat == av_find_input_format("mov");
    const auto advisory = mp4 ? tags.value("rating", "itunesadvisory") : tags.value("itunesadvisory");
    track.isExplicit = advisory == "1" || advisory == "4";
    track.date = tags.value("tdrl", "date");
    if (track.date.isEmpty()) track.date = tags.value("year");
    track.titleSort = tags.value("titlesort", "sortname");
    track.artistSort = tags.value("artistsort", "sortartist");
    track.albumSort = tags.value("albumsort", "sortalbum");
    track.albumArtistSort = tags.value("albumartistsort", "sortalbumartist");
    if (track.albumArtistSort.isEmpty()) track.albumArtistSort = tags.value("tso2");
    track.releaseType = tags.value("releasetype", "musicbrainzalbumtype");
    std::tie(track.trackNumber, track.trackTotal) =
        tags.position("track", "tracknumber", "tracktotal", "totaltracks");
    std::tie(track.discNumber, track.discTotal) =
        tags.position("disc", "discnumber", "disctotal", "totaldiscs");
    track.embeddedArt = input.art != nullptr;
    readGain(track, input.audio, tags);
    if (input.interrupted()) {
        fail(error, "Metadata read cancelled.");
        return {};
    }
    if (fileRevision(path) != revision) {
        fail(error, "The audio file changed while reading.");
        return {};
    }
    return track;
}

QImage readArtwork(const Track &track, int maxSide, QString *error) {
    if (error) error->clear();
    if (maxSide < 1 || !current(track)) {
        fail(error, "The audio file changed. Refresh the folder.");
        return {};
    }
    if (track.embeddedArt) {
        AudioInput input;
        if (input.open(track.path, error, AudioInput::Read::TagsOnly) && input.art) {
            const auto bytes = QByteArray::fromRawData(reinterpret_cast<char *>(input.art->data), input.art->size);
            auto image = decodeCover(bytes, maxSide);
            if (!image.isNull() && current(track)) return image;
        }
    }
    if (!track.coverPath.isEmpty()) {
        const QFileInfo cover(track.coverPath);
        QFile file;
        if (cover.absolutePath() == QFileInfo(track.path).absolutePath() &&
            cover.canonicalFilePath() == track.coverPath && openFile(file, track.coverPath) &&
            file.size() <= maxArtBytes) {
            const auto bytes = file.read(maxArtBytes + 1);
            if (bytes.size() <= maxArtBytes) {
                auto image = decodeCover(bytes, maxSide);
                if (!image.isNull() && current(track)) {
                    if (error) error->clear();
                    return image;
                }
            }
        }
    }
    if (track.embeddedArt || !track.coverPath.isEmpty()) fail(error, "Cannot read the album artwork.");
    return {};
}

QString readEmbeddedLyrics(const Track &track, QString *error) {
    if (error) error->clear();
    if (!current(track)) {
        fail(error, "The audio file changed. Refresh the folder.");
        return {};
    }
    AudioInput input;
    if (!input.open(track.path, error, AudioInput::Read::TagsOnly)) return {};
    QString fallback;
    for (auto *dict : {input.format->metadata, input.audio->metadata}) {
        const AVDictionaryEntry *entry = nullptr;
        while ((entry = av_dict_get(dict, "", entry, AV_DICT_IGNORE_SUFFIX))) {
            if (strnlen(entry->key, 128) == 128) continue;
            const auto key = QByteArray(entry->key).toLower();
            if (key != "lyrics" && key != "uslt" && key != "unsyncedlyrics" && key != "syncedlyrics" &&
                !key.startsWith("lyrics-"))
                continue;
            if (strnlen(entry->value, maxLyricsBytes + 1) > maxLyricsBytes) continue;
            const auto text = QString::fromUtf8(entry->value).trimmed();
            if (text.isEmpty()) continue;
            if (key == "lyrics-eng") return current(track) ? text : QString();
            if (fallback.isEmpty()) fallback = text;
        }
    }
    return current(track) ? fallback : QString();
}

}
