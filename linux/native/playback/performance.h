#pragma once

#include "core/store.h"
#include "engine.h"

class QWidget;

namespace videre {

struct PlaybackPreferences {
    PlaybackResources resources;
    int localPrefetch = 0;
    bool resumeAfterReconnect = false;

    static PlaybackPreferences read(const Store &store);
    void save(Store &store) const;
};

void openPerformanceSettings(QWidget *host, Store &store);

}
