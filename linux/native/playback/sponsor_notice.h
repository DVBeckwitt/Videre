#pragma once

#include "segments.h"

#include <QScopedValueRollback>
#include <QTimer>
#include <chrono>

namespace videre {

class SponsorNotice final : public QObject {
    Q_OBJECT
public:
    explicit SponsorNotice(App &app) : app_(app), segments_(app) {
        replayTimeout_.setSingleShot(true);
        replayTimeout_.setInterval(std::chrono::seconds(10));
        connect(&replayTimeout_, &QTimer::timeout, this, &SponsorNotice::dismiss);
        connect(&app_, &App::seekRequested, this, [this] {
            if (!seeking_)
                resetPosition();
        });
        connect(&app_.store(), &Store::settingChanged, this, [this] {
            if (current_.policy != SponsorPolicy::Off && !segments_.valid(current_))
                dismiss();
        });
        connect(&app_, &App::stateChanged, this, [this](const PlayerState &state) {
            if (current_.policy != SponsorPolicy::Off && !available(state))
                dismiss();
        });
    }

    void load(const Source &source) {
        dismiss();
        segments_.load(source);
    }

    void clear() {
        dismiss();
        segments_.clear();
    }

    void resetPosition() {
        dismiss();
        segments_.seeked();
    }

    bool update(qint64 position, qint64 duration) {
        if (current_.policy == SponsorPolicy::Prompt && !segments_.active(current_, position))
            dismiss();
        const auto action = segments_.actionAt(position, duration);
        if (action.policy == SponsorPolicy::Off)
            return false;
        dismiss();
        const bool skip = action.policy == SponsorPolicy::Skip;
        if (skip) {
            seek(action.endMs);
            if (!segments_.valid(action))
                return true;
            replayTimeout_.start();
        }
        current_ = action;
        emit changed(skip ? tr("Play once") : tr("Skip"), action.title);
        return skip;
    }

    void trigger() {
        const auto action = current_;
        const auto &state = app_.state();
        dismiss();
        if (!available(state) || !segments_.valid(action) || action.endMs > state.durationMs)
            return;
        if (action.policy == SponsorPolicy::Skip) {
            segments_.allowOnce(action);
            seek(action.startMs);
            if (segments_.valid(action) && available(state) && state.status == PlaybackStatus::Paused)
                emit app_.pauseRequested(false);
        } else if (action.policy == SponsorPolicy::Prompt && segments_.active(action, state.positionMs)) {
            seek(action.endMs);
        }
    }

signals:
    void changed(const QString &action, const QString &category);

private:
    static bool available(const PlayerState &state) {
        return !state.casting && state.seekable && !state.item.live &&
               state.status != PlaybackStatus::Stopped && state.status != PlaybackStatus::Error;
    }

    void dismiss() {
        if (current_.policy == SponsorPolicy::Off)
            return;
        replayTimeout_.stop();
        current_ = {};
        emit changed({}, {});
    }

    void seek(qint64 position) {
        QScopedValueRollback<bool> guard(seeking_, true);
        emit app_.seekRequested(position);
    }

    App &app_;
    SponsorSegments segments_;
    SponsorAction current_;
    QTimer replayTimeout_;
    bool seeking_ = false;
};

}
