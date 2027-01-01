#include "engine.h"
#include "video_surface.h"

#include <mpv/client.h>

#include <QDir>
#include <QFileInfo>
#include <QPointer>
#include <QRegularExpression>
#include <QThreadPool>
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <limits>
#include <optional>
#include <utility>

namespace videre {

namespace {
constexpr qint64 maxSubtitleBytes = 8 * 1024 * 1024;

QByteArray mediaPath(const QUrl &url)
{
    if (!url.isValid() || url.isRelative() || !url.userInfo().isEmpty())
        return {};
    if (url.isLocalFile()) {
        const QString path = url.toLocalFile();
        if (!url.host().isEmpty() || !QDir::isAbsolutePath(path) || path.contains(QChar::Null)
            || !QFileInfo(path).isFile())
            return {};
        return QFile::encodeName(path);
    }
    if ((url.scheme() != "https" && url.scheme() != "http") || url.host().isEmpty())
        return {};
    return url.toEncoded(QUrl::RemoveFragment);
}

bool isLeasedManifest(const QUrl &url)
{
    static const QRegularExpression path(QStringLiteral(R"(^/[A-Za-z0-9_-]+[.]m3u8$)"));
    return url.scheme() == "http" && url.host() == "127.0.0.1" && url.port() > 0
           && !url.authority().contains('@') && !url.hasQuery() && !url.hasFragment()
           && path.match(url.path(QUrl::FullyEncoded)).hasMatch();
}

std::optional<QByteArray> headerFields(const Headers &headers)
{
    QList<QByteArray> result;
    for (auto it = headers.cbegin(); it != headers.cend(); ++it) {
        const QByteArray key = it.key().toLower();
        const QByteArray &value = it.value();
        if (key != "accept" && key != "accept-language" && key != "user-agent"
            && key != "origin" && key != "referer")
            return {};
        if (std::any_of(value.begin(), value.end(), [](char c) { return c < ' ' || c == 127; }))
            return {};
        if (key == "origin" || key == "referer") {
            const QUrl url = QUrl::fromEncoded(value, QUrl::StrictMode);
            if (url.isLocalFile() || mediaPath(url).isEmpty() || url.hasQuery() || url.hasFragment())
                return {};
        }
        QByteArray field = it.key() + ": " + value;
        field.replace("\\", "\\\\").replace(",", "\\,");
        result.append(field);
    }
    return result.join(',');
}

QByteArray seconds(qint64 ms)
{
    return QByteArray::number(ms / 1000.0, 'f', 3);
}

mpv_node field(const mpv_node &value, const char *key)
{
    if (value.format == MPV_FORMAT_NODE_MAP) {
        const auto *map = value.u.list;
        for (int i = 0; i < map->num; ++i) {
            if (qstrcmp(map->keys[i], key) == 0)
                return map->values[i];
        }
    }
    return {};
}

QString text(const mpv_node &map, const char *key)
{
    const auto value = field(map, key);
    return value.format == MPV_FORMAT_STRING ? QString::fromUtf8(value.u.string) : QString();
}

template<class Function>
void forEachItem(const mpv_node &array, Function process)
{
    if (array.format != MPV_FORMAT_NODE_ARRAY)
        return;
    for (int i = 0; i < array.u.list->num; ++i)
        process(array.u.list->values[i]);
}

struct SeekRange {
    qint64 start = 0;
    qint64 end = 0;
};

struct LiveTimeline {
    qint64 position = 0;
    qint64 duration = 0;
    qint64 origin = 0;
    bool seekable = false;
    std::optional<bool> partial;
    bool published = false;
    SeekRange cached;

    void readCache(const mpv_node &state)
    {
        cached = {};
        auto distance = std::numeric_limits<qint64>::max();
        forEachItem(field(state, "seekable-ranges"), [&](const mpv_node &range) {
            const auto first = field(range, "start");
            const auto last = field(range, "end");
            if (first.format != MPV_FORMAT_DOUBLE || last.format != MPV_FORMAT_DOUBLE
                || !std::isfinite(first.u.double_) || !std::isfinite(last.u.double_)
                || first.u.double_ >= last.u.double_ || last.u.double_ <= 0
                || last.u.double_ >= std::numeric_limits<qint64>::max() / 1000.)
                return;
            const qint64 start = qint64(std::ceil(std::max(first.u.double_, 0.) * 1000));
            const qint64 end = qint64(std::floor(last.u.double_ * 1000));
            if (start >= end)
                return;
            const auto delta = qAbs(position - std::clamp(position, start, end));
            if (delta < distance || (delta == distance && end > cached.end)) {
                cached = {start, end};
                distance = delta;
            }
        });
    }
};

class NodeMap {
public:
    void append(const char *key, const QByteArray &value)
    {
        strings.append(value);
        mpv_node node{};
        node.format = MPV_FORMAT_STRING;
        node.u.string = strings.last().data();
        append(key, node);
    }

    void append(const char *key, mpv_node value)
    {
        keys.append(const_cast<char *>(key));
        values.append(value);
    }

    mpv_node map()
    {
        list = {int(keys.size()), values.data(), keys.data()};
        mpv_node result{};
        result.format = MPV_FORMAT_NODE_MAP;
        result.u.list = &list;
        return result;
    }

private:
    QList<QByteArray> strings;
    QList<char *> keys;
    QList<mpv_node> values;
    mpv_node_list list{};
};
}

class Engine::Backend {
public:
    Backend(Engine *owner, VideoSurface *surface)
        : owner(owner), surface(surface), headless(surface == nullptr), player(mpv_create())
    {
        if (!player) {
            failure = tr("Could not create the media player.");
            return;
        }

        const std::pair<const char *, const char *> options[] = {
            {"config", "no"}, {"load-scripts", "no"}, {"ytdl", "no"}, {"terminal", "no"},
            {"input-default-bindings", "no"}, {"osc", "no"}, {"osd-level", "0"},
            {"save-position-on-quit", "no"}, {"resume-playback", "no"}, {"idle", "yes"},
            {"access-references", "no"}, {"autoload-files", "no"}, {"sub-auto", "no"},
            {"audio-file-auto", "no"}, {"tls-verify", "yes"}, {"demuxer", "lavf"},
            {"cache", "auto"}, {"cache-on-disk", "no"}, {"hr-seek", "yes"},
            {"prefetch-playlist", "no"}, {"gapless-audio", "weak"},
            {"audio-client-name", "Videre"}, {"audio-pitch-correction", "yes"},
            {"vo", headless ? "null" : "libmpv"}, {"video-timing-offset", "0"},
            {"hwdec", "auto-safe"}
        };
        for (const auto &[key, value] : options) {
            if (mpv_set_option_string(player, key, value) < 0) {
                failure = tr("Unsupported player option: %1").arg(key);
                return;
            }
        }
        // load-scripts only controls external files. Built-in UI scripts vary by mpv version.
        for (const char *name : {"load-stats-overlay", "load-auto-profiles", "load-console",
                                 "load-commands", "load-select", "load-context-menu", "load-positioning"}) {
            int result = mpv_set_option_string(player, name, "no");
            if (result == MPV_ERROR_OPTION_NOT_FOUND && qstrcmp(name, "load-console") == 0)
                result = mpv_set_option_string(player, "load-osd-console", "no");
            if (result < 0 && result != MPV_ERROR_OPTION_NOT_FOUND) {
                failure = tr("Unsupported player option: %1").arg(name);
                return;
            }
        }
        if (headless)
            mpv_set_option_string(player, "ao", "null");
        if (mpv_initialize(player) < 0) {
            failure = tr("Could not initialize the media player.");
            return;
        }

        double initialPitch;
        nativePitch = mpv_get_property(player, "pitch", MPV_FORMAT_DOUBLE, &initialPitch)
                      != MPV_ERROR_PROPERTY_NOT_FOUND;
        if (auto *style = mpv_get_property_string(player, "sub-border-style")) {
            hasSubtitleBorderStyle = true;
            mpv_free(style);
        }
        if (auto *color = mpv_get_property_string(player, "sub-back-color")) {
            subtitleBackColor = color;
            mpv_free(color);
        }
        int64_t retries;
        hasCurlRetries = mpv_get_property(player, "options/curl-max-retries", MPV_FORMAT_INT64, &retries) >= 0;
        mpv_request_log_messages(player, "error");
        for (const auto &[name, format, id] : streamProperties) {
            if (id != Cache && id != Partial)
                observe(name, format, id);
        }
        observe("audio-device-list", MPV_FORMAT_NODE, Devices);
        observe("audio-device", MPV_FORMAT_STRING, Device);
        if (!headless)
            observe("idle-active", MPV_FORMAT_FLAG, Idle);
        mpv_set_wakeup_callback(player, wakeup, this);
    }

    ~Backend()
    {
        if (!player)
            return;
        mpv_set_wakeup_callback(player, nullptr, nullptr);
        cancelQueued();
        releaseVideo();
        mpv_terminate_destroy(player);
    }

    enum Property {
        Position, Duration, Buffered, Seekable, Paused, Buffering, Tracks, Cache, Partial, Devices, Device, Idle
    };
    struct StreamProperty {
        const char *name;
        mpv_format format;
        Property id;
    };
    static constexpr StreamProperty streamProperties[]{
        {"time-pos", MPV_FORMAT_DOUBLE, Position},
        {"duration", MPV_FORMAT_DOUBLE, Duration},
        {"demuxer-cache-time", MPV_FORMAT_DOUBLE, Buffered},
        {"seekable", MPV_FORMAT_FLAG, Seekable},
        {"pause", MPV_FORMAT_FLAG, Paused},
        {"paused-for-cache", MPV_FORMAT_FLAG, Buffering},
        {"track-list", MPV_FORMAT_NODE, Tracks},
        {"demuxer-cache-state", MPV_FORMAT_NODE, Cache},
        {"partially-seekable", MPV_FORMAT_FLAG, Partial}
    };
    enum Request { Load, Chapters, Change, Filter, Selection, Seek, Stop, Play, Pause,
                   SubtitleFormat, Subtitle, Snapshot };
    static constexpr quint64 requestTypes = Snapshot + std::size(streamProperties);
    std::array<bool, std::size(streamProperties)> observed{};

    Engine *owner;
    QPointer<VideoSurface> surface;
    const bool headless;
    mpv_handle *player;
    QString failure;
    std::atomic_flag queued{};
    bool rendering = false;
    quint64 generation = 0;
    qint64 entry = -1;
    qint64 started = -1;
    qint64 nextEntry = -1;
    std::optional<quint64> heldLoad;
    bool hasLoadHook = false;
    bool advancing = false;
    PlaybackResources resources;
    bool active = false;
    bool loaded = false;
    bool playing = false;
    bool buffering = false;
    bool audioOnly = false;
    bool videoOnly = false;
    std::optional<LiveTimeline> live;
    bool leasedHls = false;
    bool local = false;
    bool awaitingCompanion = false;
    bool chaptersReady = false;
    QByteArray pendingSubtitle;
    QByteArray subtitleBackColor;
    bool hasSubtitleBorderStyle = false;
    bool requestedPlay = false;
    qint64 clipStart = 0;
    qint64 clipEnd = -1;
    qint64 duration = 0;
    qint64 lastPosition = -1;
    std::optional<qint64> pendingSeek;
    std::optional<qint64> pausedAudioTarget;
    quint64 seekRevision = 0;
    quint64 filterRevision = 0;
    QList<Track> video;
    QList<Track> audio;
    QList<Track> subtitles;
    QList<Chapter> chapters;
    QList<AudioDevice> devices;
    QString device = QStringLiteral("auto");
    QVector<double> gains;
    bool nativePitch = false;
    bool hasCurlRetries = false;
    double filterPitch = 1.0;
    int volumePercent = 100;
    double volumeGain = 1.0;
    double replayGain = 1.0;
    qint64 fadeMs = 0;
    qint64 lengthHintMs = 0;
    bool skipSilence = false;
    bool stableVolume = false;
    bool voiceBoost = false;
    bool bypassEffects = false;
    std::optional<QByteArray> filters{QByteArray{}};

    void releaseVideo()
    {
        if (surface && rendering)
            surface->setPlayer(nullptr);
        rendering = false;
    }

    void observe(const char *name, mpv_format format, Property id)
    {
        if (mpv_observe_property(player, id, name, format) < 0)
            failure = tr("Could not observe playback property: %1").arg(name);
    }

    static void wakeup(void *context)
    {
        auto *self = static_cast<Backend *>(context);
        if (!self->queued.test_and_set()) {
            QMetaObject::invokeMethod(self->owner, [self] {
                self->queued.clear();
                self->drainEvents();
            }, Qt::QueuedConnection);
        }
    }

    quint64 token(quint64 request) const
    {
        auto revision = generation;
        if (request == Seek)
            revision = seekRevision;
        else if (request == Filter)
            revision = filterRevision;
        return revision * requestTypes + request;
    }

    bool change(const char *key, const QByteArray &value, Request request = Change)
    {
        if (!failure.isEmpty())
            return false;
        const char *data = value.constData();
        const int status = mpv_set_property_async(player, token(request), key, MPV_FORMAT_STRING, &data);
        if (status < 0)
            emit owner->warning(tr("Unable to set %1: %2").arg(key, mpv_error_string(status)));
        return status >= 0;
    }

    bool command(Request request, const char **args)
    {
        if (!failure.isEmpty())
            return false;
        const int status = mpv_command_async(player, token(request), args);
        if (status < 0) {
            if (request == Subtitle)
                pendingSubtitle.clear();
            emit owner->warning(tr("Unable to request %1: %2").arg(args[0], mpv_error_string(status)));
        }
        return status >= 0;
    }

    void setPlaying(bool next)
    {
        if (next && requestedPlay)
            pausedAudioTarget.reset();
        if (playing != next) {
            playing = next;
            emit owner->playingChanged(playing);
        }
    }

    void setBuffering(bool next)
    {
        if (buffering != next) {
            buffering = next;
            emit owner->bufferingChanged(buffering);
        }
    }

    qint64 bounded(qint64 value) const
    {
        value = std::max(value, clipStart);
        if (duration > 0)
            value = std::min(value, duration);
        return value;
    }

    void position(qint64 ms)
    {
        const qint64 next = bounded(ms);
        if (lastPosition != next) {
            lastPosition = next;
            emit owner->positionChanged(next);
        }
    }

    void publishLiveWindow()
    {
        auto range = live->cached;
        if (!range.end && live->seekable && live->partial == false)
            range.end = live->duration;
        const auto serial = generation;
        const auto length = range.end - range.start;
        const bool resized = !live->published || duration != length;
        const bool availabilityChanged = !live->published || (duration > 0) != (length > 0);
        live->published = true;
        live->origin = range.start;
        duration = length;
        if (resized)
            emit owner->durationChanged(length);
        if (resized && generation == serial)
            emit owner->bufferedChanged(length);
        if (availabilityChanged && generation == serial)
            emit owner->seekableChanged(length > 0);
        if (generation == serial)
            position(length > 0 ? live->position - range.start : 0);
    }

    void reset()
    {
        ++generation;
        if (live) {
            mpv_unobserve_property(player, Cache);
            mpv_unobserve_property(player, Partial);
            live.reset();
        }
        entry = -1;
        active = loaded = advancing = false;
        requestedPlay = false;
        ++seekRevision;
        pendingSeek.reset();
        pausedAudioTarget.reset();
        pendingSubtitle.clear();
        chaptersReady = awaitingCompanion = false;
        lastPosition = -1;
        observed.fill(false);
        video.clear();
        audio.clear();
        subtitles.clear();
        chapters.clear();
        setPlaying(false);
        setBuffering(false);
    }

    void stop()
    {
        cancelQueued();
        const bool wasActive = active;
        reset();
        if (wasActive) {
            const char *args[]{"stop", nullptr};
            command(Stop, args);
        }
    }

    void fail(const QString &reason)
    {
        stop();
        emit owner->error(reason);
    }

    void appendFades(QList<QByteArray> &parts) const
    {
        if (!fadeMs || !local || !audioOnly)
            return;
        const qint64 length = duration > 0 ? duration - clipStart : lengthHintMs;
        if (length < 2 || length > std::numeric_limits<qint64>::max() - clipStart)
            return;
        const qint64 ramp = std::min(fadeMs, length / 2);
        parts.append("afade=t=in:st=" + seconds(clipStart) + ":d=" + seconds(ramp));
        parts.append("afade=t=out:st=" + seconds(clipStart + length - ramp) + ":d=" + seconds(ramp));
    }

    void applyFilters()
    {
        QList<QByteArray> parts;
        if (audioOnly && skipSilence) {
            parts.append("silenceremove=start_periods=1:start_threshold=-60dB:"
                         "stop_periods=-1:stop_threshold=-60dB:stop_duration=0.15:timestamp=copy");
        }
        for (qsizetype i = 0; i < gains.size(); ++i) {
            if (gains[i] != 0)
                parts.append("equalizer=f=" + QByteArray::number(equalizerFrequencies[i])
                             + ":t=o:w=1:g=" + QByteArray::number(gains[i]));
        }
        if (filterPitch != 1.0)
            parts.append("rubberband=pitch=" + QByteArray::number(filterPitch));
        if (voiceBoost && !bypassEffects) {
            parts.append("equalizer=f=2000:t=o:w=2:g=3");
            parts.append("volume=-3dB");
        }
        if (stableVolume && !bypassEffects)
            parts.append("acompressor=threshold=0.25:ratio=2:attack=10:release=200:makeup=1");
        if (replayGain != 1.0)
            parts.append("volume=" + QByteArray::number(replayGain));
        appendFades(parts);
        const QByteArray next = parts.isEmpty() ? QByteArray("") : "lavfi=[" + parts.join(',') + ']';
        if (filters && *filters == next)
            return;
        ++filterRevision;
        if (change("af", next, Filter))
            filters = next;
    }

    void filterFailed(const QString &message)
    {
        filters.reset();
        if (!bypassEffects && (stableVolume || voiceBoost)) {
            bypassEffects = true;
            applyFilters();
            emit owner->warning(tr("Audio effects failed. Retrying without stable volume or voice boost."));
            return;
        }
        emit owner->warning(message);
    }

    void setTrack(const char *key, int id)
    {
        if (id < -1) {
            emit owner->warning(tr("Invalid track number."));
            return;
        }
        change(key, id == 0 ? "no" : id == -1 ? "auto" : QByteArray::number(id), Selection);
    }

    void setPaused(bool pause)
    {
        requestedPlay = !pause;
        if (loaded)
            change("pause", pause ? "yes" : "no", pause ? Pause : Play);
    }

    void seek(qint64 ms)
    {
        if (!active || (live && !duration))
            return;
        if (!loaded) {
            pendingSeek = ms;
            return;
        }
        const auto offset = bounded(ms);
        const auto target = seconds(offset + (live ? live->origin : 0));
        const char *args[]{"seek", target.constData(), "absolute+exact", nullptr};
        ++seekRevision;
        pausedAudioTarget.reset();
        if (command(Seek, args) && audioOnly && local && !live && !requestedPlay)
            pausedAudioTarget = offset;
    }

    void announceLoaded()
    {
        if (!awaitingCompanion && chaptersReady) {
            chaptersReady = false;
            emit owner->fileLoaded();
        }
    }

    void loadSubtitle()
    {
        const char *args[]{"sub-add", pendingSubtitle.constData(), "cached", nullptr};
        command(Subtitle, args);
    }

    void configureBuffer(NodeMap &options, bool videoEnabled) const
    {
        constexpr int bytesPerMiB = 1024 * 1024;
        const int forwardBytes = resources.cacheMiB * bytesPerMiB;
        options.append("cache-secs", QByteArray::number(resources.cacheSeconds));
        options.append("demuxer-max-bytes", QByteArray::number(forwardBytes));
        options.append("demuxer-max-back-bytes", QByteArray::number(forwardBytes / 4));
        if (videoEnabled && !resources.hardwareDecoding)
            options.append("hwdec", "no");
        if (videoEnabled && resources.decoderThreads)
            options.append("vd-lavc-threads", QByteArray::number(resources.decoderThreads));
    }

    void progressiveOptions(NodeMap &options, const QUrl &url) const;
    bool queueAudio(const QUrl &url);
    void cancelQueued();
    bool adoptQueued();
    void readTracks(const mpv_node &tracks);
    void property(Property id, const mpv_event_property &change);
    void reply(const mpv_event &event);
    void drainEvents();
};

void Engine::Backend::progressiveOptions(NodeMap &options, const QUrl &url) const
{
    options.append("demuxer-lavf-format", "");
    const bool relay = url.scheme() == "http" && url.host() == "127.0.0.1";
    // The local relay owns retries and failover. Legacy mpv retries a broken relay for 11 seconds.
    if (relay) {
        options.append("stream-lavf-o", "reconnect=0");
        if (hasCurlRetries)
            options.append("curl-max-retries", "0");
    }
    const QByteArray protocols = url.isLocalFile() ? "file" : relay ? "http,tcp" : "http,https,tcp,tls";
    options.append("demuxer-lavf-o", "protocol_whitelist=[" + protocols
                   + "],format_whitelist=[aac,ac3,aiff,ape,asf,avi,caf,eac3,flac,flv,matroska,webm,"
                     "mov,mp3,mp4,m4a,m4v,3gp,3g2,mj2,ogg,opus,wav,wavpack,wv,mpeg,mpegts,"
                     "yuv4mpegpipe,srt,webvtt,ass]");
}

bool Engine::Backend::queueAudio(const QUrl &url)
{
    if (!loaded || !local || !audioOnly || live || clipStart || clipEnd != -1 || nextEntry >= 0
        || !url.isLocalFile() || url.path().endsWith(".m3u8", Qt::CaseInsensitive))
        return false;
    const auto path = mediaPath(url);
    if (path.isEmpty())
        return false;
    if (!hasLoadHook) {
        if (mpv_hook_add(player, 0, "on_load", 0) < 0)
            return false;
        hasLoadHook = true;
    }
    NodeMap options;
    configureBuffer(options, false);
    progressiveOptions(options, url);
    options.append("vid", "no");
    options.append("aid", "auto");
    options.append("sid", "no");
    options.append("pause", "no");
    NodeMap append;
    append.append("name", "loadfile");
    append.append("flags", "append");
    append.append("url", path);
    append.append("options", options.map());
    auto args = append.map();
    mpv_node result{};
    // Append edits the playlist only. Keep the entry ID before any cancellation or replacement.
    if (mpv_command_node(player, &args, &result) < 0)
        return false;
    const auto id = field(result, "playlist_entry_id");
    nextEntry = id.format == MPV_FORMAT_INT64 ? id.u.int64 : -1;
    mpv_free_node_contents(&result);
    int64_t current = -1;
    if (nextEntry < 0 || mpv_get_property(player, "playlist-pos", MPV_FORMAT_INT64, &current) < 0
        || current < 0) {
        const char *remove[]{"playlist-remove", "1", nullptr};
        mpv_command(player, remove);
        nextEntry = -1;
        return false;
    }
    return true;
}

void Engine::Backend::cancelQueued()
{
    if (nextEntry < 0)
        return;
    nextEntry = -1;
    const char *remove[]{"playlist-remove", "1", nullptr};
    const char *stop[]{"stop", nullptr};
    if (!active || mpv_command(player, remove) < 0)
        mpv_command(player, stop);
    if (heldLoad) {
        mpv_hook_continue(player, *heldLoad);
        heldLoad.reset();
    }
}

bool Engine::Backend::adoptQueued()
{
    if (active || nextEntry < 0)
        return false;
    entry = std::exchange(nextEntry, -1);
    active = advancing = requestedPlay = true;
    duration = 0;
    if (heldLoad) {
        const int status = mpv_hook_continue(player, *heldLoad);
        heldLoad.reset();
        if (status < 0) {
            stop();
            return false;
        }
    }
    setBuffering(true);
    return true;
}

void Engine::Backend::readTracks(const mpv_node &tracks)
{
    video.clear();
    audio.clear();
    subtitles.clear();
    std::optional<Track> companion;
    forEachItem(tracks, [&](const mpv_node &value) {
        const auto id = field(value, "id");
        if (id.format != MPV_FORMAT_INT64)
            return;
        const auto type = text(value, "type");
        const auto selected = field(value, "selected");
        QStringList names;
        for (const auto *key : {"title", "lang", "codec"}) {
            const QString part = text(value, key);
            if (!part.isEmpty())
                names.append(part);
        }
        const auto title = names.isEmpty() ? tr("Track %1").arg(id.u.int64) : names.join(" · ");
        Track track{int(id.u.int64), title, selected.format == MPV_FORMAT_FLAG && selected.u.flag};
        if (type == "video")
            video.append(track);
        else if (type == "audio") {
            audio.append(track);
            const auto external = field(value, "external");
            if (external.format == MPV_FORMAT_FLAG && external.u.flag && (!companion || track.selected))
                companion = track;
        } else if (type == "sub")
            subtitles.append(track);
    });
    if (videoOnly && std::none_of(video.cbegin(), video.cend(),
                                  [](const Track &track) { return track.selected; }))
        return fail(tr("The selected file has no playable video track."));
    if (awaitingCompanion) {
        if (!companion)
            return fail(tr("The separate audio stream could not be opened."));
        awaitingCompanion = false;
        if (!companion->selected)
            setTrack("aid", companion->id);
        announceLoaded();
    }
    emit owner->tracksChanged();
}

void Engine::Backend::property(Property id, const mpv_event_property &change)
{
    if (!change.data || change.format == MPV_FORMAT_NONE) {
        if (!loaded || !live)
            return;
        switch (id) {
        case Cache: live->cached = {}; break;
        case Partial: live->partial.reset(); break;
        case Seekable: live->seekable = false; break;
        case Duration: live->duration = 0; break;
        default: return;
        }
        observed[id] = true;
        return publishLiveWindow();
    }
    if (id == Idle) {
        if (!active && change.format == MPV_FORMAT_FLAG && *static_cast<int *>(change.data))
            releaseVideo();
        return;
    }
    if (id == Devices) {
        devices.clear();
        forEachItem(*static_cast<mpv_node *>(change.data), [&](const mpv_node &item) {
            const auto name = text(item, "name");
            if (!name.isEmpty())
                devices.append({name, text(item, "description")});
        });
        emit owner->devicesChanged();
        return;
    }
    if (id == Device) {
        device = QString::fromUtf8(*static_cast<char **>(change.data));
        emit owner->devicesChanged();
        return;
    }
    if (!loaded)
        return;

    observed[id] = true;
    const bool flag = change.format == MPV_FORMAT_FLAG && *static_cast<int *>(change.data);
    const double value = change.format == MPV_FORMAT_DOUBLE ? *static_cast<double *>(change.data) : 0;
    if (!std::isfinite(value) || qAbs(value) >= std::numeric_limits<qint64>::max() / 1000.)
        return;
    const auto ms = qRound64(value * 1000);
    if (live) {
        switch (id) {
        case Position:
            live->position = std::max<qint64>(0, ms);
            return position(duration > 0 ? live->position - live->origin : 0);
        case Duration:
            live->duration = std::max<qint64>(0, ms);
            return publishLiveWindow();
        case Seekable:
            live->seekable = flag;
            return publishLiveWindow();
        case Partial:
            live->partial = flag;
            return publishLiveWindow();
        case Cache:
            live->readCache(*static_cast<mpv_node *>(change.data));
            return publishLiveWindow();
        case Buffered:
            return;
        default:
            break;
        }
    }
    switch (id) {
    case Position:
        // While paused, mpv can subtract queued audio from the exact seek target until resume.
        if (!pausedAudioTarget)
            position(ms);
        break;
    case Duration:
        if (ms > 0) {
            duration = clipEnd >= 0 ? std::min(ms, clipEnd) : ms;
            if (fadeMs && local && audioOnly)
                applyFilters();
            emit owner->durationChanged(duration);
        }
        break;
    case Buffered:
        emit owner->bufferedChanged(bounded(ms));
        break;
    case Seekable:
        emit owner->seekableChanged(flag);
        break;
    case Paused:
        setPlaying(!flag);
        break;
    case Buffering:
        setBuffering(flag);
        break;
    case Tracks:
        readTracks(*static_cast<mpv_node *>(change.data));
        break;
    default:
        break;
    }
}

void Engine::Backend::reply(const mpv_event &event)
{
    const auto request = event.reply_userdata % requestTypes;
    if (event.reply_userdata != token(request) && request != Change)
        return;
    if (request >= Snapshot) {
        const auto id = static_cast<Property>(request - Snapshot);
        if (loaded && !observed[id] && event.error >= 0)
            property(id, *static_cast<mpv_event_property *>(event.data));
        return;
    }
    if (request == Chapters) {
        if (!loaded)
            return;
        if (event.error >= 0) {
            const auto *prop = static_cast<mpv_event_property *>(event.data);
            if (prop->format == MPV_FORMAT_NODE && prop->data) {
                forEachItem(*static_cast<mpv_node *>(prop->data), [&](const mpv_node &chapter) {
                    const auto time = field(chapter, "time");
                    if (time.format == MPV_FORMAT_DOUBLE && std::isfinite(time.u.double_))
                        chapters.append({text(chapter, "title"), qRound64(time.u.double_ * 1000)});
                });
            }
        }
        chaptersReady = true;
        announceLoaded();
        return;
    }
    if (request == Subtitle || (request == SubtitleFormat && event.error < 0))
        pendingSubtitle.clear();
    if (event.error < 0) {
        if (request == Seek || request == Pause)
            pausedAudioTarget.reset();
        const auto message = QString::fromUtf8(mpv_error_string(event.error));
        if (request == Load) {
            fail(tr("Could not open media: %1").arg(message));
        } else if (request == Filter) {
            filterFailed(tr("Could not apply the audio effects: %1").arg(message));
        } else {
            emit owner->warning(tr("Playback setting was rejected: %1").arg(message));
        }
        return;
    }
    if (request == Seek && pausedAudioTarget)
        return position(*pausedAudioTarget);
    if (request == SubtitleFormat && loaded)
        loadSubtitle();
    if ((request == Play || request == Pause) && loaded && requestedPlay == (request == Play))
        setPlaying(requestedPlay);
    if (request == Load) {
        const auto &result = static_cast<mpv_event_command *>(event.data)->result;
        const auto id = field(result, "playlist_entry_id");
        if (id.format == MPV_FORMAT_INT64)
            entry = id.u.int64;
        else
            entry = 0;
    }
}

void Engine::Backend::drainEvents()
{
    while (true) {
        const auto *event = mpv_wait_event(player, 0);
        switch (event->event_id) {
        case MPV_EVENT_NONE:
            return;
        case MPV_EVENT_START_FILE:
            started = static_cast<mpv_event_start_file *>(event->data)->playlist_entry_id;
            break;
        case MPV_EVENT_HOOK: {
            const auto *hook = static_cast<mpv_event_hook *>(event->data);
            // Do not open the queued file until the app revalidates the successor after EOF.
            if (nextEntry >= 0 && started == nextEntry)
                heldLoad = hook->id;
            else if (mpv_hook_continue(player, hook->id) < 0)
                fail(tr("Could not continue opening the media."));
            break;
        }
        case MPV_EVENT_FILE_LOADED:
            if (active && (entry == started || entry == 0)) {
                if (advancing) {
                    const char *trim[]{"playlist-clear", nullptr};
                    if (mpv_command(player, trim) < 0) {
                        fail(tr("Could not retire the previous track."));
                        break;
                    }
                    advancing = false;
                }
                loaded = true;
                if (audioOnly)
                    releaseVideo();
                setPaused(!requestedPlay);
                if (pendingSeek)
                    seek(*std::exchange(pendingSeek, std::nullopt));
                for (const auto &[name, format, id] : streamProperties) {
                    if (live || (id != Cache && id != Partial))
                        mpv_get_property_async(player, token(Snapshot + quint64(id)), name, format);
                }
                if (mpv_get_property_async(player, token(Chapters), "chapter-list", MPV_FORMAT_NODE) < 0) {
                    chaptersReady = true;
                    announceLoaded();
                }
            }
            break;
        case MPV_EVENT_PLAYBACK_RESTART:
            if (loaded)
                setBuffering(false);
            break;
        case MPV_EVENT_END_FILE: {
            const auto &end = *static_cast<mpv_event_end_file *>(event->data);
            if (end.playlist_entry_id == started && (!active || audioOnly))
                releaseVideo();
            if (!active || (end.playlist_entry_id != entry && entry != 0))
                break;
            if (end.reason == MPV_END_FILE_REASON_EOF) {
                if (local && duration > 0)
                    position(duration);
                reset();
                emit owner->ended();
            } else if (end.reason == MPV_END_FILE_REASON_ERROR) {
                fail(tr("Playback failed: %1").arg(mpv_error_string(end.error)));
            } else if (end.reason == MPV_END_FILE_REASON_REDIRECT) {
                fail(tr("External playback references are not supported."));
            }
            break;
        }
        case MPV_EVENT_PROPERTY_CHANGE:
            property(static_cast<Property>(event->reply_userdata),
                     *static_cast<mpv_event_property *>(event->data));
            break;
        case MPV_EVENT_COMMAND_REPLY:
        case MPV_EVENT_GET_PROPERTY_REPLY:
        case MPV_EVENT_SET_PROPERTY_REPLY:
            reply(*event);
            break;
        case MPV_EVENT_QUEUE_OVERFLOW:
            fail(tr("Playback stopped because the event queue overflowed."));
            break;
        case MPV_EVENT_LOG_MESSAGE: {
            const auto *message = static_cast<mpv_event_log_message *>(event->data);
            const QByteArray prefix(message->prefix);
            if (prefix.startsWith("af") || prefix.startsWith("lavfi"))
                emit owner->warning(tr("The audio filter could not process this stream."));
            break;
        }
        default:
            break;
        }
    }
}

Engine::Engine(VideoSurface *surface, QObject *parent)
    : QObject(parent), backend(std::make_unique<Backend>(this, surface))
{
}

Engine::~Engine() = default;

void Engine::retireAudio(std::unique_ptr<Engine> retired)
{
    if (!retired)
        return;
    auto &b = *retired->backend;
    if (!b.player || !b.failure.isEmpty() || b.active || b.loaded || !b.audioOnly || b.rendering)
        return;

    b.cancelQueued();
    mpv_set_wakeup_callback(b.player, nullptr, nullptr);
    auto *player = std::exchange(b.player, nullptr);
    retired.reset();
    QThreadPool::globalInstance()->start([player] { mpv_terminate_destroy(player); });
}

void Engine::open(const QUrl &url, bool audioOnly, qint64 positionMs, bool autoplay, const QUrl &audioUrl,
                  qint64 clipEndMs, qint64 clipStartMs, const Headers &headers, bool leasedHls, bool live)
{
    openMedia(url, audioOnly ? Mode::Audio : Mode::Video, positionMs, autoplay, audioUrl,
              clipEndMs, clipStartMs, headers, leasedHls, live);
}

void Engine::openVideoOnly(const QUrl &url, qint64 positionMs)
{
    if (!url.isLocalFile())
        return backend->fail(tr("Choose a local video file."));
    openMedia(url, Mode::VideoOnly, positionMs, false, {}, -1, 0, {}, false, false);
}

void Engine::openMedia(const QUrl &url, Mode mode, qint64 positionMs, bool autoplay, const QUrl &audioUrl,
                       qint64 clipEndMs, qint64 clipStartMs, const Headers &headers, bool leasedHls, bool live)
{
    const bool audioOnly = mode == Mode::Audio;
    auto &b = *backend;
    if (!b.failure.isEmpty())
        return b.fail(b.failure);
    const auto path = mediaPath(url);
    const auto audioPath = mediaPath(audioUrl);
    const auto fields = headerFields(headers);
    if (path.isEmpty() || (!audioUrl.isEmpty() && audioPath.isEmpty()) || !fields
        || (url.isLocalFile() && !headers.isEmpty()))
        return b.fail(tr("Unsupported media source or request headers."));
    if (leasedHls && (!isLeasedManifest(url) || !headers.isEmpty() || !audioUrl.isEmpty()))
        return b.fail(tr("Adaptive playback requires a local media relay."));
    if (!leasedHls && url.path().endsWith(".m3u8", Qt::CaseInsensitive))
        return b.fail(tr("Open this playlist through the media relay."));
    if (clipStartMs < 0 || (clipEndMs != -1 && clipEndMs <= clipStartMs)
        || (live && (clipStartMs || clipEndMs != -1)))
        return b.fail(tr("Invalid media clip boundaries."));
    if (!audioOnly && !b.headless) {
        if (!b.surface || (!b.rendering && !b.surface->setPlayer(b.player)))
            return b.fail(tr("Could not initialize video output."));
        b.rendering = true;
    }

    b.cancelQueued();
    b.reset();
    if (live) {
        b.live.emplace();
        for (const auto &[name, format, id] : Backend::streamProperties) {
            if (id == Backend::Cache || id == Backend::Partial)
                b.observe(name, format, id);
        }
        if (!b.failure.isEmpty())
            return b.fail(b.failure);
    }
    b.active = true;
    b.requestedPlay = autoplay;
    b.audioOnly = audioOnly;
    b.videoOnly = mode == Mode::VideoOnly;
    b.leasedHls = leasedHls;
    b.local = url.isLocalFile();
    b.awaitingCompanion = !audioPath.isEmpty();
    b.clipStart = clipStartMs;
    b.clipEnd = clipEndMs;
    b.duration = clipEndMs > 0 ? clipEndMs : 0;
    b.bypassEffects = false;
    b.applyFilters();
    const qint64 start = live ? 0 : b.bounded(positionMs);

    NodeMap options;
    b.configureBuffer(options, !audioOnly);
    options.append("vid", audioOnly ? "no" : "auto");
    options.append("aid", b.videoOnly ? "no" : audioPath.isEmpty() ? "auto" : "1");
    options.append("sid", mode == Mode::Video ? "auto" : "no");
    if (b.videoOnly) {
        options.append("audio-display", "no");
        options.append("keep-open", "yes");
    }
    options.append("pause", autoplay ? "no" : "yes");
    if (start > 0)
        options.append("start", seconds(start));
    if (clipEndMs >= 0)
        options.append("end", seconds(clipEndMs));
    if (!audioPath.isEmpty())
        options.append("audio-files-append", audioPath);
    if (!fields->isEmpty())
        options.append("http-header-fields", *fields);
    if (leasedHls) {
        options.append("access-references", "yes");
        options.append("demuxer-lavf-format", "hls");
        options.append("demuxer-lavf-o", "protocol_whitelist=[http,tcp],"
                       "format_whitelist=[hls,mpegts,aac,mov,mp4,m4a,mp3,srt,webvtt,ass]");
    } else {
        b.progressiveOptions(options, url);
    }

    NodeMap args;
    args.append("name", "loadfile");
    args.append("url", path);
    args.append("flags", "replace");
    args.append("options", options.map());
    auto command = args.map();
    const int result = mpv_command_node_async(b.player, b.token(Backend::Load), &command);
    if (result < 0)
        return b.fail(tr("Could not load media: %1").arg(mpv_error_string(result)));
    b.setBuffering(true);
}

bool Engine::queueNextAudio(const QUrl &url) { return backend->queueAudio(url); }
void Engine::cancelNextAudio() { backend->cancelQueued(); }
bool Engine::adoptNextAudio() { return backend->adoptQueued(); }

void Engine::setResources(const PlaybackResources &resources)
{
    if (resources.cacheSeconds < 5 || resources.cacheSeconds > 120
        || resources.cacheMiB < 4 || resources.cacheMiB > 128
        || resources.decoderThreads < 0 || resources.decoderThreads > 16)
        return emit warning(tr("Invalid playback buffer or decoder limits."));
    backend->resources = resources;
}

void Engine::play() { backend->setPaused(false); }
void Engine::pause() { backend->setPaused(true); }
void Engine::stop() { backend->stop(); }
void Engine::seek(qint64 ms) { backend->seek(ms); }

void Engine::setVolume(int percent)
{
    backend->volumePercent = std::clamp(percent, 0, 100);
    backend->change("volume", QByteArray::number(effectiveVolume()));
}

void Engine::setVolumeGain(double linear)
{
    if (!std::isfinite(linear) || linear < 0 || linear > 1)
        return emit warning(tr("Music volume must be between 0% and 100%."));
    if (backend->volumeGain == linear)
        return;
    backend->volumeGain = linear;
    setVolume(backend->volumePercent);
}

double Engine::effectiveVolume() const
{
    // mpv cubes the volume control to obtain linear amplitude.
    return backend->volumePercent * std::cbrt(backend->volumeGain);
}

void Engine::setSpeed(double factor)
{
    if (!std::isfinite(factor) || factor < 0.1 || factor > 8)
        return emit warning(tr("Playback speed must be between 0.1 and 8."));
    backend->change("speed", QByteArray::number(factor));
}

void Engine::setPitch(double factor)
{
    if (!std::isfinite(factor) || factor < 0.25 || factor > 4)
        return emit warning(tr("Pitch must be between 0.25 and 4."));
    if (backend->nativePitch) {
        backend->change("pitch", QByteArray::number(factor));
    } else {
        backend->filterPitch = factor;
        backend->applyFilters();
    }
}

void Engine::setEqualizer(const QVector<double> &gains)
{
    if (gains.size() != qsizetype(equalizerFrequencies.size()) ||
        std::any_of(gains.begin(), gains.end(), [](double v) { return !std::isfinite(v) || std::abs(v) > 12; }))
        return emit warning(tr("The equalizer needs ten gains from −12 to +12 dB."));
    backend->gains = gains;
    backend->applyFilters();
}

void Engine::setSkipSilence(bool enabled)
{
    backend->skipSilence = enabled;
    backend->applyFilters();
}

void Engine::setSoundEffects(bool stableVolume, bool voiceBoost)
{
    if (backend->stableVolume == stableVolume && backend->voiceBoost == voiceBoost)
        return;
    backend->stableVolume = stableVolume;
    backend->voiceBoost = voiceBoost;
    backend->bypassEffects = false;
    backend->applyFilters();
}

void Engine::setReplayGain(double linear)
{
    if (!std::isfinite(linear) || linear < 0 || linear > 16)
        return emit warning(tr("The requested ReplayGain level is out of range."));
    backend->replayGain = linear;
    backend->applyFilters();
}

void Engine::setFade(qint64 durationMs, qint64 lengthMs)
{
    if (durationMs != 0 && (durationMs < 1000 || durationMs > 10000 || lengthMs < 0))
        return emit warning(tr("Fade length must be between 1 and 10 seconds."));
    if (!durationMs && !backend->fadeMs)
        return;
    backend->fadeMs = durationMs;
    backend->lengthHintMs = lengthMs;
    if (backend->active && backend->local && backend->audioOnly)
        backend->applyFilters();
}

void Engine::setAudioDevice(const QString &name)
{
    if (name != "auto" && !std::any_of(backend->devices.begin(), backend->devices.end(),
                                       [&](const AudioDevice &d) { return d.name == name; }))
        return emit warning(tr("The requested audio output is not available."));
    backend->change("audio-device", name.toUtf8());
}

void Engine::setVideoTrack(int id) { backend->setTrack("vid", id); }
void Engine::setAudioTrack(int id) { backend->setTrack("aid", id); }
void Engine::setSubtitleTrack(int id) { backend->setTrack("sid", id); }

void Engine::addSubtitle(const QUrl &url)
{
    const auto path = mediaPath(url);
    if (path.isEmpty() || !backend->loaded)
        return emit warning(tr("Cannot load subtitles for this source."));
    if (!backend->pendingSubtitle.isEmpty())
        return emit warning(tr("A subtitle track is still loading."));
    const auto suffix = QFileInfo(url.path()).suffix().toLower();
    if (url.isLocalFile()) {
        const qint64 size = QFileInfo(url.toLocalFile()).size();
        if ((suffix != "srt" && suffix != "vtt" && suffix != "ass" && suffix != "ssa")
            || size <= 0 || size > maxSubtitleBytes)
            return emit warning(tr("Choose an SRT, VTT, ASS or SSA file up to 8 MiB."));
    }
    backend->pendingSubtitle = path;
    if (backend->leasedHls) {
        const char *format = suffix == "srt" ? "srt" : suffix == "ass" || suffix == "ssa" ? "ass" : "webvtt";
        if (!backend->change("demuxer-lavf-format", format, Backend::SubtitleFormat))
            backend->pendingSubtitle.clear();
    } else {
        backend->loadSubtitle();
    }
}

void Engine::setSubtitleDelay(double seconds)
{
    if (!std::isfinite(seconds))
        return emit warning(tr("Invalid subtitle delay."));
    backend->change("sub-delay", QByteArray::number(seconds));
}

void Engine::setSubtitleScale(double factor)
{
    if (!std::isfinite(factor) || factor <= 0)
        return emit warning(tr("Invalid subtitle scale."));
    backend->change("sub-scale", QByteArray::number(factor));
}

void Engine::setSubtitleBackground(bool enabled)
{
    if (backend->subtitleBackColor.isEmpty())
        return emit warning(tr("Subtitle backgrounds are unavailable."));
    backend->change("sub-back-color", enabled ? QByteArrayLiteral("#CC000000") : backend->subtitleBackColor);
    if (backend->hasSubtitleBorderStyle)
        backend->change("sub-border-style", enabled ? "background-box" : "outline-and-shadow");
}

void Engine::setAudioDelay(double seconds)
{
    if (!std::isfinite(seconds))
        return emit warning(tr("Invalid audio delay."));
    backend->change("audio-delay", QByteArray::number(seconds));
}

QList<Track> Engine::videoTracks() const { return backend->video; }
QList<Track> Engine::audioTracks() const { return backend->audio; }
QList<Track> Engine::subtitleTracks() const { return backend->subtitles; }
QList<Chapter> Engine::chapters() const { return backend->chapters; }
QList<AudioDevice> Engine::audioDevices() const { return backend->devices; }
QString Engine::selectedAudioDevice() const { return backend->device; }

}
