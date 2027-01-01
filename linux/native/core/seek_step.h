#pragma once

#include "core/app.h"
#include <QElapsedTimer>
#include <QGuiApplication>
#include <QJsonValue>
#include <QScopedValueRollback>
#include <algorithm>
#include <array>
#include <limits>

namespace videre {

inline constexpr std::array videoSkipSteps{5, 10, 15, 20, 30, 60};

inline constexpr bool validVideoSkipStep(int seconds) {
    return std::ranges::find(videoSkipSteps, seconds) != videoSkipSteps.end();
}

inline int videoSkipStepSeconds(const Store &store) {
    const int seconds = QJsonValue::fromVariant(store.setting("skipStep")).toInt();
    return validVideoSkipStep(seconds) ? seconds : 10;
}

inline int seekStepSeconds(const App &app, bool forward) {
    const auto kind = app.state().item.kind;
    if (kind == Kind::Episode)
        return forward ? 30 : 15;
    if (kind == Kind::Video || kind == Kind::LocalVideo)
        return videoSkipStepSeconds(app.store());
    return 10;
}

namespace detail {

inline qint64 seekDuration(const PlayerState &state) {
    return state.durationMs > 0 || state.item.live ? state.durationMs : state.item.durationMs;
}

inline bool canStep(const PlayerState &state) {
    return state.seekable && seekDuration(state) > 0 && state.status != PlaybackStatus::Stopped &&
           state.status != PlaybackStatus::Error;
}

inline qint64 stepTarget(qint64 position, qint64 duration, qint64 step, bool forward) {
    position = qBound<qint64>(0, position, duration);
    return forward ? position + qMin(step, duration - position) : position - qMin(step, position);
}

class VideoSeekSteps final : public QObject {
public:
    static VideoSeekSteps &forApp(App &app) {
        for (auto *child : app.children())
            if (auto *steps = dynamic_cast<VideoSeekSteps *>(child))
                return *steps;
        return *new VideoSeekSteps(app);
    }

    void step(App &app, bool forward) {
        const auto &state = app.state();
        if (!forward_.active() && !back_.active())
            reset();
        auto &series = forward ? forward_ : back_;
        const qint64 seconds = series.active() ? series.nextSeconds : seekStepSeconds(app, forward);
        const auto base = pending_ ? target_ : state.positionMs;
        const auto target = stepTarget(base, seekDuration(state), seconds * 1000, forward);
        if (target == base)
            return;
        id_ = state.item.id;
        instance_ = state.item.instanceId;
        url_ = state.item.url;
        kind_ = state.item.kind;
        casting_ = state.casting;
        live_ = state.item.live;
        constexpr double stepMultiplier = 1.15;
        constexpr auto maxSeconds = std::numeric_limits<qint64>::max() / 1000;
        const bool accelerate = QJsonValue::fromVariant(app.store().setting("skipExponentially")).toBool(true);
        series.nextSeconds = accelerate ? qMin(maxSeconds, qint64(seconds * stepMultiplier)) : seconds;
        series.last.start();
        const bool crossesTarget = forward ? state.positionMs < target : state.positionMs > target;
        from_ = crossesTarget ? state.positionMs : target;
        target_ = target;
        pending_ = true;
        const QScopedValueRollback guard(dispatching_, true);
        Q_EMIT app.seekRequested(target);
    }

private:
    explicit VideoSeekSteps(App &app) : QObject(&app) {
        connect(&app, &App::playRequested, this, &VideoSeekSteps::reset);
        connect(&app, &App::stopRequested, this, &VideoSeekSteps::reset);
        connect(&app.store(), &Store::profileAboutToChange, this, &VideoSeekSteps::reset);
        connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "skipStep" || key == "skipExponentially" || key == "incognito")
                reset();
        });
        connect(&app, &App::seekRequested, this, [this](qint64 position) {
            if (!dispatching_ || position != target_)
                reset();
        });
        connect(&app, &App::stateChanged, this, [this](const PlayerState &s) {
            if (!forward_.last.isValid() && !back_.last.isValid())
                return;
            if (!canStep(s) || s.item.id != id_ || s.item.kind != kind_ || s.item.url != url_ ||
                s.item.instanceId != instance_ || s.casting != casting_ || s.item.live != live_ ||
                (!forward_.active() && !back_.active())) {
                reset();
                return;
            }
            if (pending_ && (s.positionMs == target_ || (from_ < target_ && s.positionMs > target_) ||
                             (from_ > target_ && s.positionMs < target_)))
                pending_ = false;
        });
        if (auto *gui = qobject_cast<QGuiApplication *>(QCoreApplication::instance()))
            connect(gui, &QGuiApplication::applicationStateChanged, this, [this](Qt::ApplicationState state) {
                if (state != Qt::ApplicationActive)
                    reset();
            });
    }

    void reset() {
        forward_.last.invalidate();
        back_.last.invalidate();
        pending_ = false;
        id_.clear();
        instance_.clear();
        url_.clear();
    }

    struct Series {
        QElapsedTimer last;
        qint64 nextSeconds = 0;
        bool active() const {
            constexpr int resetAfterMs = 1000;
            return last.isValid() && last.elapsed() < resetAfterMs;
        }
    };
    Series forward_, back_;
    QString id_, instance_;
    QUrl url_;
    Kind kind_ = Kind::Video;
    bool casting_ = false;
    bool live_ = false;
    bool dispatching_ = false;
    bool pending_ = false;
    qint64 from_ = 0;
    qint64 target_ = 0;
};

}

inline void seekStep(App &app, bool forward) {
    const auto &state = app.state();
    if (!detail::canStep(state))
        return;
    if (state.item.kind == Kind::Video || state.item.kind == Kind::LocalVideo)
        return detail::VideoSeekSteps::forApp(app).step(app, forward);
    Q_EMIT app.seekRequested(detail::stepTarget(state.positionMs, detail::seekDuration(state),
                                               seekStepSeconds(app, forward) * 1000, forward));
}

}
