#include "paired_video.h"
#include "core/seek_step.h"
#include "core/sources.h"
#include "engine.h"
#include "performance.h"
#include "video_surface.h"

#include <QHideEvent>
#include <QMenu>
#include <QPointer>
#include <QVBoxLayout>
#include <cmath>

namespace videre {

namespace {
constexpr qint64 maxOffsetMs = 24 * 60 * 60 * 1000;
constexpr qint64 driftToleranceMs = 70;
constexpr qint64 hardCorrectionMs = 3000;
constexpr qint64 hardCorrectionIntervalMs = 12000;
constexpr double adjustmentWindowMs = 2000;
constexpr double maxRateAdjustment = 0.15;

bool validPair(const Source &video) {
    const auto &url = video.url;
    if (!video.lease || !video.error.isEmpty() || !url.isLocalFile() || !url.authority().isEmpty() ||
        url.hasQuery() || url.hasFragment())
        return false;
    const auto path = url.toLocalFile();
    const auto descriptor = path.section('/', -1);
    bool ok = false;
    const int fd = descriptor.toInt(&ok);
    return ok && fd >= 0 && path == "/proc/self/fd/" + QString::number(fd);
}
}

PairedVideo::PairedVideo(App &app, QWidget *parent)
    : QWidget(parent), app_(app), sources_(PlaybackSources::forApp(app)),
      surface_(new VideoSurface(this)) {
    setObjectName("pairedVideo");
    surface_->setObjectName("pairedVideoSurface");
    auto *layout = new QVBoxLayout(this);
    layout->setContentsMargins(0, 0, 0, 0);
    layout->addWidget(surface_);
    start_.setSingleShot(true);
    start_.setTimerType(Qt::PreciseTimer);
    connect(&start_, &QTimer::timeout, this, [this] { synchronize(); });
    connect(&app_, &App::stateChanged, this, &PairedVideo::observe);
    connect(&app_, &App::playRequested, this, &PairedVideo::stop);
    connect(&app_, &App::stopRequested, this, &PairedVideo::stop);
    connect(&app_.store(), &Store::profileAboutToChange, this, &PairedVideo::stop);
    connect(&sources_, &PlaybackSources::localVideoChanged, this, &PairedVideo::stop);
    connect(&app_, &App::seekRequested, this, [this](qint64 position) {
        const auto &song = app_.state();
        if (!showing() || !song.seekable || song.durationMs <= 0)
            return;
        songMs_ = qBound<qint64>(0, position, song.durationMs);
        songSample_.start();
        synchronize(true);
    });
    connect(surface_, &VideoSurface::clicked, &app_, &App::toggle);
    connect(surface_, &VideoSurface::seekPreviewChanged, this, &PairedVideo::seekPreviewChanged);
    connect(surface_, &VideoSurface::seekStepRequested, this, [this](bool forward) { seekStep(app_, forward); });
    connect(surface_, &VideoSurface::seekRequested, this,
            [this](qint64 delta) { emit app_.seekRequested(app_.state().positionMs + delta); });
    connect(surface_, &VideoSurface::volumeRequested, this, [this](int delta) {
        const auto &s = app_.state();
        emit app_.volumeRequested(qBound(0., (s.muted ? 0 : s.volume) + delta / 100., 1.));
    });
    connect(&app_, &App::windowRequested, this, [this](const QString &action) {
        if (showing() && action == "pip")
            surface_->togglePictureInPicture();
        if (action == "queue" && surface_->isFullscreen())
            surface_->exitDetached();
    });
}

PairedVideo::~PairedVideo() = default;

std::optional<MediaItem> PairedVideo::recording() const {
    const auto &source = app_.source();
    const auto &state = app_.state();
    if (!sources_.localVideo || state.casting || state.hasVideo || !source.url.isLocalFile() ||
        source.item.key() != state.item.key() ||
        (state.status != PlaybackStatus::Playing && state.status != PlaybackStatus::Paused))
        return {};
    const auto local = source.extra.value("localTrack").toObject();
    auto track = local.isEmpty() ? source.item : MediaItem::fromJson(local);
    if (track.kind != Kind::LocalAudio || track.id.isEmpty() || !track.extra["libraryPath"].toBool() ||
        track.url != source.url)
        return {};
    return track;
}

void PairedVideo::addToMenu(QMenu *menu) {
    if (!recording())
        return;
    auto *toggle = menu->addAction(showing() ? tr("Show cover art") : tr("Show local video"), this,
                                   [this] { showing() ? stop() : open(); });
    toggle->setObjectName("toggleLocalVideo");
    auto *edit = menu->addAction(tr("Pair or edit local video…"), this,
                                 [this] { emit app_.windowRequested("local-video-pair"); });
    edit->setObjectName("pairLocalVideo");
    if (showing()) {
        menu->addAction(tr("Picture in picture"), surface_, &VideoSurface::togglePictureInPicture);
        menu->addAction(tr("Fullscreen video"), surface_, &VideoSurface::toggleFullscreen);
    }
}

void PairedVideo::open() {
    const auto track = recording();
    if (!track)
        return;
    auto video = sources_.localVideo(*track);
    if (!video)
        return;
    if (!validPair(*video))
        return unavailable();
    const auto offset = video->extra.value("offsetMs").toInteger(maxOffsetMs + 1);
    if (offset < -maxOffsetMs || offset > maxOffsetMs)
        return unavailable();

    if (parentWidget() && !parentWidget()->isVisible())
        app_.navigate(Page::Player, app_.state().item);
    video_ = std::move(*video);
    offset_ = offset;
    duration_ = video_.item.durationMs;
    const auto &song = app_.state();
    songMs_ = song.positionMs;
    songRate_ = song.rate;
    running_ = song.status == PlaybackStatus::Playing;
    songSample_.start();
    surface_->setPlaying(running_);
    surface_->setVolumeLevel(song.muted ? 0. : song.volume);
    surface_->setGestureContext(song.seekable && song.durationMs > 0, false, song.positionMs, song.durationMs);
    videoRate_ = 1;
    playing_ = ready_ = seekPending_ = false;
    frameSample_.invalidate();
    lastCorrection_.invalidate();
    engine_ = std::make_unique<Engine>(surface_, this);
    auto *engine = engine_.get();
    engine->setResources(PlaybackPreferences::read(app_.store()).resources);
    const auto failed = [this, active = QPointer<Engine>(engine)] {
        if (active && active == engine_.get())
            unavailable();
    };
    connect(engine, &Engine::error, this, failed, Qt::QueuedConnection);
    connect(surface_, &VideoSurface::renderingFailed, engine, [this, failed] {
        QTimer::singleShot(0, this, failed);
    });
    connect(engine, &Engine::playingChanged, this, [this](bool playing) {
        playing_ = playing;
        if (playing)
            frameSample_.start();
    });
    connect(engine, &Engine::positionChanged, this, [this](qint64 position) {
        frameMs_ = position;
        frameSample_.start();
    });
    connect(engine, &Engine::durationChanged, this, [this](qint64 duration) {
        if (duration > 0)
            duration_ = duration;
    });
    connect(engine, &Engine::fileLoaded, this, [this] {
        ready_ = true;
        synchronize(seekPending_);
        seekPending_ = false;
    });
    emit showingChanged(true);
    if (engine_.get() != engine)
        return;
    if (!isVisible())
        return stop();
    frameMs_ = bounded(target());
    engine->openVideoOnly(video_.url, frameMs_);
}

void PairedVideo::unavailable() {
    stop();
    app_.notice(tr("Local video unavailable. Choose a video for this song."));
}

void PairedVideo::stop() {
    if (!showing())
        return;
    start_.stop();
    surface_->cancelGestures();
    surface_->exitDetached();
    engine_.reset();
    video_ = {};
    emit showingChanged(false);
}

void PairedVideo::hideEvent(QHideEvent *event) {
    stop();
    QWidget::hideEvent(event);
}

void PairedVideo::observe(const PlayerState &state) {
    if (!showing())
        return;
    if (state.casting || state.hasVideo || state.status == PlaybackStatus::Stopped ||
        state.status == PlaybackStatus::Error)
        return stop();
    surface_->setVolumeLevel(state.muted ? 0. : state.volume);
    surface_->setGestureContext(state.seekable && state.durationMs > 0, false, state.positionMs, state.durationMs);
    const bool running = state.status == PlaybackStatus::Playing;
    if (songMs_ == state.positionMs && running_ == running && songRate_ == state.rate)
        return;
    songMs_ = state.positionMs;
    running_ = running;
    songRate_ = state.rate;
    songSample_.start();
    surface_->setPlaying(running);
    synchronize();
}

qint64 PairedVideo::target() const {
    return songMs_ + offset_ + (running_ ? qRound64(songSample_.elapsed() * songRate_) : 0);
}

qint64 PairedVideo::bounded(qint64 position) const {
    return duration_ > 0 ? qBound<qint64>(0, position, duration_ - 1) : qMax<qint64>(0, position);
}

void PairedVideo::synchronize(bool seek) {
    if (!showing())
        return;
    if (!ready_) {
        seekPending_ |= seek;
        return;
    }
    start_.stop();
    const auto position = target();
    const bool play = running_ && position >= 0 && (duration_ <= 0 || position < duration_);
    if (running_ && position < 0)
        start_.start(int(std::ceil(-position / songRate_)));
    const auto frame = frameMs_ + (playing_ && frameSample_.isValid()
                                       ? qRound64(frameSample_.elapsed() * videoRate_)
                                       : 0);
    const auto drift = bounded(position) - frame;
    double adjustment = 0;
    if (seek || (!play && qAbs(drift) >= driftToleranceMs) ||
        (qAbs(drift) >= hardCorrectionMs &&
         (!lastCorrection_.isValid() || lastCorrection_.elapsed() >= hardCorrectionIntervalMs))) {
        frameMs_ = bounded(position);
        frameSample_.start();
        lastCorrection_.start();
        engine_->seek(frameMs_);
    } else if (play && qAbs(drift) >= driftToleranceMs) {
        adjustment = qBound(-maxRateAdjustment, drift / adjustmentWindowMs, maxRateAdjustment);
    }
    const auto speed = qBound(0.1, songRate_ * (1 + adjustment), 8.);
    if (!qFuzzyCompare(videoRate_, speed)) {
        videoRate_ = speed;
        engine_->setSpeed(speed);
    }
    if (playing_ != play) {
        playing_ = play;
        if (play) {
            frameSample_.start();
            engine_->play();
        } else {
            engine_->pause();
        }
    }
}

}
