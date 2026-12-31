#pragma once

#include "rank.h"

namespace videre {

struct MusicMix {
    QStringList artists;
    Items tracks;
};

struct MusicShelves {
    Items onRepeat;
    Items rediscover;
    Items timeOfDay;
    QList<MusicMix> dailyMixes;
};

MusicShelves musicShelves(const Items &history, const Items &favorites, const RecommendationOptions &options = {});

Items eligibleVideoSubscriptions(const Items &subscriptions, const RecommendationOptions &options);
Items eligibleMusicSubscriptions(const Items &subscriptions, const RecommendationOptions &options);

QStringList videoDiscoveryQueries(const Items &history, const Items &favorites, const Items &subscriptions,
                                  const QStringList &interests, const RecommendationOptions &options = {});

}
