#pragma once

#include "core/models.h"

#include <QHash>
#include <QSet>

namespace videre {

enum class MusicSurface { Balanced, QuickPicks, HeavyRotation, Radio, Similar, Discover, DailyDiscover };
enum class MusicVariety { Balanced, Familiar, Discovery };

struct MusicAction {
    enum class Type { Save, PlaylistAdd, Search };
    Type type;
    qint64 timeMs;
    QString trackId;
    QString artistKey;
    QString query;
};

struct StarterArtist {
    QString name;
    QString id;
    bool operator==(const StarterArtist &) const = default;
};

struct RecommendationOptions {
    qint64 nowMs = -1;
    bool learningEnabled = true;
    qint64 learnedAfterMs = -1;
    QMap<qint64, qint64> pausedLearning;
    QSet<QString> ignoredSongs;
    QSet<QString> excludedPlaylists;
    QList<StarterArtist> starterArtists;
    bool hideWatchedVideos = true;
    bool hideSubscribedVideos = true;
    bool hideShorts = false;
    bool hideLive = false;
    QSet<QString> blockedCreators;
    QSet<QString> hiddenIds;
    QStringList blockedTopics;
    QString videoLanguage;
    QStringList subscriptionInterests;
    QSet<QString> currentIds;
    QHash<QString, qint64> impressions;
    QHash<QString, int> impressionCounts;
    QHash<QString, qint64> dislikedArtists;
    QList<MusicAction> musicActions;
    MusicSurface musicSurface = MusicSurface::Balanced;
    MusicVariety musicVariety = MusicVariety::Balanced;
};

Items filterRecommendations(const Items &candidates, const RecommendationOptions &options);

Items rankRecommendations(const Items &candidates, const Items &history, const Items &favorites,
                          const Items &subscriptions, const QStringList &interests, int limit);

Items rankRecommendations(const Items &candidates, const Items &history, const Items &favorites,
                          const Items &subscriptions, const QStringList &interests, int limit,
                          const RecommendationOptions &options);

}
