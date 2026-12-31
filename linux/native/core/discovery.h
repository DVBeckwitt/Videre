#pragma once

#include "core/app.h"
#include "recommendations/profile_signals.h"
#include "recommendations/shelves.h"

namespace videre {

RecommendationOptions profileOptions(const Store &store, bool music);

inline MusicShelves musicShelvesFor(const App &app) {
    const auto &store = app.store();
    auto options = profileOptions(store, true);
    if (!options.learningEnabled)
        return {};
    loadProfileSignals(store, true, options);
    return musicShelves(store.items("history", 500), store.items("favorites", 500), options);
}

inline QStringList videoDiscoveryQueriesFor(const App &app) {
    const auto &store = app.store();
    const auto options = profileOptions(store, false);
    if (!options.learningEnabled)
        return {};
    return videoDiscoveryQueries(store.items("history", 500), store.items("favorites", 500),
                                 store.items("subscriptions"),
                                 store.setting("interests").toStringList(), options);
}

}
