#include "prefetch.h"
#include "performance.h"
#include "upcoming_track.h"

#include <QFile>
#include <QScopeGuard>
#include <QtConcurrentRun>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>

namespace videre {
namespace {

qint64 prepareOpening(const QString &path, const std::shared_ptr<std::atomic_bool> &cancelled) {
    constexpr qint64 openingBytes = 256 * 1024;
    if (*cancelled)
        return 0;
    const int fd = ::open(QFile::encodeName(path).constData(),
                          O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW);
    if (fd < 0)
        return 0;
    const auto close = qScopeGuard([fd] { ::close(fd); });
    struct stat file;
    if (::fstat(fd, &file) != 0 || !S_ISREG(file.st_mode) || file.st_size <= 0 || *cancelled)
        return 0;
    const auto bytes = qMin<qint64>(file.st_size, openingBytes);
    return ::posix_fadvise(fd, 0, bytes, POSIX_FADV_WILLNEED) == 0 ? bytes : -1;
}

bool localSong(const MediaItem &item) {
    return !item.live && item.url.isLocalFile() && item.url.authority().isEmpty() &&
           (item.kind == Kind::LocalAudio || item.kind == Kind::Song) &&
           (item.extra["libraryPath"].toBool() || item.extra["downloaded"].toBool());
}

}

LocalPrefetch::LocalPrefetch(App &app) : app_(app) {
    connect(&app, &App::stateChanged, this, [this](const PlayerState &state) {
        const bool playing = state.status == PlaybackStatus::Playing && !state.casting;
        if (playing != playing_) {
            playing_ = playing;
            refresh();
        }
        if (state.status == PlaybackStatus::Stopped || state.status == PlaybackStatus::Error)
            prepared_.clear();
    });
    connect(&app, &App::queueChanged, this, &LocalPrefetch::refresh);
    connect(&app, &App::stopRequested, this, [this] {
        playing_ = false;
        cancel();
    });
    connect(&app, &App::resolved, this, &LocalPrefetch::resolved);
    connect(&app.store(), &Store::profileAboutToChange, this, [this] {
        cancel();
        prepared_.clear();
    });
    connect(&app.store(), &Store::profileChanged, this, &LocalPrefetch::settings);
    connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
        if (key == "playbackPerformance" || key == "incognito" || key == "rememberHistory" ||
            key == "musicHistoryRecordingPaused" || key == "autoplayNext")
            settings();
    });
    connect(&worker_, &QFutureWatcher<qint64>::finished, this, [this] {
        const bool current = !*cancelled_;
        cancelled_.reset();
        if (current) {
            const auto bytes = worker_.result();
            if (bytes > 0) {
                prepared_.insert(pending_, pendingRevision_);
                emit requested(pending_, bytes);
            } else if (bytes < 0 && !reportedFailure_) {
                reportedFailure_ = true;
                app_.notice(tr("This filesystem does not support preparing local songs ahead."));
            }
        }
        next();
    });
    settings();
}

LocalPrefetch::~LocalPrefetch() {
    cancel();
}

void LocalPrefetch::settings() {
    const auto &store = app_.store();
    const bool allowed = store.setting("autoplayNext", true).toBool() &&
                         !store.setting("incognito", false).toBool() &&
                         !store.setting("musicHistoryRecordingPaused", false).toBool();
    limit_ = allowed ? PlaybackPreferences::read(store).localPrefetch : 0;
    reportedFailure_ = false;
    refresh();
}

void LocalPrefetch::cancel() {
    if (request_)
        app_.cancel(std::exchange(request_, 0));
    if (cancelled_)
        *cancelled_ = true;
    upcoming_.clear();
}

void LocalPrefetch::refresh() {
    cancel();
    if (!limit_ || !upcomingTrack(app_)) {
        prepared_.clear();
        return;
    }
    const auto &queue = app_.queue();
    const int index = app_.currentIndex();
    if (!playing_ || !localSong(app_.state().item) || index < 0 || index >= queue.size() ||
        queue.at(index).key() != app_.state().item.key() || !app_.canSaveQueue())
        return;
    QHash<QUrl, LocalRevision> retained;
    for (int distance = 1; distance <= limit_; ++distance) {
        const auto *item = upcomingTrack(app_, distance);
        if (!item)
            break;
        if (!localSong(*item))
            continue;
        const auto revision = localRevision(*item);
        const auto old = prepared_.constFind(item->url);
        if (old != prepared_.cend() && old.value() == revision)
            retained.insert(item->url, revision);
        else
            upcoming_.append(*item);
    }
    prepared_ = std::move(retained);
    next();
}

void LocalPrefetch::next() {
    if (request_ || cancelled_)
        return;
    while (!upcoming_.isEmpty() && prepared_.contains(upcoming_.first().url))
        upcoming_.removeFirst();
    if (!upcoming_.isEmpty())
        request_ = app_.resolve(upcoming_.first(), true);
}

void LocalPrefetch::resolved(quint64 id, const Source &source) {
    if (!id || id != request_)
        return;
    request_ = 0;
    const auto item = upcoming_.takeFirst();
    if (!source.error.isEmpty() || source.url != item.url || item.key() != source.item.key() ||
        !localSong(source.item) || localRevision(item) != localRevision(source.item))
        return next();
    pending_ = item.url;
    pendingRevision_ = localRevision(item);
    cancelled_ = std::make_shared<std::atomic_bool>(false);
    worker_.setFuture(QtConcurrent::run(prepareOpening, pending_.toLocalFile(), cancelled_));
}

}
