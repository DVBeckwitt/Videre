#include "sleep_timer.h"

#include <cmath>

namespace videre {
namespace {
constexpr int minuteMs = 60 * 1000;
constexpr int sleepFadeWindowMs = minuteMs;
constexpr int sleepFadeIntervalMs = 200;

bool music(const MediaItem &item) {
    return !item.live && (item.kind == Kind::Song || item.kind == Kind::LocalAudio);
}
}

PlaybackSleepTimer::PlaybackSleepTimer(QObject *parent) : QObject(parent) {
    deadline_.setSingleShot(true);
    deadline_.setTimerType(Qt::PreciseTimer);
    fadeTick_.setSingleShot(true);
    fadeTick_.setTimerType(Qt::PreciseTimer);
    connect(&deadline_, &QTimer::timeout, this, &PlaybackSleepTimer::timeout);
    connect(&fadeTick_, &QTimer::timeout, this, &PlaybackSleepTimer::updateTimeFade);
}

bool PlaybackSleepTimer::active() const {
    return mode_ != Mode::Off && mode_ != Mode::AwaitingPause;
}

int PlaybackSleepTimer::remainingMs() const {
    return mode_ == Mode::Time ? deadline_.remainingTime() : -1;
}

bool PlaybackSleepTimer::endsHere() const {
    return mode_ == Mode::End || (tracks_ == 1 && music_ && !awaitingTrack_);
}

void PlaybackSleepTimer::startTime(int minutes, bool finishSong, bool fade, bool stopPlayback) {
    if (minutes < 1 || minutes > 360)
        return;
    cancel();
    mode_ = Mode::Time;
    finishSong_ = finishSong;
    fade_ = fade && music_;
    stopPlayback_ = stopPlayback;
    deadline_.start(minutes * minuteMs);
    updateTimeFade();
}

void PlaybackSleepTimer::startTracks(int count, bool fade) {
    if (count < 1 || count > 30)
        return;
    cancel();
    mode_ = Mode::Tracks;
    tracks_ = count;
    if (count == 1)
        armEnd(fade);
    else
        fade_ = fade;
}

void PlaybackSleepTimer::atEnd(bool fade) {
    cancel();
    mode_ = Mode::End;
    armEnd(fade);
}

void PlaybackSleepTimer::armEnd(bool fade) {
    fade_ = fade;
    initialRemainingMs_ = remainingTrackMs_;
    emit endArmed();
}

void PlaybackSleepTimer::cancel() {
    deadline_.stop();
    fadeTick_.stop();
    mode_ = Mode::Off;
    tracks_ = 0;
    awaitingTrack_ = false;
    fade_ = false;
    initialRemainingMs_ = 0;
    setGain(1);
}

void PlaybackSleepTimer::acknowledgePause() {
    if (mode_ == Mode::AwaitingPause)
        cancel();
}

void PlaybackSleepTimer::changedTrack() {
    playing_ = false;
    initialRemainingMs_ = remainingTrackMs_ = 0;
    if (mode_ == Mode::Time)
        return;
    music_ = false;
    awaitingTrack_ = false;
    if (mode_ == Mode::End || mode_ == Mode::AwaitingPause)
        cancel();
    else
        setGain(1);
}

bool PlaybackSleepTimer::finished(const MediaItem &item) {
    if (mode_ == Mode::Tracks) {
        if (awaitingTrack_ || !music(item))
            return false;
        if (--tracks_ > 0) {
            awaitingTrack_ = true;
            return false;
        }
    } else if (mode_ != Mode::End) {
        return false;
    }
    cancel();
    return true;
}

void PlaybackSleepTimer::update(const PlayerState &state) {
    const bool wasMusic = music_;
    music_ = !state.casting && music(state.item);
    playing_ = state.status == PlaybackStatus::Playing;
    if (playing_)
        awaitingTrack_ = false;
    remainingTrackMs_ = music_ && state.durationMs > 0
                            ? state.durationMs - qBound<qint64>(0, state.positionMs, state.durationMs)
                            : 0;
    if (!fade_ || !active())
        return;
    if (mode_ == Mode::Time) {
        if (music_ != wasMusic)
            updateTimeFade();
        return;
    }
    if (!music_ || !endsHere() || state.durationMs <= 0 || !std::isfinite(state.rate) || state.rate <= 0)
        return setGain(1);
    const auto initial = initialRemainingMs_ > 0 ? initialRemainingMs_ : state.durationMs;
    const auto span = qMin(double(initial), sleepFadeWindowMs * state.rate);
    setGain(qMin(1., remainingTrackMs_ / span));
}

void PlaybackSleepTimer::updateTimeFade() {
    if (mode_ != Mode::Time || finishSong_ || !fade_)
        return;
    if (!music_) {
        fadeTick_.stop();
        return setGain(1);
    }
    const int remaining = remainingMs();
    if (remaining <= 0)
        return;
    fadeTick_.start(qMax(0, remaining - sleepFadeWindowMs) + sleepFadeIntervalMs);
    setGain(qMin(1., double(remaining) / sleepFadeWindowMs));
}

void PlaybackSleepTimer::timeout() {
    if (mode_ != Mode::Time)
        return;
    if (finishSong_ && music_ && playing_)
        return atEnd(fade_);
    deadline_.stop();
    fadeTick_.stop();
    const bool hold = fade_ && !finishSong_ && music_ && playing_;
    mode_ = hold ? Mode::AwaitingPause : Mode::Off;
    fade_ = false;
    setGain(hold ? 0 : 1);
    emit expired(stopPlayback_);
}

int PlaybackSleepTimer::mpvVolume(const PlayerState &state) const {
    // mpv applies the cube of its volume setting to signal amplitude.
    return state.muted ? 0 : qRound(state.volume * std::cbrt(gain_) * 100);
}

void PlaybackSleepTimer::setGain(double gain) {
    if (gain == gain_)
        return;
    gain_ = gain;
    emit gainChanged(gain);
}

}
