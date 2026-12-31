#pragma once

#include "engine.h"
#include "sound_panel.h"

#include <QElapsedTimer>
#include <QPointer>
#include <QScopedValueRollback>
#include <QTimer>
#include <utility>

namespace videre {

struct IncomingSong {
    std::unique_ptr<Engine> engine;
    qint64 position = 0;
    qint64 duration = 0;
    bool seekable = false;
    bool sameEngine = false;
};

class Crossfade final : public QObject {
public:
    explicit Crossfade(App &app) : app_(app) {
        deadline_.setTimerType(Qt::PreciseTimer);
        deadline_.setSingleShot(true);
        connect(&deadline_, &QTimer::timeout, this, &Crossfade::start);
        connect(&app_, &App::resolved, this, &Crossfade::prepare);
        connect(&app_, &App::queueChanged, this, [this] {
            if (!advancing_ && (albumEngine_ || failed_ || (attempted_ && (!sound_ || !stillNext()))))
                cancel();
        });
        connect(&app_.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "autoplayNext" || (key == "playbackPerformance" && albumEngine_))
                cancel();
        });
    }

    ~Crossfade() override { cancel(); }

    void update(const PlayerState &state, SoundPanel &sound, VideoSurface *surface, Engine &current) {
        if (albumEngine_ || started_ || failed_ || (attempted_ && !sound_) ||
            state.status != PlaybackStatus::Playing || state.casting)
            return;
        const int fadeMs = sound.crossfadeMs();
        const auto left = state.durationMs - state.positionMs;
        if (left <= 0 || (fadeMs > 0 && (left > 2 * fadeMs || state.durationMs < 2 * fadeMs)))
            return;
        if (!attempted_) {
            attempted_ = true;
            const auto index = app_.currentIndex() + 1;
            if (index <= 0 || index >= app_.queue().size())
                return;
            const auto &next = app_.queue().at(index);
            if (fadeMs == 0 && (state.item.kind != Kind::LocalAudio ||
                                !state.item.url.isLocalFile() || !sound.gaplessFor(next)))
                return;
            item_ = next;
            if (!stillNext() || !item_.url.isLocalFile() || item_.kind != Kind::LocalAudio ||
                item_.durationMs < 2 * fadeMs || !app_.store().setting("autoplayNext", true).toBool() ||
                app_.store().progress(item_) > 0)
                return;
            surface_ = surface;
            sound_ = &sound;
            if (fadeMs == 0)
                albumEngine_ = &current;
            request_ = app_.resolve(item_, true);
        }
        if (!fadeMs)
            return;
        remainingMs_ = left;
        positionTime_.start();
        schedule();
    }

    void refreshSound() {
        if (!sound_) {
            attempted_ = false;
            return;
        }
        if (albumEngine_) {
            if (!sound_->gaplessFor(item_))
                cancel();
            return;
        }
        if (!sound_->crossfadeMs()) {
            cancel();
            return;
        }
        if (next_.engine)
            sound_->configureNext(*next_.engine, item_);
        schedule();
    }

    void setVolume(int percent) {
        volume_ = percent;
        if (next_.engine)
            next_.engine->setVolume(percent);
    }

    void setSpeed(double rate) {
        if (next_.engine) {
            next_.engine->setSpeed(rate);
            deadline_.stop();
        }
    }

    void pause(bool paused) {
        if (paused && albumEngine_)
            cancel();
        deadline_.stop();
        if (started_ && next_.engine) {
            if (paused)
                next_.engine->pause();
            else
                next_.engine->play();
        }
    }

    void cancel() {
        deadline_.stop();
        if (request_)
            app_.cancel(std::exchange(request_, 0));
        auto *album = albumEngine_.data();
        albumEngine_.clear();
        if (album && ready_)
            album->cancelNextAudio();
        if (next_.engine) {
            next_.engine->disconnect(this);
            next_.engine->stop();
            Engine::retireAudio(std::move(next_.engine));
        }
        next_ = {};
        item_ = {};
        sound_ = nullptr;
        ready_ = started_ = failed_ = attempted_ = false;
    }

    [[nodiscard]] bool stop() {
        if (!advancing_)
            cancel();
        return queuedAlbum();
    }

    void advance() {
        if ((!started_ && !queuedAlbum()) || failed_ || !stillNext())
            cancel();
        QScopedValueRollback<bool> advancing(advancing_, true);
        app_.finished();
        if (app_.state().status != PlaybackStatus::Loading || !matches(app_.state().item))
            cancel();
    }

    IncomingSong take(const Source &source, qint64 position) {
        IncomingSong result;
        if (!failed_ && position == 0 && source.url == item_.url && matches(source.item)) {
            if (queuedAlbum() && sound_->gaplessFor(source.item)) {
                albumEngine_.clear();
                result.sameEngine = true;
            } else if (started_ && next_.engine) {
                next_.engine->disconnect(this);
                result = std::move(next_);
            }
        }
        cancel();
        return result;
    }

private:
    bool queuedAlbum() const { return albumEngine_ && ready_; }

    bool matches(const MediaItem &next) const {
        return next.url == item_.url && item_.key() == next.key() &&
               item_.extra.value("revision") == next.extra.value("revision");
    }

    bool stillNext() const {
        const auto index = app_.currentIndex() + 1;
        if (index <= 0 || index >= app_.queue().size() || app_.shuffled() ||
            app_.repeat() == Repeat::One)
            return false;
        return matches(app_.queue().at(index));
    }

    void prepare(quint64 id, const Source &source) {
        if (!request_ || id != request_)
            return;
        request_ = 0;
        if (!source.error.isEmpty() || !stillNext() || !matches(source.item) ||
            source.url != item_.url || !source.url.isLocalFile() ||
            (albumEngine_ ? !sound_->gaplessFor(source.item) : !sound_->crossfadeMs())) {
            cancel();
            failed_ = true;
            return;
        }
        if (albumEngine_) {
            ready_ = albumEngine_->queueNextAudio(source.url);
            if (!ready_) {
                cancel();
                failed_ = true;
            }
            return;
        }
        if (ready_) {
            if (!failed_ && app_.state().status == PlaybackStatus::Playing && !app_.state().casting) {
                started_ = true;
                next_.engine->play();
            }
            return;
        }
        const auto &extra = source.item.extra;
        start_ = qMax<qint64>(0, extra["cueStartUs"].toInteger() / 1000);
        const auto end = extra["cueEndUs"].toInteger() / 1000;
        next_.duration = item_.durationMs;
        next_.engine = std::make_unique<Engine>(surface_);
        auto *player = next_.engine.get();
        connect(player, &Engine::positionChanged, this,
                [this](qint64 position) { next_.position = qMax<qint64>(0, position - start_); });
        connect(player, &Engine::durationChanged, this,
                [this](qint64 duration) { next_.duration = qMax<qint64>(0, duration - start_); });
        connect(player, &Engine::seekableChanged, this,
                [this](bool seekable) { next_.seekable = seekable; });
        connect(player, &Engine::fileLoaded, this, [this] {
            ready_ = true;
            schedule();
        });
        connect(player, &Engine::error, this, [this] { failed_ = true; });
        connect(player, &Engine::ended, this, [this] { failed_ = true; });
        const auto &state = app_.state();
        player->setVolume(volume_);
        setSpeed(state.rate);
        sound_->configureNext(*player, item_);
        player->open(source.url, true, start_, false, {}, end > start_ ? end : -1, start_);
    }

    void schedule() {
        const auto &state = app_.state();
        if (request_ || !ready_ || failed_ || started_ || state.status != PlaybackStatus::Playing)
            return;
        const auto boundary = remainingMs_ - sound_->crossfadeMs();
        const auto remaining = qRound64(boundary / state.rate) - positionTime_.elapsed();
        deadline_.start(int(qMax<qint64>(0, remaining)));
    }

    void start() {
        const auto &state = app_.state();
        if (failed_ || started_ || !ready_ || state.status != PlaybackStatus::Playing || state.casting ||
            !stillNext() || !sound_->crossfadeMs() || next_.duration < 2 * sound_->crossfadeMs() ||
            app_.store().progress(item_) > 0)
            return;
        request_ = app_.resolve(item_, true);
    }

    App &app_;
    QTimer deadline_;
    QElapsedTimer positionTime_;
    MediaItem item_;
    IncomingSong next_;
    QPointer<Engine> albumEngine_;
    VideoSurface *surface_ = nullptr;
    SoundPanel *sound_ = nullptr;
    quint64 request_ = 0;
    int volume_ = 100;
    qint64 start_ = 0;
    qint64 remainingMs_ = 0;
    bool advancing_ = false;
    bool attempted_ = false;
    bool failed_ = false;
    bool ready_ = false;
    bool started_ = false;
};

}
