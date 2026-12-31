#pragma once

#include "shelves.h"

#include <vector>

namespace videre::ranking {

constexpr qint64 hourMs = 3'600'000;
constexpr qint64 dayMs = 24 * hourMs;

enum class Signal {
    Discovery, Subscription, Interest, Topic, History, Feedback, Repeat,
    Genre, RelatedArtist, EarlySkip, Saved, Playlist, SavedArtist, PlaylistArtist, Search
};

struct Pick {
    const MediaItem *item;
    QString creator;
    QString interest;
    double preference;
    bool followed;
    bool familiar = false;
    bool adjacent = false;
    bool cooldown = false;
    Signal signal = Signal::Discovery;
    double score = 0;
};

using Order = std::vector<Pick *>;

struct Event {
    const MediaItem *item;
    qint64 timestamp;
    qint64 elapsed;
    double fraction;
    bool favorite;
    bool autoplay;
    bool skipped;
};

using Events = std::vector<Event>;

class LocalPeriod {
public:
    explicit LocalPeriod(qint64 now);
    bool includes(qint64 timestamp) const;

private:
    int bucket;
};

QString fold(const QString &text);
QString creator(const MediaItem &item);
QString genre(const MediaItem &track);
MusicShelves buildShelves(const Events &events, qint64 now, const RecommendationOptions &options);
QStringList discoverTopics(const Events &events, const Items &subscriptions,
                           const RecommendationOptions &options);
void spreadArtists(Order &order, const Order &batch, int maxRun);
void rankMusic(Order &order, const Events &events, qint64 now, const RecommendationOptions &options);
void rankVideos(Order &order, const Events &events, const Items &subscriptions, const QStringList &interests,
                qint64 now, const RecommendationOptions &options);

}
