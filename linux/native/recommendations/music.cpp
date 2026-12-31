// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2025-2026 Flow | A-EDev
// Copyright (C) 2026 Videre contributors
// Adapted from Flow Android Client (https://github.com/Flow-Tube/Flow).

#include "ranking_p.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <deque>

namespace videre::ranking {
using namespace Qt::StringLiterals;
namespace {

constexpr double neutralDiscovery = 0.30;
constexpr double favoriteFloor = 0.8;
constexpr qint64 sessionGapMs = hourMs / 2;
constexpr qint64 cooldownMs = 14 * dayMs;

struct Weights {
    double familiarity;
    double activation;
    double rotation;
    double proximity;
    double cooccurrence;
    double context;
    double discovery;
    double targetNovelty;
};

Weights weightsFor(MusicSurface surface, double appetite) {
    const double flex = (appetite - neutralDiscovery) * 0.5;
    switch (surface) {
    case MusicSurface::QuickPicks:
    case MusicSurface::HeavyRotation:
        return {0.50, 0.35, 0.25, 0.10, 0.15, 0.15, 0.05, 0.15};
    case MusicSurface::Radio:
        return {0.35, 0.20, 0.20, 0.15, 0.25, 0.20, 0.25, 0.35 + flex};
    case MusicSurface::Similar:
    case MusicSurface::Discover:
    case MusicSurface::DailyDiscover: {
        const double target = surface == MusicSurface::Similar ? 0.55 : 0.75;
        return {0.15, 0.05, 0.10, 0.20, 0.20, 0.08, 0.60, std::clamp(target + flex, 0.05, 0.95)};
    }
    case MusicSurface::Balanced:
        return {0.35, 0.20, 0.20, 0.15, 0.15, 0.12, 0.20, 0.30};
    }
    Q_UNREACHABLE();
}

double squash(double value) {
    return value / (1.0 + value);
}

template<size_t N>
struct Timestamps {
    std::array<qint64, N> values{};
    size_t used = 0;

    void add(qint64 time) {
        if (used == N) {
            std::move(values.begin() + 1, values.end(), values.begin());
            --used;
        }
        values[used++] = time;
    }
};

struct Plays : Timestamps<8> {
    const MediaItem *item = nullptr;

    double activation(qint64 now) const {
        double sum = 0;
        for (size_t i = 0; i < used; ++i) {
            const auto hours = double(now - values[i]) / hourMs;
            sum += 1.0 / std::sqrt(std::max(0.05, hours));
        }
        return sum > 1.0 ? squash(std::log(sum)) : 0;
    }
};

double decay(qint64 age, qint64 lifetime) {
    return age < 0 || age >= lifetime ? 0.0 : std::exp2(-4.0 * age / lifetime);
}

struct Repeats : Timestamps<3> {
    double weight(qint64 now, qint64 lifetime) const {
        double total = 0;
        for (size_t i = 0; i + 1 < used; ++i)
            total += decay(now - values[i], lifetime);
        return total / (values.size() - 1);
    }
};

struct Saves {
    QHash<QString, double> tracks;
    QHash<QString, double> artists;

    void add(const MusicAction &action, qint64 now) {
        const double weight = decay(now - action.timeMs, 90 * dayMs);
        if (weight <= 0 || action.trackId.isEmpty() || tracks.contains(action.trackId))
            return;
        tracks.insert(action.trackId, 0.05 * weight);
        if (!action.artistKey.isEmpty())
            artists[action.artistKey] = std::max(artists.value(action.artistKey), 0.025 * weight);
    }
};

struct Match {
    double score;
    Signal signal;
};

struct Actions {
    Saves saved;
    Saves playlist;
    QHash<QString, Repeats> searches;
    QHash<QString, Repeats> skips;

    void learn(QList<MusicAction> actions, qint64 now) {
        std::stable_sort(actions.begin(), actions.end(), [](const auto &first, const auto &second) {
            return first.timeMs < second.timeMs;
        });
        for (const auto &action : std::as_const(actions)) {
            if (action.timeMs <= 0 || action.timeMs > now)
                continue;
            switch (action.type) {
            case MusicAction::Type::Save: saved.add(action, now); break;
            case MusicAction::Type::PlaylistAdd: playlist.add(action, now); break;
            case MusicAction::Type::Search: {
                const auto query = fold(action.query);
                if (query.size() < 2 || query.size() > 400 || now - action.timeMs >= 14 * dayMs
                    || std::none_of(query.cbegin(), query.cend(), [](QChar c) { return c.isLetterOrNumber(); }))
                    break;
                auto &times = searches[query];
                if (times.used == 0 || action.timeMs - times.values[times.used - 1] >= 60'000)
                    times.add(action.timeMs);
                break;
            }
            }
        }
    }

    Match match(const Pick &row, const QString &style, qint64 now) const {
        if (saved.tracks.isEmpty() && playlist.tracks.isEmpty() && searches.isEmpty() && skips.isEmpty())
            return {0, Signal::Discovery};
        const auto &item = *row.item;
        const double save = saved.tracks.value(item.id);
        const double added = playlist.tracks.value(item.id);
        const double sameArtist = saved.artists.value(row.creator);
        const double playlistArtist = playlist.artists.value(row.creator);
        double search = 0;
        if (!searches.isEmpty()) {
            for (const auto &query : {fold(item.title), fold(item.extra.value("artist"_L1).toString(item.author)), style})
                search = std::max(search, searches.value(query).weight(now, 14 * dayMs) * 0.025);
        }
        const double skip = skips.value(item.id).weight(now, 21 * dayMs) * 0.04;
        const double boost = std::max(save, sameArtist) + std::max(added, playlistArtist) + search;
        const double score = std::min(0.1, boost) - skip;
        if (score < 0)
            return {score, Signal::EarlySkip};
        if (save > 0)
            return {score, Signal::Saved};
        if (added > 0)
            return {score, Signal::Playlist};
        if (sameArtist > 0)
            return {score, Signal::SavedArtist};
        if (playlistArtist > 0)
            return {score, Signal::PlaylistArtist};
        return {score, Signal::Search};
    }
};

struct Artist {
    double affinity = 0;
    double rotation = 0;
    qint64 rotatedAt = 0;
    qint64 selectedAt = 0;
    qint64 lastPlayed = 0;
    int counted = 0;
    bool seen = false;

    void decayRotation(qint64 timestamp) {
        if (rotatedAt > 0 && timestamp - rotatedAt >= dayMs) {
            rotation *= std::pow(0.85, (timestamp - rotatedAt) / dayMs);
            if (rotation < 0.02)
                rotation = 0;
        }
        if (timestamp > 0 && (rotatedAt == 0 || timestamp - rotatedAt >= dayMs))
            rotatedAt = timestamp;
    }
};

using Pair = std::pair<QString, QString>;

struct MusicModel {
    QHash<QString, Artist> artists;
    QHash<QString, Plays> tracks;
    QHash<QString, double> genres;
    QHash<QString, double> context;
    QHash<Pair, double> pairs;
    QHash<QString, double> proximity;
    Actions actions;
    QString lastArtist;
    qint64 lastAt = 0;
    double appetite = neutralDiscovery;
    double totalInBucket = 0;

    void learn(const Event &event, const LocalPeriod *rankingPeriod) {
        if (!event.favorite && event.elapsed == 0)
            return;
        const auto &item = *event.item;
        const QString key = creator(item);
        const bool autoplay = event.autoplay;
        if (!event.favorite && event.fraction < 0.15) {
            if (rankingPeriod && !autoplay && event.timestamp > 0 && event.skipped
                && event.elapsed >= 1000 && event.elapsed <= 30'000) {
                auto &skips = actions.skips[item.id];
                if (!skips.used || skips.values[skips.used - 1] < event.timestamp)
                    skips.add(event.timestamp);
            }
            return;
        }
        bool counted = event.favorite || event.fraction >= 0.5;
        if (counted && event.timestamp > 0) {
            auto &plays = tracks[item.id];
            plays.item = &item;
            if (plays.used == 0 || plays.values[plays.used - 1] != event.timestamp)
                plays.add(event.timestamp);
            else
                counted = false;
        }
        if (key.isEmpty())
            return;
        auto &artist = artists[key];
        const bool novel = !artist.seen;
        artist.seen = true;
        artist.lastPlayed = std::max(artist.lastPlayed, event.timestamp);
        const double weight = autoplay ? 0.45 : 1.0;
        const double alpha = 0.15 * weight;
        if (event.favorite) {
            artist.affinity = std::max(artist.affinity, favoriteFloor);
        } else {
            constexpr std::array<std::pair<double, double>, 3> milestones{{{0.15, 0.35}, {0.50, 0.70}, {0.90, 1.0}}};
            for (const auto &[threshold, target] : milestones) {
                if (event.fraction >= threshold && (!autoplay || artist.affinity < target))
                    artist.affinity += (target - artist.affinity) * alpha;
            }
            if (event.fraction < 0.50)
                return;
        }
        if (counted && event.timestamp > 0)
            ++artist.counted;
        if (rankingPeriod) {
            artist.decayRotation(event.timestamp);
            artist.rotation += (1.0 - artist.rotation) * 0.35 * weight;
            appetite += (neutralDiscovery - appetite) * 0.02 * weight;
            if (novel)
                appetite = std::min(0.95, appetite + 0.03 * weight);

            const auto style = genre(item);
            if (!style.isEmpty()) {
                auto &affinity = genres[style];
                affinity += (1.0 - affinity) * alpha;
                if (event.timestamp > 0 && rankingPeriod->includes(event.timestamp)) {
                    context[style] += weight;
                    totalInBucket += weight;
                }
            }
        }
        if (!event.favorite && lastAt > 0 && key != lastArtist && event.timestamp - lastAt < sessionGapMs)
            pairs[std::minmax(key, lastArtist)] += weight;
        if (!autoplay && event.timestamp > 0) {
            artist.selectedAt = event.timestamp;
            lastArtist = key;
            lastAt = event.timestamp;
        }
    }

    bool cooling(const QString &key, qint64 now, const RecommendationOptions &options) const {
        if (!options.learningEnabled)
            return false;
        const qint64 dislike = options.dislikedArtists.value(key, -1);
        return dislike > 0 && dislike <= now && now - dislike < cooldownMs
            && artists.value(key).selectedAt <= dislike;
    }

    void linkArtists() {
        if (pairs.isEmpty())
            return;
        constexpr qsizetype anchorCount = 12;
        auto anchors = artists.keys();
        const auto end = anchors.begin() + std::min(anchors.size(), anchorCount);
        std::partial_sort(anchors.begin(), end, anchors.end(), [&](const auto &x, const auto &y) {
            const double a = artists.value(x).affinity, b = artists.value(y).affinity;
            return a == b ? x < y : a > b;
        });
        const QSet<QString> top(anchors.begin(), end);
        for (auto it = pairs.cbegin(); it != pairs.cend(); ++it) {
            const auto &[a, b] = it.key();
            const double value = squash(it.value());
            if (top.contains(a))
                proximity[b] = std::max(proximity.value(b), value);
            if (top.contains(b))
                proximity[a] = std::max(proximity.value(a), value);
        }
    }

    void score(Pick &row, const Weights &w, qint64 now) const {
        const auto artist = artists.value(row.creator);
        row.familiar = artist.seen || row.followed;
        const auto style = genre(*row.item);
        const auto action = actions.match(row, style, now);
        const double activation = tracks.value(row.item->id).activation(now);
        const double genreFit = genres.value(style);
        const double nearby = proximity.value(row.creator);
        const double contextFit = context.value(style) / (totalInBucket + 8.0);
        const double discovery = !row.creator.isEmpty() && !artist.seen ? appetite : 0;
        row.adjacent = row.preference > 0 || nearby > 0 || genreFit > 0.1 || action.score > 0;
        row.score = w.familiarity * artist.affinity + w.activation * activation + w.rotation * artist.rotation
            + w.proximity * genreFit + w.cooccurrence * nearby + w.context * contextFit
            + w.discovery * discovery + row.preference + action.score;
        if (row.cooldown) {
            row.score *= 0.1;
            row.signal = Signal::Feedback;
        } else if (row.preference > 0) {
            row.signal = Signal::Interest;
        } else if (activation > 0) {
            row.signal = Signal::Repeat;
        } else if (action.score != 0) {
            row.signal = action.signal;
        } else if (row.followed) {
            row.signal = Signal::Subscription;
        } else if (artist.affinity > 0) {
            row.signal = Signal::History;
        } else if (nearby > 0) {
            row.signal = Signal::RelatedArtist;
        } else if (genreFit > 0) {
            row.signal = Signal::Genre;
        }
    }
};

void compose(Order &order, const MusicModel &model, double target, int maxRun) {
    Order familiar, novel, distant, suppressed;
    for (auto *row : order) {
        if (row->cooldown)
            suppressed.push_back(row);
        else if (row->creator.isEmpty() || model.artists.value(row->creator).seen)
            familiar.push_back(row);
        else
            (row->adjacent ? novel : distant).push_back(row);
    }
    novel.insert(novel.end(), distant.begin(), distant.end());
    Order primary;
    primary.reserve(familiar.size() + novel.size());
    size_t known = 0, fresh = 0;
    while (known < familiar.size() || fresh < novel.size()) {
        const bool chooseNew = fresh < novel.size()
            && (known == familiar.size() || (fresh + 0.5) / (primary.size() + 1.0) < target);
        primary.push_back(chooseNew ? novel[fresh++] : familiar[known++]);
    }
    order.clear();
    spreadArtists(order, primary, maxRun);
    spreadArtists(order, suppressed, maxRun);
}

}

void spreadArtists(Order &order, const Order &batch, int maxRun) {
    std::deque<Pick *> deferred;
    QString last;
    int count = 0;
    const auto canAdd = [&](const Pick *row) {
        return last.isEmpty() || last != row->creator || count < maxRun;
    };
    const auto append = [&](Pick *row) {
        count = last == row->creator ? count + 1 : 1;
        last = row->creator;
        order.push_back(row);
    };
    for (auto *row : batch) {
        if (!canAdd(row)) {
            deferred.push_back(row);
            continue;
        }
        append(row);
        while (!deferred.empty() && canAdd(deferred.front())) {
            append(deferred.front());
            deferred.pop_front();
        }
    }
    order.insert(order.end(), deferred.begin(), deferred.end());
}

void rankMusic(Order &order, const Events &events, qint64 now, const RecommendationOptions &options) {
    MusicModel model;
    const LocalPeriod period(now);
    for (const auto &event : events)
        model.learn(event, &period);
    if (options.learningEnabled && !options.musicActions.isEmpty())
        model.actions.learn(options.musicActions, now);
    for (auto &artist : model.artists)
        artist.decayRotation(now);
    for (auto *row : order) {
        row->cooldown = model.cooling(row->creator, now, options);
        if (!row->cooldown && row->followed && !row->creator.isEmpty()) {
            auto &artist = model.artists[row->creator];
            artist.affinity = std::max(artist.affinity, favoriteFloor);
        }
    }
    model.linkArtists();
    const auto weights = weightsFor(options.musicSurface, model.appetite);
    for (auto *row : order)
        model.score(*row, weights, now);
    std::stable_sort(order.begin(), order.end(), [](const auto *a, const auto *b) { return a->score > b->score; });
    compose(order, model, weights.targetNovelty, options.musicSurface == MusicSurface::Radio ? 1 : 2);
}

namespace {

struct Selection {
    const MediaItem *track;
    QString key;
    qint64 newest;
    size_t count;
    int inBucket;
    double activation;
};

bool onRepeat(const Selection &a, const Selection &b) {
    if (a.activation != b.activation)
        return a.activation > b.activation;
    if (a.newest != b.newest)
        return a.newest > b.newest;
    return a.track->id < b.track->id;
}

bool bestRemembered(const Selection &a, const Selection &b) {
    if (a.count != b.count)
        return a.count > b.count;
    if (a.newest != b.newest)
        return a.newest > b.newest;
    return a.track->id < b.track->id;
}

MediaItem shelfTrack(const MediaItem &track) {
    auto copy = track;
    for (const auto key : {"musicPlays", "watchedAt", "playedMs", "positionMs", "source", "skipped", "eventId",
                           "playlistId", "playlistTitle",
                           "recommendationReason", "recommendationSignal", "recommendationScore"})
        copy.extra.remove(QLatin1String(key));
    return copy;
}

QList<MusicMix> dailyMixes(const MusicModel &model, QStringList artists,
                           const QHash<QString, const Selection *> &seeds) {
    QList<MusicMix> mixes;
    QSet<QString> assigned;
    if (model.pairs.isEmpty())
        return mixes;
    if (artists.size() > 25)
        artists.resize(25);
    for (const auto &anchor : std::as_const(artists)) {
        if (assigned.contains(anchor))
            continue;
        assigned.insert(anchor);
        std::vector<std::pair<double, QString>> neighbors;
        for (const auto &artist : std::as_const(artists)) {
            if (assigned.contains(artist))
                continue;
            const auto strength = model.pairs.value(std::minmax(anchor, artist));
            if (strength >= 1.0)
                neighbors.emplace_back(strength, artist);
        }
        if (neighbors.empty())
            continue;
        std::stable_sort(neighbors.begin(), neighbors.end(), [](const auto &a, const auto &b) {
            return a.first > b.first;
        });
        QStringList cluster{anchor};
        for (const auto &[strength, artist] : neighbors) {
            assigned.insert(artist);
            cluster.append(artist);
            if (cluster.size() == 5)
                break;
        }
        MusicMix mix;
        for (const auto &artist : std::as_const(cluster)) {
            const auto &track = *seeds.value(artist)->track;
            const auto name = track.extra.value("artist"_L1).toString(track.author).trimmed();
            if (!name.isEmpty() && !mix.artists.contains(name))
                mix.artists.append(name);
            mix.tracks.append(shelfTrack(track));
            if (mix.tracks.size() == 4)
                break;
        }
        mixes.append(std::move(mix));
        if (mixes.size() == 3)
            break;
    }
    return mixes;
}

}

MusicShelves buildShelves(const Events &events, qint64 now, const RecommendationOptions &options) {
    MusicModel model;
    const LocalPeriod period(now);
    for (const auto &event : events)
        model.learn(event, nullptr);

    std::vector<Selection> tracks;
    tracks.reserve(model.tracks.size());
    for (const auto &plays : std::as_const(model.tracks)) {
        const auto &item = *plays.item;
        const auto key = creator(item);
        if (item.title.trimmed().isEmpty() || model.cooling(key, now, options))
            continue;
        int inBucket = 0;
        for (size_t i = 0; i < plays.used; ++i)
            inBucket += period.includes(plays.values[i]);
        tracks.push_back({&item, key, plays.values[plays.used - 1], plays.used, inBucket, plays.activation(now)});
    }

    MusicShelves shelves;
    std::sort(tracks.begin(), tracks.end(), onRepeat);
    QHash<QString, const Selection *> seeds;
    QHash<QString, const Selection *> remembered;
    std::vector<const Selection *> bucketTracks;
    for (const auto &selection : tracks) {
        if (selection.activation > 0 && shelves.onRepeat.size() < 16)
            shelves.onRepeat.append(shelfTrack(*selection.track));
        if (selection.inBucket >= 2)
            bucketTracks.push_back(&selection);
        if (selection.key.isEmpty())
            continue;
        if (!seeds.contains(selection.key))
            seeds.insert(selection.key, &selection);
        const auto prior = remembered.value(selection.key);
        if (!prior || bestRemembered(selection, *prior))
            remembered[selection.key] = &selection;
    }
    std::stable_sort(bucketTracks.begin(), bucketTracks.end(), [](const auto *a, const auto *b) {
        return a->inBucket > b->inBucket;
    });
    for (const auto *candidate : bucketTracks) {
        shelves.timeOfDay.append(shelfTrack(*candidate->track));
        if (shelves.timeOfDay.size() == 12)
            break;
    }
    auto artists = seeds.keys();
    std::sort(artists.begin(), artists.end(), [&](const auto &x, const auto &y) {
        const double a = model.artists.value(x).affinity, b = model.artists.value(y).affinity;
        return a == b ? x < y : a > b;
    });
    for (const auto &key : std::as_const(artists)) {
        const auto artist = model.artists.value(key);
        if (artist.counted >= 3 && artist.affinity >= 0.25 && artist.lastPlayed > 0 && now - artist.lastPlayed > 21 * dayMs)
            shelves.rediscover.append(shelfTrack(*remembered.value(key)->track));
        if (shelves.rediscover.size() == 12)
            break;
    }
    shelves.dailyMixes = dailyMixes(model, artists, seeds);
    return shelves;
}

}
