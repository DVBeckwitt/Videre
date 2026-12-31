#pragma once

#include "core/app.h"
#include "core/community.h"
#include "recommendations/profile_signals.h"
#include "recommendations/shelves.h"

namespace videre {

RecommendationOptions profileOptions(const Store &store, bool music);
Items catalogRecommendations(const App &app, const Items &candidates, bool music, int limit);

inline auto discoveryFilter(const App &app, bool music) {
    const auto *filters = app.findChild<CommunityServices *>(QString(), Qt::FindDirectChildrenOnly);
    return [filters, music](Items rows) {
        if (filters && filters->lookup) {
            rows.removeIf([&](const MediaItem &item) {
                return filters->view(item, music).hidden;
            });
        }
        return rows;
    };
}

inline MusicShelves musicShelvesFor(const App &app) {
    const auto &store = app.store();
    auto options = profileOptions(store, true);
    if (!options.learningEnabled)
        return {};
    loadProfileSignals(store, true, options);
    const auto visible = discoveryFilter(app, true);
    return musicShelves(visible(store.items("history", 500)), visible(store.items("favorites", 500)), options);
}

inline QStringList videoDiscoveryQueriesFor(const App &app) {
    const auto &store = app.store();
    const auto options = profileOptions(store, false);
    if (!options.learningEnabled)
        return {};
    const auto visible = discoveryFilter(app, false);
    return videoDiscoveryQueries(visible(store.items("history", 500)), visible(store.items("favorites", 500)),
                                 visible(store.items("subscriptions")),
                                 store.setting("interests").toStringList(), options);
}

}
