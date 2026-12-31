#pragma once

#include "core/app.h"

namespace videre {

inline const MediaItem *upcomingTrack(const App &app, int distance = 1) {
    const auto &queue = app.queue();
    const auto index = app.currentIndex();
    if (index < 0 || index >= queue.size() || distance < 1 || distance >= queue.size() ||
        app.shuffled() || app.repeat() == Repeat::One)
        return nullptr;
    const auto next = qsizetype(index) + distance;
    if (next >= queue.size() && app.repeat() != Repeat::All)
        return nullptr;
    return &queue.at(next % queue.size());
}

}
