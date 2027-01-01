#include "core/app.h"
#include "core/publisher.h"
#include "core/sources.h"
#include "core/discovery.h"
#include "core/durable.h"
#include "core/portable.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QElapsedTimer>
#include <QFileInfo>
#include <QJsonArray>
#include <QRandomGenerator>
#include <QScopedValueRollback>
#include <QSet>
#include <QTimer>
#include <algorithm>
#include <stdexcept>

namespace videre {
namespace {

constexpr auto queueName = "playbackQueue";
constexpr qint64 progressIntervalMs = 5000;
constexpr qint64 historyIntervalMs = 60000;
constexpr qint64 restartThresholdMs = 3000;

bool localGrant(const MediaItem &item) {
    return item.extra.value("openedFile").toBool() || item.extra.value("libraryPath").toBool() ||
           item.kind == Kind::LocalAudio || item.kind == Kind::LocalVideo;
}

bool readableLocalFile(const QUrl &url) {
    if (!url.isLocalFile() || !url.authority().isEmpty() || url.hasQuery() || url.hasFragment())
        return false;
    const QFileInfo file(url.toLocalFile());
    return file.isAbsolute() && file.isFile() && file.isReadable() &&
           file.canonicalFilePath() == file.absoluteFilePath();
}

bool transient(const MediaItem &item) {
    return item.extra.value("openedFile").toBool();
}

bool musicTrack(const MediaItem &item) {
    return item.kind == Kind::Song || item.kind == Kind::LocalAudio;
}

bool publicRelatedVideo(const MediaItem &item, const QString &instance) {
    return item.kind == Kind::Video && !item.id.isEmpty() && item.instanceId == instance &&
           item.isPublic && item.url.isEmpty() && !restrictedPlaybackOrigin(item);
}

void preservePlaylist(const MediaItem &requested, MediaItem &resolved) {
    if (!requested.extra.contains("playlistId") || requested.key() != resolved.key() || resolved.live ||
        resolved.kind == Kind::Episode || restrictedPlaybackOrigin(requested) || restrictedPlaybackOrigin(resolved) ||
        requested.extra.value("sponsorEditId") != resolved.extra.value("sponsorEditId"))
        return;
    profile::copyPlaylistContext(requested.extra, resolved.extra);
    const auto title = requested.extra.value("playlistTitle");
    if (resolved.extra.contains("playlistId") && title.isString())
        resolved.extra["playlistTitle"] = title.toString().left(512);
}

}

class App::Impl {
public:
    App &app;
    Store &store;
    PlayerState state;
    Source source;
    Items queue;
    int index = -1;
    Repeat repeat = Repeat::None;
    bool shuffle = false;
    bool closing = false;
    bool retiring = false;
    bool started = false;
    bool checkpointing = false;
    bool queueDirty = false;
    bool savingQueue = false;
    bool retainQueue = true;
    qsizetype persistedPrefix = 0;
    qsizetype changedEnd = -1;
    bool privateQueue = false;
    bool privatePlayback = false;
    bool historyEnabled = false;
    bool pendingResume = false;
    MediaItem history;
    QElapsedTimer listenTimer;
    qint64 listenedMs = 0;
    quint64 serial = 0;
    quint64 resolving = 0;
    quint64 playbackRevision = 0;
    qint64 start = 0;
    QSet<quint64> pending;
    QList<int> remaining;
    QList<int> previous;
    QTimer persistTimer;
    QElapsedTimer progressTimer;
    QElapsedTimer historyTimer;
    std::function<bool(const MediaItem &)> validator;
    std::function<std::optional<MediaItem>(const QString &)> episodeResolver;

    Impl(App &app, Store &store) : app(app), store(store) {
        persistTimer.setSingleShot(true);
        persistTimer.setInterval(350);
    }

    void forgetQueue() {
        retainQueue = false;
        queueDirty = false;
        persistTimer.stop();
    }

    void resetQueuePrivacy() {
        privateQueue = !historyEnabled;
        retainQueue = historyEnabled && store.setting("rememberQueue", true).toBool();
    }

    void updatePrivacy() {
        historyEnabled = !store.setting("incognito", false).toBool() &&
                         store.setting("rememberHistory", true).toBool();
        if (!historyEnabled) {
            privatePlayback = true;
            privateQueue = true;
            forgetQueue();
        }
    }

    void restore() {
        source = {};
        state = {};
        privatePlayback = false;
        updatePrivacy();
        resetQueuePrivacy();
        state.volume = std::clamp(store.setting("volume", 1.).toDouble(), 0., 1.);
        state.muted = store.setting("muted", false).toBool();
        state.rate = std::clamp(store.setting("rate", 1.).toDouble(), .1, 6.);
        repeat = static_cast<Repeat>(std::clamp(store.setting("repeatMode", 0).toInt(), 0, 2));
        shuffle = store.setting("shuffle", false).toBool();
        queue = retainQueue ? store.items(queueName) : Items{};
        index = queue.isEmpty() ? -1 : qBound(0, store.setting("queueIndex", 0).toInt(), int(queue.size() - 1));
        if (index >= 0) {
            state.item = queue.at(index);
            state.durationMs = state.item.durationMs;
            state.positionMs = store.progress(state.item);
        }
        previous.clear();
        remaining.clear();
        queueDirty = false;
        persistedPrefix = queue.size();
        retiring = false;
        emit app.queueChanged();
        emit app.stateChanged(state);
    }

    void persist() {
        persistTimer.stop();
        if (!queueDirty)
            return;
        queueDirty = false;
        if (retainQueue && !privateQueue) {
            QScopedValueRollback saving(savingQueue, true);
            const auto profile = store.profileId();
            const auto saved = store.savePlaybackQueue(queue, index, persistedPrefix, changedEnd);
            if (!queueDirty && retainQueue && profile == store.profileId())
                persistedPrefix = saved;
        }
    }

    void dirtyQueue(qsizetype firstChanged, qsizetype end = -1) {
        if (end == -1)
            changedEnd = -1;
        else if (!queueDirty)
            changedEnd = persistedPrefix == queue.size() ? end : -1;
        else if (changedEnd >= 0)
            changedEnd = qMax(changedEnd, end);
        persistedPrefix = qMin(persistedPrefix, firstChanged);
        if (retainQueue && !privateQueue) {
            queueDirty = true;
            persistTimer.start();
        }
    }

    void markQueueEdited(qsizetype firstChanged, qsizetype end = -1) {
        dirtyQueue(firstChanged, end);
        previous.clear();
        remaining.clear();
    }

    void altered(qsizetype firstChanged = 0, qsizetype end = -1) {
        markQueueEdited(firstChanged, end);
        emit app.queueChanged();
    }

    void checkpoint(bool completed = false, bool final = false) {
        if (!started || checkpointing || transient(state.item) || privatePlayback || !historyEnabled)
            return;
        QScopedValueRollback saving(checkpointing, true);
        const auto revision = playbackRevision;
        const bool recordPosition = !state.item.live && (completed || state.positionMs > 0);
        if (recordPosition)
            store.setProgress(state.item, completed ? 0 : state.positionMs);
        progressTimer.start();
        if ((completed || final || state.status != PlaybackStatus::Playing ||
             historyTimer.hasExpired(historyIntervalMs)) &&
            history.key() == state.item.key() && store.contains("history", state.item)) {
            history.durationMs = state.durationMs;
            history.extra["positionMs"] = completed ? state.durationMs : state.positionMs;
            history.extra["playedMs"] = listenedMs + (listenTimer.isValid() ? listenTimer.elapsed() : 0);
            historyTimer.start();
            store.save("history", history);
            if (revision == playbackRevision && musicTrack(history))
                emit app.musicListeningRecorded(history);
        }
        if (revision == playbackRevision && recordPosition && !profile::editedTimeline(state.item.extra))
            emit PlaybackSources::forApp(app).progressRecorded(
                state.item, state.positionMs, state.durationMs, completed);
    }

    bool retire(bool completed = false) {
        const auto revision = ++playbackRevision;
        retiring = true;
        checkpoint(completed, true);
        if (revision != playbackRevision)
            return false;
        started = false;
        history = {};
        listenTimer.invalidate();
        listenedMs = 0;
        pendingResume = false;
        if (resolving != 0) {
            app.cancel(resolving);
            if (revision != playbackRevision)
                return false;
        }
        if (!source.url.isEmpty() || state.status != PlaybackStatus::Stopped) {
            emit app.stopRequested();
            if (revision != playbackRevision)
                return false;
        }
        source = {};
        state.status = PlaybackStatus::Stopped;
        state.item = {};
        state.positionMs = state.durationMs = state.bufferedMs = 0;
        state.hasVideo = state.seekable = state.casting = false;
        state.error.clear();
        retiring = false;
        return true;
    }

    void load(int target, qint64 ms = -1) {
        if (target < 0 || target >= queue.size() || closing)
            return;
        if (!retire() || target >= queue.size())
            return;
        const auto revision = playbackRevision;
        index = target;
        const auto item = queue.at(index);
        privatePlayback = !historyEnabled || privateQueue;
        start = qMax<qint64>(0, ms);
        if (ms < 0 && !privatePlayback && store.setting("resumePlayback", true).toBool() &&
            !item.live && !transient(item)) {
            const auto &resume = PlaybackSources::forApp(app).syncedPosition;
            const auto remote = resume && !profile::editedTimeline(item.extra) ? resume(item) : std::nullopt;
            if (revision != playbackRevision)
                return;
            start = remote ? *remote : store.progress(item);
            pendingResume = !remote && item.durationMs <= 0;
        }
        if (item.durationMs > 0 && start >= item.durationMs)
            start = 0;
        state.item = item;
        state.positionMs = start;
        state.durationMs = item.durationMs;
        state.status = PlaybackStatus::Loading;
        if (!transient(item) && !privatePlayback && !queueDirty && retainQueue) {
            const auto offset = index <= persistedPrefix ? 0 :
                std::count_if(queue.cbegin() + persistedPrefix, queue.cbegin() + index, transient);
            store.setSetting("queueIndex", index - int(offset));
            if (revision != playbackRevision)
                return;
        }
        const auto requestId = app.resolve(item, item.isAudio());
        resolving = requestId;
        emit app.queueChanged();
        if (resolving == requestId)
            emit app.stateChanged(state);
        if (revision == playbackRevision && !item.isAudio())
            app.navigate(Page::Player, item);
    }

    bool retryStream(const PlayerState &failed) {
        if (source.extra.value("noRetry").toBool() || !source.item.isPublic ||
            source.instanceId.isEmpty() || !source.retryable ||
            !source.retryable() || source.item.key() != failed.item.key())
            return false;
        auto previous = source.extra.value("failedInstances").toArray();
        if (previous.contains(source.instanceId))
            return false;
        previous.append(source.instanceId);
        auto item = source.item;
        item.extra["failedInstance"] = source.instanceId;
        item.extra["failedInstances"] = previous;
        start = item.live ? 0 : qMax<qint64>(failed.positionMs, 0);
        const auto revision = playbackRevision;
        retiring = true;
        emit app.stopRequested();
        if (revision != playbackRevision)
            return true;
        retiring = false;
        source = {};
        state = failed;
        state.status = PlaybackStatus::Loading;
        state.error.clear();
        state.seekable = false;
        resolving = app.resolve(item, item.isAudio());
        emit app.stateChanged(state);
        return true;
    }

    bool localCopy(Source &source) {
        auto &sources = PlaybackSources::forApp(app);
        if (sources.download) {
            const auto result = sources.download(source.item);
            if (result && result->extra.value("downloaded").toBool() &&
                result->key() == source.item.key() && readableLocalFile(result->url)) {
                source.item = *result;
                source.url = result->url;
                return true;
            }
        }
        if (source.item.kind != Kind::Song || !sources.localSong || !validator)
            return false;
        const auto local = sources.localSong(source.item);
        if (!local || !local->extra.value("libraryPath").toBool() ||
            !readableLocalFile(local->url) || !validator(*local))
            return false;
        source.url = local->url;
        source.extra["localTrack"] = local->toJson();
        return true;
    }

    bool playRelated() {
        if (privatePlayback || (source.item.kind != Kind::Video && source.item.kind != Kind::Song) ||
            !source.item.isPublic || restrictedPlaybackOrigin(source.item) ||
            source.item.url.isLocalFile() ||
            !store.setting("autoplayRecommendations", false).toBool())
            return false;
        const auto related = source.extra.value("recommendations").toArray();
        if (related.isEmpty())
            return false;
        QSet<QString> seen;
        for (const auto &entry : std::as_const(queue))
            seen.insert(entry.id);
        Items candidates;
        for (const auto &json : related) {
            auto candidate = MediaItem::fromJson(json.toObject());
            if (!candidate.isPublic || restrictedPlaybackOrigin(candidate) ||
                candidate.id.isEmpty() || seen.contains(candidate.id) ||
                (candidate.kind != Kind::Song && candidate.kind != Kind::Video) || candidate.live)
                continue;
            candidate.kind = source.item.kind;
            candidates.append(candidate);
            seen.insert(candidate.id);
        }
        const auto ranked = app.recommend(candidates, 1);
        if (ranked.isEmpty())
            return false;
        auto next = ranked.first();
        next.extra["source"] = "autoplay";
        queue.append(next);
        dirtyQueue(queue.size() - 1);
        if (shuffle)
            previous.append(index);
        load(int(queue.size()) - 1, 0);
        return true;
    }

    void shutdown() {
        if (closing)
            return;
        closing = true;
        persist();
        retire();
        const auto requests = pending;
        for (auto request : requests)
            app.cancel(request);
    }

    int successor() {
        const int count = int(queue.size());
        if (count == 0)
            return -1;
        if (!shuffle)
            return index + 1 < count ? index + 1 : repeat == Repeat::All ? 0 : -1;
        if (remaining.isEmpty()) {
            if (!previous.isEmpty() && repeat != Repeat::All)
                return -1;
            previous.clear();
            for (int i = 0; i < count; ++i)
                if (i != index)
                    remaining.append(i);
            std::shuffle(remaining.begin(), remaining.end(), *QRandomGenerator::global());
        }
        if (remaining.isEmpty())
            return repeat == Repeat::All ? index : -1;
        previous.append(index);
        return remaining.takeLast();
    }
};

App::App(Store &store, QObject *parent) : QObject(parent), d(std::make_unique<Impl>(*this, store)) {
    connect(&d->persistTimer, &QTimer::timeout, this, [this] { d->persist(); });
    connect(&store, &Store::profileAboutToChange, this, [this] { d->shutdown(); });
    connect(&store, &Store::profileChanged, this, [this] {
        d->closing = false;
        d->restore();
    });
    connect(&store, &Store::settingChanged, this, [this](const QString &key) {
        if (key == "musicHistoryRecordingPaused" && musicTrack(d->state.item) &&
            d->store.setting(key, false).toBool())
            d->privatePlayback = true;
        if (key == "incognito" || key == "rememberHistory")
            d->updatePrivacy();
        if ((key == "rememberSearch" || key == "recommendations" || key == "rememberHistory") &&
            !d->store.setting(key, true).toBool())
            clearProfileSignals(d->store, key == "rememberSearch");
        if (key == "shuffle") {
            const bool shuffle = d->store.setting(key, false).toBool();
            if (shuffle != d->shuffle) {
                d->shuffle = shuffle;
                d->remaining.clear();
                d->previous.clear();
                emit queueChanged();
            }
        }
        if (key == "repeatMode") {
            const auto repeat = static_cast<Repeat>(std::clamp(d->store.setting(key, 0).toInt(), 0, 2));
            if (repeat != d->repeat) {
                d->repeat = repeat;
                emit queueChanged();
            }
        }
        if ((key == "rememberHistory" || key == "rememberQueue") &&
            !d->store.setting(key, true).toBool()) {
            d->forgetQueue();
            d->store.clear(queueName);
        }
    });
    connect(&store, &Store::historyErased, this, [this](const QString &videoId) {
        if (videoId.isEmpty() || (d->state.item.kind == Kind::Video && d->state.item.id == videoId))
            d->privatePlayback = true;
    });
    connect(&store, &Store::musicHistoryErased, this, [this](const QString &trackId, qint64 playedAt) {
        if (d->queueDirty && std::any_of(d->queue.cbegin(), d->queue.cend(), [&](const MediaItem &item) {
                return musicTrack(item) && (trackId.isEmpty() || item.id == trackId);
            })) {
            d->privateQueue = true;
            d->forgetQueue();
        }
        if (!musicTrack(d->state.item) || (!trackId.isEmpty() && d->state.item.id != trackId))
            return;
        if (playedAt < 0 || QDateTime::fromString(d->history.extra.value("watchedAt").toString(),
                                                Qt::ISODateWithMs).toMSecsSinceEpoch() == playedAt)
            d->privatePlayback = true;
    });
    connect(&store, &Store::collectionChanged, this, [this](const QString &name) {
        if (name == queueName && !d->savingQueue) {
            d->persistedPrefix = 0;
            d->changedEnd = -1;
            if (!d->store.count(name)) {
                if (d->store.setting("rememberQueue", true).toBool())
                    d->privateQueue = !d->queue.isEmpty();
                d->forgetQueue();
            }
        }
        if ((name == "history" || name == "searchHistory") && !d->store.count(name))
            clearProfileSignals(d->store, name == "searchHistory");
        else if (name == "searchHistory")
            pruneMusicSearch(d->store);
        if (name == "history" && d->started && !d->store.contains(name, d->state.item))
            d->privatePlayback = true;
    });
    connect(this, &App::queryFinished, this, [this](quint64 id) { d->pending.remove(id); });
    connect(this, &App::imageReady, this, [this](quint64 id) { d->pending.remove(id); });
    connect(this, &App::resolved, this, [this](quint64 id, const Source &source) {
        d->pending.remove(id);
        if (id != d->resolving || d->closing || id == 0)
            return;
        d->resolving = 0;
        if (!source.error.isEmpty() || source.url.isEmpty()) {
            d->state.status = PlaybackStatus::Error;
            d->state.error = source.error.isEmpty() ? tr("No playable stream was found.") : source.error;
            const auto revision = d->playbackRevision;
            emit stateChanged(d->state);
            if (revision == d->playbackRevision)
                notice(d->state.error);
            return;
        }
        d->source = source;
        if (d->source.item.id.isEmpty() && d->source.item.url.isEmpty())
            d->source.item = d->state.item;
        if (d->state.item.extra.value("source") == "autoplay")
            d->source.item.extra["source"] = "autoplay";
        preservePlaylist(d->state.item, d->source.item);
        d->state.item = d->source.item;
        if (d->pendingResume && !d->privatePlayback && !d->state.item.live &&
            d->state.item.durationMs > 0) {
            const auto &resume = PlaybackSources::forApp(*this).syncedPosition;
            if (resume && !profile::editedTimeline(d->state.item.extra)) {
                const auto revision = d->playbackRevision;
                const auto position = resume(d->state.item);
                if (revision != d->playbackRevision)
                    return;
                if (position)
                    d->start = *position;
            }
            if (d->start >= d->state.item.durationMs)
                d->start = 0;
            d->state.positionMs = d->start;
        }
        d->pendingResume = false;
        if (d->index >= 0 && d->index < d->queue.size() &&
            d->queue.at(d->index).toJson() != d->source.item.toJson()) {
            if (d->retainQueue && (!d->queueDirty || d->index < d->persistedPrefix ||
                                   (d->changedEnd >= 0 && d->index >= d->changedEnd)) &&
                storedPlaybackItem(d->queue.at(d->index)).toJson() != storedPlaybackItem(d->source.item).toJson())
                d->dirtyQueue(d->index, d->index + 1);
            d->queue[d->index] = d->source.item;
        }
        emit playRequested(d->source, d->start);
    });
    if (auto *application = QCoreApplication::instance())
        connect(application, &QCoreApplication::aboutToQuit, this, [this] { d->shutdown(); });
    d->restore();
}

App::~App() {
    if (!d->closing) {
        d->persist();
        d->checkpoint(false, true);
    }
}

Store &App::store() const { return d->store; }
const PlayerState &App::state() const { return d->state; }
const Source &App::source() const { return d->source; }
const Items &App::queue() const { return d->queue; }
int App::currentIndex() const { return d->index; }
bool App::shuffled() const { return d->shuffle; }
Repeat App::repeat() const { return d->repeat; }

quint64 App::query(const Query &query) {
    const auto id = ++d->serial;
    d->pending.insert(id);
    QTimer::singleShot(0, this, [this, id, query] {
        if (d->pending.contains(id))
            emit queryRequested(id, query);
    });
    return id;
}

void App::setLocalValidator(std::function<bool(const MediaItem &)> validator) {
    d->validator = std::move(validator);
}

void App::replaceLocalFile(const QUrl &previous, const MediaItem &replacement,
                           const std::function<bool(const MediaItem &)> &matchesOriginal) {
    if (!previous.isLocalFile() || !replacement.url.isLocalFile() ||
        !replacement.extra.value("libraryPath").toBool() || replacement.extra.contains("cuePath") ||
        !replacement.isPlayable() || !d->validator || !d->validator(replacement))
        return;
    const auto matches = [&](const MediaItem &item) {
        return item.url == previous && item.extra.value("libraryPath").toBool() &&
               !item.extra.contains("cuePath") && (!matchesOriginal || matchesOriginal(item));
    };
    bool changed = false;
    bool active = false;
    for (int i = 0; i < d->queue.size(); ++i) {
        if (!matches(d->queue.at(i)))
            continue;
        const auto context = d->queue.at(i).extra;
        auto updated = replacement;
        for (const auto field : {"source", "playlistId", "playlistTitle", "playlistOccurrence"}) {
            if (context.contains(field))
                updated.extra.insert(field, context.value(field));
        }
        d->queue[i] = std::move(updated);
        d->persistedPrefix = qMin(d->persistedPrefix, qsizetype(i));
        changed = true;
        if (i == d->index)
            active = true;
    }
    if (active) {
        const auto current = d->queue.at(d->index);
        if (d->started && d->historyEnabled && !d->privatePlayback && matches(d->history)) {
            const auto metadata = d->history.extra;
            d->history = storedPlaybackItem(current);
            for (const auto field : {"watchedAt", "positionMs", "playedMs", "skipped", "musicPlays",
                                     "source", "playlistId", "playlistTitle", "playlistOccurrence"}) {
                if (metadata.contains(field))
                    d->history.extra.insert(field, metadata.value(field));
            }
        }
        if (d->resolving) {
            cancel(d->resolving);
            d->resolving = resolve(current, current.isAudio());
        } else if (d->source.url == previous) {
            d->source.item = current;
            d->source.url = replacement.url;
        }
        d->state.item = current;
        emit stateChanged(d->state);
    } else if (d->source.url == previous && d->source.item.kind == Kind::Song &&
               d->source.item.isPublic && d->source.item.key() == d->state.item.key() &&
               matches(MediaItem::fromJson(d->source.extra.value("localTrack").toObject()))) {
        d->source.url = replacement.url;
        d->source.extra["localTrack"] = replacement.toJson();
        emit stateChanged(d->state);
    }
    if (changed) {
        d->dirtyQueue(d->persistedPrefix);
        emit queueChanged();
    }
}

void App::setEpisodeResolver(std::function<std::optional<MediaItem>(const QString &)> resolver) {
    d->episodeResolver = std::move(resolver);
}

quint64 App::resolve(const MediaItem &item, bool audioOnly, bool download) {
    const auto id = ++d->serial;
    d->pending.insert(id);
    QTimer::singleShot(0, this, [this, id, item, audioOnly, download] {
        if (!d->pending.contains(id))
            return;
        Source source;
        source.item = item;
        if (item.extra.value("downloaded").toBool()) {
            const auto &lookup = PlaybackSources::forApp(*this).download;
            const auto saved = lookup ? lookup(item) : std::nullopt;
            if (saved && saved->key() == item.key() && saved->url == item.url &&
                saved->extra.value("downloaded").toBool() && readableLocalFile(saved->url)) {
                source.item = *saved;
                source.url = saved->url;
            } else {
                source.error = tr("The downloaded file moved, changed, or is unavailable.");
            }
        } else if (item.url.isLocalFile() || item.kind == Kind::LocalAudio || item.kind == Kind::LocalVideo) {
            const bool library = item.extra.value("libraryPath").toBool();
            if (localGrant(item) && readableLocalFile(item.url) &&
                (!library || (d->validator && d->validator(item))))
                source.url = item.url;
            else
                source.error = tr("The local file moved, changed, or is unavailable.");
        } else if (!download && d->localCopy(source)) {
            emit resolved(id, source);
            return;
        } else if (item.kind == Kind::Episode) {
            auto episode = d->episodeResolver ? d->episodeResolver(item.id) : std::optional<MediaItem>(item);
            if (episode)
                episode->url = publisherUrl(episode->url);
            if (episode && episode->kind == Kind::Episode && episode->id == item.id &&
                !episode->url.isEmpty()) {
                if (!download) {
                    emit resolveRequested(id, *episode, audioOnly, false);
                    return;
                }
                source.item = *episode;
                source.url = episode->url;
            } else {
                source.error = tr("The episode is no longer available from this feed.");
            }
        } else {
            emit resolveRequested(id, item, audioOnly, download);
            return;
        }
        emit resolved(id, source);
    });
    return id;
}

quint64 App::image(const MediaItem &item, const QSize &size) {
    const auto id = ++d->serial;
    d->pending.insert(id);
    QTimer::singleShot(0, this, [this, id, item, size] {
        if (!d->pending.contains(id))
            return;
        if (item.extra.value("libraryPath").toBool())
            emit localImageRequested(id, item, size);
        else if (item.thumbnail.isEmpty())
            emit imageReady(id, {});
        else
            emit imageRequested(id, item, size);
    });
    return id;
}

void App::cancel(quint64 id) {
    if (!d->pending.remove(id))
        return;
    if (d->resolving == id)
        d->resolving = 0;
    emit cancelRequested(id);
}

void App::open(const QUrl &url) { emit openRequested(url); }
void App::navigate(Page page, const MediaItem &item) { emit navigationRequested(page, item); }
void App::notice(const QString &text) { emit notification(text); }

void App::play(const MediaItem &item, qint64 startMs) {
    if (!item.isPlayable()) {
        navigate(Page::Details, item);
        return;
    }
    resumeQueue({item}, 0, startMs);
}

void App::playQueue(const Items &items, int index) {
    resumeQueue(items, index, -1);
}

bool App::canSaveQueue() const {
    return d->historyEnabled && !d->privateQueue && !d->queue.isEmpty() &&
           std::none_of(d->queue.cbegin(), d->queue.cend(), transient);
}

void App::resumeQueue(const Items &items, int index, qint64 startMs) {
    if (items.isEmpty() || index < 0 || index >= items.size())
        return;
    if (!std::all_of(items.cbegin(), items.cend(), [](const auto &item) { return item.isPlayable(); })) {
        notice(tr("The queue contains an item that cannot be played."));
        return;
    }
    if (d->queue.constData() == items.constData())
        d->queue.detach();
    else
        d->queue = items;
    d->resetQueuePrivacy();
    d->index = index;
    d->markQueueEdited(0);
    d->load(index, startMs);
}

void App::enqueue(const MediaItem &item, bool next) { enqueue(Items{item}, next); }

void App::enqueue(const Items &items, bool next) {
    if (items.isEmpty())
        return;
    Items added;
    added.reserve(items.size());
    for (const auto &item : items)
        if (item.isPlayable())
            added.append(item);
    if (added.isEmpty())
        return;
    if (d->queue.isEmpty())
        d->resetQueuePrivacy();
    const auto offset = next ? d->index + 1 : d->queue.size();
    if (offset < d->queue.size()) {
        auto trailing = d->queue.mid(offset);
        d->queue.resize(offset);
        d->queue.append(added);
        d->queue.append(trailing);
    } else {
        d->queue.append(added);
    }
    if (d->index < 0)
        d->index = 0;
    d->altered(offset);
}

void App::removeAt(int index) {
    if (index < 0 || index >= d->queue.size())
        return;
    if (d->queue.size() == 1) {
        clearQueue();
        return;
    }
    const bool current = d->index == index;
    const bool active = d->state.status == PlaybackStatus::Playing ||
                        d->state.status == PlaybackStatus::Loading;
    d->queue.removeAt(index);
    d->persistedPrefix = qMin(d->persistedPrefix, qsizetype(index));
    if (index < d->index || d->index == d->queue.size())
        --d->index;
    if (current && active) {
        d->markQueueEdited(index);
        return d->load(d->index);
    }
    if (current) {
        if (!d->retire())
            return;
        d->state.item = d->queue.at(d->index);
        d->state.durationMs = d->state.item.durationMs;
        emit stateChanged(d->state);
    }
    d->altered(index);
}

bool App::editQueue(const Items &items, int currentIndex) {
    if (d->index < 0 || d->index >= d->queue.size() || currentIndex < 0 || currentIndex >= items.size() ||
        store().setting("queueLocked", false).toBool() ||
        items.at(currentIndex).toJson() != d->queue.at(d->index).toJson() ||
        !std::all_of(items.cbegin(), items.cend(), [](const auto &item) { return item.isPlayable(); }))
        return false;
    d->queue = items;
    d->index = currentIndex;
    d->altered();
    return true;
}

void App::move(int from, int to) {
    if (from < 0 || from >= d->queue.size() || to < 0 || to >= d->queue.size() || from == to)
        return;
    d->queue.move(from, to);
    if (d->index == from)
        d->index = to;
    else if (from < d->index && to >= d->index)
        --d->index;
    else if (from > d->index && to <= d->index)
        ++d->index;
    d->altered(qMin(from, to), qMax(from, to) + 1);
}

void App::playIndex(int index) {
    if (index < 0 || index >= d->queue.size())
        return;
    d->remaining.clear();
    d->previous.clear();
    d->load(index);
}

void App::clearQueue() {
    if (!d->retire())
        return;
    d->queue.clear();
    d->resetQueuePrivacy();
    d->index = -1;
    d->altered();
    emit stateChanged(d->state);
}

void App::stop() {
    if (!d->retire())
        return;
    if (d->index >= 0 && d->index < d->queue.size()) {
        d->state.item = d->queue.at(d->index);
        d->state.durationMs = d->state.item.durationMs;
    }
    emit stateChanged(d->state);
}

bool App::canGoNext() const {
    if (d->queue.isEmpty())
        return false;
    if (d->repeat == Repeat::All)
        return true;
    if (!d->shuffle)
        return d->index + 1 < d->queue.size();
    return !d->remaining.isEmpty() || (d->previous.isEmpty() && d->queue.size() > 1);
}

bool App::canGoPrevious() const {
    return !d->previous.isEmpty() || d->state.seekable || d->index > 0 ||
           (!d->queue.isEmpty() && d->repeat == Repeat::All);
}

void App::next() {
    const int target = d->successor();
    if (target >= 0) {
        if (d->started && d->state.item.key() != d->queue.at(target).key())
            d->history.extra["skipped"] = true;
        d->load(target);
    }
}

void App::previous() {
    if (d->shuffle && !d->previous.isEmpty()) {
        d->remaining.append(d->index);
        d->load(d->previous.takeLast());
    } else if (d->state.seekable && d->state.positionMs >= restartThresholdMs) {
        emit seekRequested(0);
    } else if (d->index > 0) {
        d->load(d->index - 1);
    } else if (!d->queue.isEmpty() && d->repeat == Repeat::All) {
        d->load(int(d->queue.size() - 1));
    } else if (d->state.seekable) {
        emit seekRequested(0);
    }
}

void App::setRepeat(Repeat mode) {
    if (d->repeat == mode)
        return;
    d->repeat = mode;
    store().setSetting("repeatMode", static_cast<int>(mode));
    emit queueChanged();
}

void App::setShuffle(bool enabled) {
    if (d->shuffle == enabled)
        return;
    d->shuffle = enabled;
    d->remaining.clear();
    d->previous.clear();
    store().setSetting("shuffle", enabled);
    emit queueChanged();
}

void App::toggle() {
    if (d->state.status == PlaybackStatus::Loading) {
        stop();
        return;
    }
    if (d->state.status == PlaybackStatus::Playing || d->state.status == PlaybackStatus::Paused)
        emit pauseRequested(d->state.status == PlaybackStatus::Playing);
    else if (d->index >= 0)
        d->load(d->index);
}

void App::updateState(const PlayerState &current) {
    if (d->retiring || d->closing)
        return;
    if (d->resolving && current.status == PlaybackStatus::Stopped)
        return;
    const auto revision = d->playbackRevision;
    const auto old = d->state.status;
    if (old == PlaybackStatus::Playing && current.status != PlaybackStatus::Playing &&
        d->listenTimer.isValid()) {
        d->listenedMs += d->listenTimer.elapsed();
        d->listenTimer.invalidate();
    }
    if (current.status == PlaybackStatus::Playing && old != PlaybackStatus::Playing)
        d->listenTimer.start();
    if (current.status == PlaybackStatus::Error && old != PlaybackStatus::Error &&
        d->retryStream(current))
        return;
    d->state = current;
    if (current.status == PlaybackStatus::Playing && !d->started) {
        if (musicTrack(current.item) && store().setting("musicHistoryRecordingPaused", false).toBool())
            d->privatePlayback = true;
        d->started = true;
        d->progressTimer.start();
        d->historyTimer.start();
        if (d->historyEnabled && !d->privatePlayback && !transient(current.item)) {
            d->history = storedPlaybackItem(current.item);
            d->history.extra["watchedAt"] = QDateTime::currentDateTimeUtc().toString(Qt::ISODateWithMs);
            d->history.extra["positionMs"] = current.positionMs;
            d->history.extra["playedMs"] = 0;
            store().save("history", d->history);
            if (revision == d->playbackRevision && musicTrack(current.item))
                emit musicListeningRecorded(d->history);
        }
    }
    if (revision != d->playbackRevision)
        return;
    if (d->started && ((old != current.status && current.status != PlaybackStatus::Playing) ||
                       d->progressTimer.hasExpired(progressIntervalMs)))
        d->checkpoint();
    if (revision != d->playbackRevision)
        return;
    if (current.status == PlaybackStatus::Error)
        d->started = false;
    emit stateChanged(d->state);
    if (revision == d->playbackRevision && old != current.status &&
        current.status == PlaybackStatus::Error && !current.error.isEmpty())
        notice(current.error);
}

void App::finished() {
    finished(true);
}

void App::finished(bool advance) {
    if (d->retiring || d->closing || d->resolving || !d->started)
        return;
    const auto revision = d->playbackRevision;
    d->checkpoint(true);
    if (revision != d->playbackRevision)
        return;
    d->started = false;
    d->listenTimer.invalidate();
    d->listenedMs = 0;
    if (!advance)
        return;
    if (store().setting("autoplayNext", true).toBool()) {
        if (d->repeat == Repeat::One) {
            d->load(d->index, 0);
            return;
        }
        const int target = d->successor();
        if (target >= 0) {
            d->load(target);
            return;
        }
        if (d->playRelated())
            return;
    }
    d->state.status = PlaybackStatus::Stopped;
    d->state.positionMs = d->state.durationMs;
    d->state.hasVideo = d->state.seekable = d->state.casting = false;
    d->source = {};
    emit stateChanged(d->state);
}

RecommendationOptions profileOptions(const Store &store, bool music) {
    RecommendationOptions options;
    options.learningEnabled = !store.setting("incognito", false).toBool() &&
                              store.setting("rememberHistory", true).toBool() &&
                              store.setting("recommendations", true).toBool();
    applyRecommendationPreferences(store, music, options);
    options.videoLanguage = store.setting("network/language", "en").toString();
    options.hideShorts = store.setting("hideShorts", false).toBool();
    options.hideLive = store.setting("hideLive", false).toBool();
    options.blockedTopics = store.setting("blockedTopics").toStringList();
    if (music) {
        const auto variety = store.setting("musicVariety").toString();
        if (variety == "familiar")
            options.musicVariety = MusicVariety::Familiar;
        else if (variety == "newArtists")
            options.musicVariety = MusicVariety::Discovery;
        const auto surface = store.setting("musicSurface").toString();
        static const QMap<QString, MusicSurface> surfaces{
            {"quickPicks", MusicSurface::QuickPicks}, {"heavyRotation", MusicSurface::HeavyRotation},
            {"radio", MusicSurface::Radio}, {"similar", MusicSurface::Similar},
            {"discover", MusicSurface::Discover}, {"dailyDiscover", MusicSurface::DailyDiscover}};
        options.musicSurface = surfaces.value(surface, MusicSurface::Balanced);
    }
    for (const auto &item : store.items("hidden"))
        options.hiddenIds.insert(item.id);
    for (const auto &item : store.items("blockedChannels"))
        options.blockedCreators.insert(item.id);
    return options;
}

bool App::canSupplyRelated() const {
    const auto &active = d->source;
    const auto status = d->state.status;
    return d->started && !d->closing && !d->retiring && !d->resolving && !d->privatePlayback &&
           !d->privateQueue && (status == PlaybackStatus::Playing || status == PlaybackStatus::Paused) &&
           active.lease && !active.url.isLocalFile() && !active.instanceId.isEmpty() &&
           !active.extra.contains("recommendations") && d->state.item.id == active.item.id &&
           publicRelatedVideo(active.item, active.instanceId) &&
           publicRelatedVideo(d->state.item, active.instanceId) && !store().profileId().isEmpty() &&
           !store().setting("incognito", false).toBool() &&
           QJsonValue::fromVariant(store().setting("rememberHistory", true)).toBool() &&
           QJsonValue::fromVariant(store().setting("recommendations", true)).toBool() &&
           QJsonValue::fromVariant(store().setting("showRelated", true)).toBool();
}

void App::supplyRelated(const Source &source, const Items &items) {
    auto &active = d->source;
    if (items.isEmpty() || source.lease != active.lease || source.url != active.url ||
        source.instanceId != active.instanceId || source.item.id != active.item.id ||
        !publicRelatedVideo(source.item, active.instanceId) || !canSupplyRelated())
        return;
    QSet<QString> seen{active.item.id};
    QJsonArray related;
    for (const auto &item : items) {
        if (!publicRelatedVideo(item, active.instanceId) || seen.contains(item.id))
            continue;
        seen.insert(item.id);
        related.append(item.toJson());
    }
    if (related.isEmpty())
        return;
    active.extra.insert("recommendations", related);
    emit relatedChanged();
}

Items App::recommend(const Items &candidates, int limit) const {
    const bool music = !candidates.isEmpty() && candidates.first().isAudio();
    return catalogRecommendations(*this, discoveryFilter(*this, music)(candidates), music, limit);
}

Items catalogRecommendations(const App &app, const Items &candidates, bool music, int limit) {
    const auto &store = app.store();
    auto options = profileOptions(store, music);
    if (!music && options.learningEnabled && store.setting("discoverySubscriptions", false).toBool())
        options.hideSubscribedVideos = false;
    loadProfileSignals(store, music, options);
    const auto interests = store.setting(music ? "musicInterests" : "interests").toStringList();
    const auto visible = discoveryFilter(app, music);
    return rankRecommendations(candidates,
                               options.learningEnabled ? visible(store.discoveryItems("history", music)) : Items{},
                               options.learningEnabled ? visible(store.discoveryItems("favorites", music)) : Items{},
                               visible(store.items("subscriptions")), interests, limit, options);
}

}
