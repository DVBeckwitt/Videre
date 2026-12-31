#pragma once

#include "core/models.h"
#include <utility>

namespace videre {

class OutputRecovery {
public:
    enum class Action { None, Lost, Select, Resume };

    Action update(const QString &device, const QStringList &available, const PlayerState &state, bool enabled) {
        const bool automatic = device == "auto";
        if (selecting_ && !available.contains(pending_))
            selecting_ = false;
        if (automatic && !pending_.isEmpty() && !selecting_ && available.contains(pending_)) {
            selecting_ = true;
            return Action::Select;
        }
        if (selecting_ && device == pending_ && available.contains(device)) {
            cancel();
            selected_ = device;
            return enabled && state.status == PlaybackStatus::Paused && canResume(state)
                       ? Action::Resume : Action::None;
        }
        if (!selected_.isEmpty() && !available.contains(selected_)) {
            const auto lost = std::exchange(selected_, {});
            if (enabled && state.status == PlaybackStatus::Playing && canResume(state))
                pending_ = lost;
            return Action::Lost;
        }
        if (!automatic && available.contains(device) && pending_.isEmpty())
            selected_ = device;
        return Action::None;
    }

    const QString &pending() const { return pending_; }

    void cancel() {
        pending_.clear();
        selecting_ = false;
    }

    void reset() {
        cancel();
        selected_.clear();
    }

private:
    static bool canResume(const PlayerState &state) {
        return !state.casting && !state.muted && state.volume > 0 && !state.item.live &&
               (state.item.kind == Kind::LocalAudio || state.item.kind == Kind::Song);
    }

    QString selected_;
    QString pending_;
    bool selecting_ = false;
};

}
