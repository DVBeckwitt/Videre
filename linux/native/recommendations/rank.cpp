// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2025-2026 Flow | A-EDev
// Copyright (C) 2026 Videre contributors
// Adapted from Flow Android Client (https://github.com/Flow-Tube/Flow).

#include "ranking_p.h"
#include "learning.h"
#include "words.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QJsonArray>
#include <algorithm>
#include <array>
#include <chrono>
#include <ctime>
#include <optional>
#include <utility>

namespace videre::ranking {
using namespace Qt::StringLiterals;

QString fold(const QString &text) {
    if (std::all_of(text.cbegin(), text.cend(), [](QChar c) { return c.unicode() < 128; }))
        return text.toLower().simplified();
    return text.normalized(QString::NormalizationForm_KC).toCaseFolded().simplified();
}

static int timeBucket(qint64 timestamp) {
    const auto seconds = std::chrono::floor<std::chrono::seconds>(std::chrono::milliseconds(timestamp)).count();
    if (std::in_range<std::time_t>(seconds)) {
        const auto time = static_cast<std::time_t>(seconds);
        std::tm parts{};
        if (::localtime_r(&time, &parts)) {
            const bool weekend = parts.tm_wday == 0 || parts.tm_wday == 6;
            return (weekend ? 4 : 0) + parts.tm_hour / 6;
        }
    }
    const auto local = QDateTime::fromMSecsSinceEpoch(timestamp);
    return (local.date().dayOfWeek() >= 6 ? 4 : 0) + local.time().hour() / 6;
}

LocalPeriod::LocalPeriod(qint64 now) {
    ::tzset();
    bucket = timeBucket(now);
}

bool LocalPeriod::includes(qint64 timestamp) const {
    return timeBucket(timestamp) == bucket;
}

QString genre(const MediaItem &track) {
    const auto text = fold(track.extra.value("genre"_L1).toString());
    return text == "music" ? QString{} : text;
}

static bool isMusic(Kind kind) {
    return kind == Kind::Song || kind == Kind::LocalAudio;
}

static bool isVideo(Kind kind) {
    return kind == Kind::Video || kind == Kind::LocalVideo;
}

QString creator(const MediaItem &item) {
    if (isMusic(item.kind)) {
        const auto key = item.extra.value("artistKey"_L1).toString().trimmed();
        if (!key.isEmpty())
            return key;
    }
    const auto id = item.authorId.trimmed();
    if (!id.isEmpty())
        return id;
    const auto name = fold(isMusic(item.kind) ? item.extra.value("artist"_L1).toString(item.author) : item.author);
    return name.isEmpty() ? QString() : "name:" + name;
}

namespace {

class Phrases {
    struct Phrase {
        QString key;
        QString label;
    };

    QHash<QChar, QList<Phrase>> byInitial;

    static bool wordAt(QStringView text, qsizetype pos) {
        if (pos >= text.size())
            return false;
        const auto c = text[pos];
        if (c.isHighSurrogate() && pos + 1 < text.size() && text[pos + 1].isLowSurrogate()) {
            const auto code = QChar::surrogateToUcs4(c, text[pos + 1]);
            return QChar::isLetterOrNumber(code) || QChar::isMark(code);
        }
        return c.isLetterOrNumber() || c.isMark();
    }

public:
    explicit Phrases(const QStringList &labels) {
        QSet<QString> seen;
        for (const auto &label : labels) {
            const auto key = fold(label);
            if (!key.isEmpty() && !seen.contains(key)) {
                byInitial[key.front()].append({key, label.simplified()});
                seen.insert(key);
            }
        }
        for (auto &group : byInitial) {
            std::stable_sort(group.begin(), group.end(), [](const auto &a, const auto &b) {
                return a.key.size() > b.key.size();
            });
        }
    }

    QString match(QStringView text) const {
        if (empty())
            return {};
        bool boundary = true;
        for (qsizetype index = 0; index < text.size(); ++index) {
            if (text[index].isLowSurrogate())
                continue;
            if (boundary) {
                const auto group = byInitial.constFind(text[index]);
                if (group != byInitial.cend()) {
                    for (const auto &phrase : *group) {
                        if (text.sliced(index).startsWith(phrase.key) && !wordAt(text, index + phrase.key.size()))
                            return phrase.label;
                    }
                }
            }
            boundary = !wordAt(text, index);
        }
        return {};
    }

    bool empty() const { return byInitial.isEmpty(); }
};

QString matchText(const MediaItem &item) {
    auto text = fold(item.title);
    if (isMusic(item.kind)) {
        text += '\n' + fold(item.extra.value("artist"_L1).toString(item.author));
        text += '\n' + genre(item);
    } else {
        const auto tags = item.extra.value("keywords"_L1).toArray();
        for (const auto &tag : tags)
            text += '\n' + fold(tag.toString());
    }
    return text;
}

class BlockedTopics {
public:
    explicit BlockedTopics(const RecommendationOptions &options) : literals(options.blockedTopics) {
        if (literals.empty())
            return;
        words.emplace(options.videoLanguage);
        for (const auto &label : options.blockedTopics) {
            const auto key = words->parse(label).words;
            if (key.size() == 1 && (!label.contains(' ') || key.first().contains(' ')))
                terms.insert(key.first());
        }
    }

    bool empty() const { return literals.empty(); }

    bool excludes(const MediaItem &item, const QString &text) {
        if (empty())
            return false;
        if (!literals.match(text + '\n' + fold(item.author)).isEmpty())
            return true;
        if (terms.isEmpty() || isMusic(item.kind) || item.kind == Kind::Artist)
            return false;
        if (hasTerm(item.title) || hasTerm(item.author))
            return true;
        const auto tags = item.extra.value("keywords"_L1).toArray();
        return std::any_of(tags.cbegin(), tags.cend(), [&](const auto &tag) { return hasTerm(tag.toString()); });
    }

private:
    bool hasTerm(const QString &text) {
        const auto features = words->parse(text);
        return std::any_of(features.words.cbegin(), features.words.cend(), [&](const auto &word) {
            return terms.contains(word);
        });
    }

    Phrases literals;
    std::optional<Words> words;
    QSet<QString> terms;
};

bool listed(const QSet<QString> &ids, const QString &key) {
    if (ids.isEmpty() || key.isEmpty())
        return false;
    if (ids.contains(key))
        return true;
    if (key.startsWith("artist:") || key.startsWith("uploader:"))
        return ids.contains(key.sliced(key.indexOf(':') + 1));
    return false;
}

bool suppressed(const MediaItem &item, const RecommendationOptions &options) {
    const auto &data = item.extra;
    return item.title == "[Private video]"_L1 || item.title == "[Deleted video]"_L1
        || options.hiddenIds.contains(item.id) || data.value("blocked"_L1).toBool() || data.value("hidden"_L1).toBool()
        || data.value("notInterested"_L1).toBool() || data.value("filtered"_L1).toBool() || data.value("filterHide"_L1).toBool()
        || data.value("isUpcoming"_L1).toBool() || (options.hideShorts && data.value("isShort"_L1).toBool())
        || (options.hideLive && (item.live || data.value("isLive"_L1).toBool()));
}

Events eventsFor(bool music, const Items &history, const Items &favorites, qint64 now,
                 const RecommendationOptions &options, BlockedTopics &blocked) {
    Events events;
    if (!options.learningEnabled)
        return events;
    for (const bool favorite : {false, true}) {
        const auto &items = favorite ? favorites : history;
        const auto start = events.size();
        QSet<QString> occurrences;
        for (const auto &item : items) {
            if (!(music ? isMusic(item.kind) : isVideo(item.kind)) || item.id.isEmpty()
                || suppressed(item, options) || (music && options.ignoredSongs.contains(item.id))
                || (!options.blockedCreators.isEmpty() && (listed(options.blockedCreators, creator(item))
                    || listed(options.blockedCreators, item.authorId)))
                || (!blocked.empty() && blocked.excludes(item, matchText(item))))
                continue;
            const auto eventId = item.extra.value("eventId"_L1).toString();
            if (!eventId.isEmpty()) {
                if (occurrences.contains(eventId))
                    continue;
                occurrences.insert(eventId);
            }
            const auto elapsed = item.extra.value("playedMs"_L1).toInteger(item.extra.value("positionMs"_L1).toInteger(-1));
            constexpr double backfillProgress = 0.6;
            const double fraction = item.durationMs > 0 && elapsed >= 0
                ? std::clamp(double(elapsed) / double(item.durationMs), 0.0, 1.0)
                : backfillProgress;
            const auto time = preferences::eventTime(item, now, favorite);
            const bool autoplay = !favorite && item.extra.value("source"_L1) == "autoplay";
            const auto playlist = music && !favorite ? item.extra.value("playlistId"_L1).toString() : QString{};
            if (preferences::accepts(options, time, playlist))
                events.push_back({&item, time, elapsed, fraction, favorite, autoplay, item.extra.value("skipped"_L1).toBool()});
            if (music && !favorite) {
                const auto prior = item.extra.value("musicPlays"_L1).toArray();
                constexpr qsizetype historyRing = 8;
                const bool authenticated = item.extra.value("authenticated"_L1).toBool();
                const bool isListed = item.extra.value("isListed"_L1).toBool(true);
                bool matchingContext = true;
                QSet<qint64> seen;
                const auto first = std::max<qsizetype>(0, prior.size() - historyRing);
                for (auto i = prior.size(); i > first;) {
                    const auto record = prior[--i].toObject();
                    if (record.contains("context"_L1)) {
                        const auto context = record.value("context"_L1).toObject();
                        matchingContext = context.value("id"_L1) == item.id &&
                            context.value("instanceId"_L1).toString() == item.instanceId;
                    }
                    const auto at = record.value("timeMs"_L1).toInteger();
                    const auto played = record.value("playedMs"_L1).toInteger();
                    const auto length = record.value("durationMs"_L1).toInteger();
                    if (at <= 0 || at > now || (time > 0 && at >= time) || seen.contains(at)
                        || played <= 0 || length <= 0
                        || !matchingContext || record.value("authenticated"_L1).toBool() != authenticated
                        || record.value("isListed"_L1).toBool(true) != isListed
                        || !preferences::accepts(options, at, record.value("playlistId"_L1).toString()))
                        continue;
                    seen.insert(at);
                    const auto progress = std::min(1.0, double(played) / length);
                    events.push_back({&item, at, played, progress, false, record.value("source"_L1) == "autoplay",
                                      record.value("skipped"_L1).toBool()});
                }
            }
        }
        std::reverse(events.begin() + start, events.end());
    }
    const auto earlier = [](const Event &a, const Event &b) { return a.timestamp < b.timestamp; };
    if (!std::is_sorted(events.begin(), events.end(), earlier))
        std::stable_sort(events.begin(), events.end(), earlier);
    return events;
}

struct Subscriptions {
    QSet<QString> channels;
    QSet<QString> artists;
    Items visibleChannels;
};

Subscriptions subscriptionsFor(const Items &subscriptions, const RecommendationOptions &options, BlockedTopics &blocked,
                               bool includeArtists = false) {
    Subscriptions result;
    for (const auto &item : subscriptions) {
        const QString id = item.id.isEmpty() ? item.authorId : item.id;
        if (id.isEmpty() || suppressed(item, options) || listed(options.blockedCreators, id)
            || (!blocked.empty() && blocked.excludes(item, fold(item.title))))
            continue;
        if (item.kind == Kind::Artist || item.extra.value("isMusic"_L1).toBool())
            result.artists.insert(id);
        if (item.kind != Kind::Artist)
            result.channels.insert(id);
        if (item.kind != Kind::Artist || includeArtists)
            result.visibleChannels.append(item);
    }
    return result;
}

void seenGate(Order &videos, qint64 now, const RecommendationOptions &options) {
    if (!options.learningEnabled || options.impressions.isEmpty())
        return;
    const auto seen = [&](const Pick *row, qint64 window) {
        const auto last = options.impressions.value(row->item->id, -1);
        return last >= 0 && last <= now && now - last < window;
    };
    std::erase_if(videos, [&](const Pick *row) {
        return options.impressionCounts.value(row->item->id) >= 2 && seen(row, 60 * hourMs);
    });
    constexpr size_t minimumPool = 25;
    constexpr auto minimumResults = 10;
    const auto fresh = [&](const Pick *row) { return !seen(row, 6 * hourMs); };
    if (videos.size() >= minimumPool && std::count_if(videos.begin(), videos.end(), fresh) >= minimumResults)
        std::erase_if(videos, [&](const Pick *row) { return !fresh(row); });
}

void orderByExposure(Order &order, qint64 now, bool music, const RecommendationOptions &options) {
    const auto variety = music ? options.musicVariety : MusicVariety::Balanced;
    if (variety == MusicVariety::Balanced && options.currentIds.isEmpty()
        && (options.impressions.isEmpty() || !options.learningEnabled))
        return;
    struct Bucket {
        Order preferred;
        Order other;
    };
    std::array<Bucket, 4> buckets;
    for (auto *row : order) {
        const auto &id = row->item->id;
        const qint64 last = options.impressions.value(id, -1);
        const bool seen = options.learningEnabled && last >= 0 && last <= now && now - last < 48 * hourMs;
        auto &bucket = buckets[row->cooldown ? 3 : options.currentIds.contains(id) ? 2 : seen ? 1 : 0];
        const bool prefer = row->cooldown || variety == MusicVariety::Balanced
            || row->familiar == (variety == MusicVariety::Familiar);
        (prefer ? bucket.preferred : bucket.other).push_back(row);
    }
    order.clear();
    for (const auto &bucket : buckets) {
        Order mixed;
        auto first = bucket.preferred.begin();
        auto other = bucket.other.begin();
        for (size_t slot = 0; slot < bucket.preferred.size() + bucket.other.size(); ++slot) {
            const bool prefer = other == bucket.other.end() || (first != bucket.preferred.end() && slot % 3 != 2);
            mixed.push_back(prefer ? *first++ : *other++);
        }
        if (music)
            spreadArtists(order, mixed, options.musicSurface == MusicSurface::Radio ? 1 : 2);
        else
            order.insert(order.end(), mixed.begin(), mixed.end());
    }
}

MediaItem withReason(const Pick &row) {
    const bool music = isMusic(row.item->kind);
    const auto explain = [&](const char *signal, const char *reason) {
        auto item = *row.item;
        item.extra["recommendationSignal"_L1] = QLatin1String(signal);
        auto label = QCoreApplication::translate("Recommendations", reason);
        if (row.signal == Signal::Interest || row.signal == Signal::Topic)
            label = label.arg(row.interest);
        item.extra["recommendationReason"_L1] = label;
        item.extra["recommendationScore"_L1] = row.score;
        return item;
    };
    switch (row.signal) {
    case Signal::Discovery:
        return explain("discovery", music ? "A new artist to explore" : "Explore from available videos");
    case Signal::Subscription:
        return explain("subscription", music ? "From a music creator you follow" : "From a creator you follow");
    case Signal::Interest: return explain("interest", "Related to %1");
    case Signal::Topic: return explain("topic", "Related to %1");
    case Signal::History:
        return explain("history", music ? "An artist you have listened to or liked" : "From a creator you have enjoyed");
    case Signal::Feedback: return explain("feedback", "Lower priority after your feedback");
    case Signal::Repeat: return explain("repeat", "A song you have listened to or liked");
    case Signal::Genre: return explain("genre", "A genre from your listens or likes");
    case Signal::RelatedArtist: return explain("related", "An artist linked to others you listen to or like");
    case Signal::EarlySkip: return explain("skip", "You skipped this song early more than once");
    case Signal::Saved: return explain("saved", "A song you saved");
    case Signal::Playlist: return explain("playlist", "A song you added to a playlist");
    case Signal::SavedArtist: return explain("savedArtist", "An artist whose music you saved");
    case Signal::PlaylistArtist: return explain("playlistArtist", "An artist you added to a playlist");
    case Signal::Search: return explain("search", "Matches your recent Music searches");
    }
    Q_UNREACHABLE();
}

struct Preferences {
    const Subscriptions &follows;
    const QSet<QString> &watched;
    Phrases chosen;
    Phrases imported;
};

QString starterMatch(const MediaItem &item, const QList<StarterArtist> &artists) {
    if (artists.isEmpty())
        return {};
    const auto credits = item.extra.value("artistCredits"_L1).toArray();
    for (const auto &artist : artists) {
        if (!artist.id.isEmpty()) {
            if (item.authorId == artist.id)
                return artist.name;
            for (const auto &credit : credits)
                if (credit.toObject().value("id"_L1).toString() == artist.id)
                    return artist.name;
        } else {
            const auto key = preferences::artistKey(artist.name);
            if (preferences::artistKey(item.extra.value("artist"_L1).toString(item.author)) == key)
                return artist.name;
            for (const auto &credit : credits)
                if (preferences::artistKey(credit.toObject().value("name"_L1).toString()) == key)
                    return artist.name;
        }
    }
    return {};
}

std::vector<Pick> eligiblePicks(const Items &candidates, const RecommendationOptions &options,
                                BlockedTopics &blocked, const Preferences *preferences = nullptr) {
    struct Domain {
        QSet<QString> rejected;
        QSet<QString> seen;
    };
    Domain videos, music;
    std::vector<Pick> picks;
    picks.reserve(candidates.size());
    for (const auto &item : candidates) {
        const bool track = isMusic(item.kind);
        if ((!track && !isVideo(item.kind)) || item.id.trimmed().isEmpty())
            continue;
        auto &domain = track ? music : videos;
        if (suppressed(item, options)) {
            domain.rejected.insert(item.id);
            continue;
        }
        if (item.title.trimmed().isEmpty())
            continue;
        const auto key = preferences || !options.blockedCreators.isEmpty() ? creator(item) : QString{};
        const bool followed = preferences && (listed(track ? preferences->follows.artists : preferences->follows.channels, key)
            || item.extra.value("isSubscribed"_L1).toBool());
        QString text;
        if (!blocked.empty() || (preferences && (!preferences->chosen.empty() || !preferences->imported.empty())))
            text = matchText(item);
        if (listed(options.blockedCreators, key)
            || listed(options.blockedCreators, item.authorId)
            || (!track && preferences && (preferences->watched.contains(item.id) || (options.hideSubscribedVideos && followed)))
            || blocked.excludes(item, text)) {
            domain.rejected.insert(item.id);
            continue;
        }
        if (domain.seen.contains(item.id))
            continue;
        domain.seen.insert(item.id);
        auto label = preferences && track ? starterMatch(item, options.starterArtists) : QString{};
        if (label.isEmpty() && preferences)
            label = preferences->chosen.match(text);
        double boost = track ? 0.4 : 0.15;
        if (preferences && label.isEmpty()) {
            label = preferences->imported.match(text);
            boost *= 0.5;
        }
        picks.push_back({&item, key, label, label.isEmpty() ? 0.0 : boost, followed});
    }
    if (!music.rejected.isEmpty() || !videos.rejected.isEmpty()) {
        std::erase_if(picks, [&](const Pick &pick) {
            const auto &domain = isMusic(pick.item->kind) ? music : videos;
            return domain.rejected.contains(pick.item->id);
        });
    }
    return picks;
}

}

Items rank(const Items &candidates, const Items &history, const Items &favorites,
           const Items &subscriptions, const QStringList &interests, int limit,
           const RecommendationOptions &options) {
    if (limit <= 0 || candidates.isEmpty())
        return {};
    const qint64 now = options.nowMs < 0 ? QDateTime::currentMSecsSinceEpoch() : options.nowMs;
    BlockedTopics blocked(options);
    const auto follows = subscriptionsFor(subscriptions, options, blocked);
    QSet<QString> watched;
    if (options.learningEnabled && options.hideWatchedVideos) {
        for (const auto &item : history) {
            if (isVideo(item.kind))
                watched.insert(item.id);
        }
    }

    const Preferences preferences{follows, watched, Phrases(interests), Phrases(options.subscriptionInterests)};
    auto picks = eligiblePicks(candidates, options, blocked, &preferences);
    Order videos, music;
    for (auto &pick : picks)
        (isMusic(pick.item->kind) ? music : videos).push_back(&pick);

    seenGate(videos, now, options);
    if (!videos.empty()) {
        const auto events = eventsFor(false, history, favorites, now, options, blocked);
        rankVideos(videos, events, follows.visibleChannels, interests, now, options);
        orderByExposure(videos, now, false, options);
    }
    if (!music.empty()) {
        rankMusic(music, eventsFor(true, history, favorites, now, options, blocked), now, options);
        orderByExposure(music, now, true, options);
    }

    Items result;
    result.reserve(std::min<size_t>(limit, music.size() + videos.size()));
    auto track = music.begin();
    auto video = videos.begin();
    for (const auto &pick : picks) {
        if (result.size() == limit)
            break;
        if (isMusic(pick.item->kind)) {
            if (track != music.end())
                result.append(withReason(**track++));
        } else if (video != videos.end()) {
            result.append(withReason(**video++));
        }
    }
    return result;
}

}

namespace videre {

Items filterRecommendations(const Items &candidates, const RecommendationOptions &options) {
    if (candidates.isEmpty())
        return {};
    ranking::BlockedTopics blocked(options);
    const auto picks = ranking::eligiblePicks(candidates, options, blocked);
    Items result;
    result.reserve(picks.size());
    for (const auto &pick : picks) {
        auto item = *pick.item;
        for (const auto key : {"recommendationReason", "recommendationSignal", "recommendationScore"})
            item.extra.remove(QLatin1String(key));
        result.append(std::move(item));
    }
    return result;
}

MusicShelves musicShelves(const Items &history, const Items &favorites, const RecommendationOptions &options) {
    if (!options.learningEnabled)
        return {};
    const auto now = options.nowMs < 0 ? QDateTime::currentMSecsSinceEpoch() : options.nowMs;
    ranking::BlockedTopics blocked(options);
    const auto events = ranking::eventsFor(true, history, favorites, now, options, blocked);
    return ranking::buildShelves(events, now, options);
}

static bool canSuggest(const QString &text) {
    const auto key = ranking::fold(text);
    return !key.isEmpty() && !key.contains('@') && !key.contains('\\') && !key.contains(":/")
        && !key.startsWith("file:") && !key.startsWith('/') && !key.contains(" /")
        && !key.contains("~/") && !key.contains("./");
}

static Items publicChannels(const Items &subscriptions, const RecommendationOptions &options,
                            ranking::BlockedTopics &blocked, bool includeArtists = false) {
    auto channels = ranking::subscriptionsFor(subscriptions, options, blocked, includeArtists).visibleChannels;
    QSet<QString> seenChannels, seenArtists;
    channels.removeIf([&](const MediaItem &item) {
        if ((item.kind != Kind::Channel && !(includeArtists && item.kind == Kind::Artist)) ||
            !item.isPublic || preferences::restrictedSuggestion(item) || !preferences::validChannel(item.id))
            return true;
        auto &seen = item.kind == Kind::Artist ? seenArtists : seenChannels;
        if (seen.contains(item.id))
            return true;
        seen.insert(item.id);
        return false;
    });
    return channels;
}

Items eligibleVideoSubscriptions(const Items &subscriptions, const RecommendationOptions &options) {
    if (!options.learningEnabled)
        return {};
    ranking::BlockedTopics blocked(options);
    return publicChannels(subscriptions, options, blocked);
}

Items eligibleMusicSubscriptions(const Items &subscriptions, const RecommendationOptions &options) {
    if (!options.learningEnabled)
        return {};
    ranking::BlockedTopics blocked(options);
    return publicChannels(subscriptions, options, blocked, true);
}

QStringList videoDiscoveryQueries(const Items &history, const Items &favorites, const Items &subscriptions,
                                  const QStringList &interests, const RecommendationOptions &options) {
    if (!options.learningEnabled)
        return {};
    const auto now = options.nowMs < 0 ? QDateTime::currentMSecsSinceEpoch() : options.nowMs;
    ranking::BlockedTopics blocked(options);
    auto channels = publicChannels(subscriptions, options, blocked);
    channels.removeIf([](const MediaItem &item) { return !canSuggest(item.title); });
    auto events = ranking::eventsFor(false, history, favorites, now, options, blocked);
    std::erase_if(events, [](const auto &event) {
        const auto &item = *event.item;
        return item.kind != Kind::Video || !item.isPublic || preferences::restrictedSuggestion(item) ||
               !canSuggest(item.title);
    });
    const auto learned = ranking::discoverTopics(events, channels, options);
    const auto rotate = [now](QStringList terms) {
        if (!terms.isEmpty()) {
            const auto offset = now / ranking::hourMs % terms.size();
            std::rotate(terms.begin(), terms.begin() + offset, terms.end());
        }
        return terms;
    };
    const std::array sources{rotate(interests), rotate(options.subscriptionInterests), learned};
    const auto count = std::max({sources[0].size(), sources[1].size(), sources[2].size()});
    QSet<QString> seen;
    QStringList queries;
    for (qsizetype index = 0; index < count; ++index) {
        for (const auto &source : sources) {
            if (index >= source.size())
                continue;
            const auto query = source[index].simplified();
            const auto key = ranking::fold(query);
            if (query.size() > 80 || seen.contains(key) || !canSuggest(query))
                continue;
            MediaItem label;
            label.title = query;
            if (blocked.excludes(label, key))
                continue;
            queries.append(query);
            seen.insert(key);
            if (queries.size() == 6)
                return queries;
        }
    }
    return queries;
}

Items rankRecommendations(const Items &candidates, const Items &history, const Items &favorites,
                          const Items &subscriptions, const QStringList &interests, int limit) {
    return rankRecommendations(candidates, history, favorites, subscriptions, interests, limit, {});
}

Items rankRecommendations(const Items &candidates, const Items &history, const Items &favorites,
                          const Items &subscriptions, const QStringList &interests, int limit,
                          const RecommendationOptions &options) {
    return ranking::rank(candidates, history, favorites, subscriptions, interests, limit, options);
}

}
