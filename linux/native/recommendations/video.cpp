// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2025-2026 Flow | A-EDev
// Copyright (C) 2026 Videre contributors
// Adapted from Flow Android Client (https://github.com/Flow-Tube/Flow).

#include "ranking_p.h"
#include "words.h"

#include <QCache>
#include <QJsonArray>
#include <algorithm>
#include <cmath>
#include <deque>

namespace videre::ranking {
using namespace Qt::StringLiterals;
namespace {

using Topics = QMap<QString, double>;
using Pair = std::pair<QString, QString>;

constexpr int coldThreshold = 30;
constexpr double watchRate = 0.15;
constexpr int momentumWindow = 10;

void normalize(Topics &topics) {
    double sum = 0;
    for (const auto weight : std::as_const(topics))
        sum += weight * weight;
    if (sum > 0) {
        const auto magnitude = std::sqrt(sum);
        for (double &weight : topics)
            weight /= magnitude;
    }
}

QString strongest(const Topics &topics) {
    double max = 0;
    QString best;
    for (auto it = topics.cbegin(); it != topics.cend(); ++it) {
        if (it.value() > max) {
            best = it.key();
            max = it.value();
        }
    }
    return best;
}

struct Documents {
    QSet<QString> ids;
    QHash<QString, int> frequencies;

    QCache<QString, Phrasing> tags;

    const Phrasing &tag(Words &words, const QString &text) {
        if (const auto *existing = tags.object(text))
            return *existing;
        auto *parsed = new Phrasing(words.parse(text));
        tags.insert(text, parsed);
        return *parsed;
    }

    void record(const QString &id, const Phrasing &title, const QStringList &phrases) {
        if (ids.contains(id))
            return;
        ids.insert(id);
        QSet<QString> keys(title.words.cbegin(), title.words.cend());
        for (const auto &phrase : phrases)
            keys.insert(phrase);
        for (const auto &key : std::as_const(keys))
            ++frequencies[key];
    }

    bool isPhrase(const QString &phrase) const {
        if (Words::compound(phrase))
            return true;
        const auto count = frequencies.value(phrase);
        if (ids.size() < 10 || count < 3 || phrase.count(' ') != 1)
            return false;
        const double total = ids.size();
        if (count >= total)
            return true;
        const auto start = std::max(count, frequencies.value(phrase.section(' ', 0, 0)));
        const auto end = std::max(count, frequencies.value(phrase.section(' ', 1, 1)));
        return std::log(count * total / (double(start) * end)) / -std::log(count / total) >= 0.5;
    }

    double weight(const QString &key, double base) const {
        if (ids.size() < coldThreshold)
            return base;
        const double frequency = frequencies.value(key);
        const double weight = std::log1p(ids.size() / (frequency + 1)) / std::log1p(ids.size());
        return base * std::clamp(weight, 0.15, 1.0);
    }
};

struct Profile {
    Topics topics;
    double duration = 0.5;
    double pacing = 0.5;
    double complexity = 0.5;
};

struct Features : Profile {
    QSet<QString> title;
    QSet<QString> formats;
    QString primary;
};

Features features(const MediaItem &item, Words &words, Documents &docs, bool learn) {
    Features result;
    const auto title = words.parse(item.title.left(1000));
    result.title = QSet<QString>(title.words.cbegin(), title.words.cend());
    result.formats = title.formats;
    const auto tags = item.extra.value("keywords"_L1).toArray();
    QSet<QString> tagged;
    for (qsizetype i = 0; i < std::min<qsizetype>(tags.size(), 15); ++i) {
        const auto tag = tags[i].toString();
        if (tag.size() < 3 || tag.size() > 40)
            continue;
        const auto &parsed = docs.tag(words, tag);
        result.formats.unite(parsed.formats);
        if (parsed.words.size() > 1 && parsed.words.size() <= 3)
            tagged.insert(parsed.words.join(' '));
        for (const auto &key : parsed.words)
            result.topics[key] += docs.weight(key, result.title.contains(key) ? 0.65 : 0.10);
    }
    QSet<QString> claimed;
    const auto phrases = title.phrases();
    for (const auto &phrase : phrases) {
        if (!tagged.contains(phrase) && !docs.isPhrase(phrase))
            continue;
        result.topics[phrase] = docs.weight(phrase, 1.2);
        for (const auto &part : phrase.split(' '))
            claimed.insert(part);
    }
    static const QSet<QString> modifiers{"pro", "max", "ultra", "plus", "mini"};
    for (const auto &word : title.words) {
        if (!claimed.contains(word) && !modifiers.contains(word))
            result.topics[word] += docs.weight(word, 0.5);
    }
    if (item.description.size() >= 20) {
        const auto summary = item.description.left(4000).section('\n', 0, 4);
        int remaining = 15;
        for (const auto &line : summary.split('\n')) {
            if (line.size() < 15 || line.contains("://") || line.contains('@'))
                continue;
            const auto details = words.parse(line);
            for (const auto &word : details.words) {
                result.topics[word] += docs.weight(word, 0.2);
                if (--remaining == 0)
                    break;
            }
            if (remaining == 0)
                break;
        }
    }
    if (learn)
        docs.record(item.id, title, phrases);
    normalize(result.topics);
    result.primary = strongest(result.topics);
    const auto seconds = item.durationMs > 0 ? item.durationMs / 1000 : item.live ? 3600 : 300;
    result.duration = std::min(1.0, std::log1p(seconds) / std::log1p(7200.0));
    result.pacing = Words::pacing(item.title.left(1000).toLower(), item.extra.value("isShort"_L1).toBool());
    const auto raw = item.title.left(1000).split(' ', Qt::SkipEmptyParts);
    double length = 0;
    int count = 0;
    for (const auto &word : raw) {
        if (word.size() > 1) {
            length += word.size();
            ++count;
        }
    }
    const double average = count > 0 ? length / count : 4.0;
    const bool chapters = item.extra.value("chapters"_L1).toArray().size() >= 3;
    result.complexity = std::min(0.4, item.title.size() / 80.0) + std::min(0.4, average / 8.0)
        + (chapters ? 0.2 : 0);
    return result;
}

struct Horizon {
    double saturation;
    double halfLife;
    qsizetype capacity;
    Profile profile{};
    double scale = 1.0;

    void trim() {
        auto keys = profile.topics.keys();
        std::partial_sort(keys.begin(), keys.begin() + capacity, keys.end(), [&](const auto &a, const auto &b) {
            const auto x = profile.topics.value(a);
            const auto y = profile.topics.value(b);
            return x == y ? a < b : x > y;
        });
        for (qsizetype i = capacity; i < keys.size(); ++i)
            profile.topics.remove(keys[i]);
    }

    void learn(const Features &video, double rate) {
        // Store -log(1 - weight). Exponential decay then touches only terms in this event.
        const double strength = rate / watchRate;
        if (strength > 0)
            scale *= std::exp2(-strength / halfLife);
        if (scale < 1e-12) {
            for (auto &value : profile.topics)
                value *= scale;
            scale = 1;
        }
        for (auto it = video.topics.cbegin(); it != video.topics.cend(); ++it) {
            if (strength > 0) {
                profile.topics[it.key()] += strength * it.value() / (saturation * scale);
            } else {
                const double weight = -std::expm1(-profile.topics.value(it.key()) * scale);
                const double adjusted = weight + rate * std::max(0.3, std::pow(weight, 2.5));
                if (adjusted <= 0)
                    profile.topics.remove(it.key());
                else
                    profile.topics[it.key()] = -std::log1p(-adjusted) / scale;
            }
        }
        if (profile.topics.size() > 2 * capacity)
            trim();
        const auto update = [rate](double &current, double target) {
            const double remaining = 1.0 - current;
            current = std::clamp(current + (target - current) * rate * remaining * remaining, 0.0, 1.0);
        };
        update(profile.duration, video.duration);
        update(profile.pacing, video.pacing);
        update(profile.complexity, video.complexity);
    }

    void prepare() {
        if (profile.topics.size() > capacity)
            trim();
        for (auto &value : profile.topics)
            value = -std::expm1(-value * scale);
        normalize(profile.topics);
    }
};

struct Similarity {
    double topics = 0;
    double score = 0;
    QString match;
};

Similarity similarity(const Profile &profile, const Features &candidate, bool cold) {
    Similarity result;
    if (profile.topics.isEmpty())
        return result;
    double strongest = 0;
    for (auto it = candidate.topics.cbegin(); it != candidate.topics.cend(); ++it) {
        const double dot = it.value() * profile.topics.value(it.key());
        result.topics += dot;
        if (dot > strongest) {
            strongest = dot;
            result.match = it.key();
        }
    }
    const double scalars = 0.1 * (3.0 - std::abs(profile.duration - candidate.duration)
                                      - std::abs(profile.pacing - candidate.pacing)
                                      - std::abs(profile.complexity - candidate.complexity));
    if (result.topics > 0)
        result.score = 0.7 * result.topics + scalars;
    else if (!cold)
        result.score = scalars * 0.3;
    return result;
}

double learningRate(const Event &event) {
    if (event.favorite)
        return 0.30;
    if (event.item->extra.value("disliked"_L1).toBool())
        return -0.40;
    if (event.elapsed == 0)
        return 0;
    if (event.skipped && event.fraction < 0.20)
        return event.elapsed >= 10'000 ? -0.15 : 0;
    const double minutes = event.item->durationMs * event.fraction / 60'000.0;
    return watchRate * event.fraction + std::log1p(std::max(0.0, minutes)) / std::log1p(60.0) * 0.08;
}

QString category(const MediaItem &item) {
    return fold(item.extra.value("category"_L1).toString(item.extra.value("genre"_L1).toString()));
}

struct CoWatch {
    struct Edge {
        int count = 0;
        double weight = 0;
    };
    QHash<Pair, Edge> edges;
    QHash<QString, double> neighbors;
    QSet<QString> sources;

    void record(const MediaItem &item, qint64 then, qint64 now) {
        if (item.authorId.isEmpty() || sources.contains(item.id))
            return;
        const auto related = item.extra.value("relatedChannels"_L1).toArray();
        if (related.isEmpty())
            return;
        sources.insert(item.id);
        const double decay = then > 0 ? std::exp2(-double(now - then) / (45 * dayMs)) : 1.0;
        QSet<QString> seen;
        for (const auto &id : related) {
            const auto other = id.toString();
            if (other.isEmpty() || other == item.authorId || seen.contains(other))
                continue;
            seen.insert(other);
            auto &edge = edges[std::minmax(item.authorId, other)];
            ++edge.count;
            edge.weight += decay;
            if (seen.size() >= 10)
                break;
        }
    }

    void prepare(const QHash<QString, double> &channels) {
        for (auto it = edges.cbegin(); it != edges.cend(); ++it) {
            const auto &[a, b] = it.key();
            const bool watchedA = channels.value(a) > 0.5;
            const bool watchedB = channels.value(b) > 0.5;
            if (it->count < 2 && !(watchedA && watchedB))
                continue;
            const auto weight = std::min(1.0, it->weight / 2.0);
            if (watchedA)
                neighbors[b] = std::max(neighbors.value(b), weight);
            if (watchedB)
                neighbors[a] = std::max(neighbors.value(a), weight);
        }
    }
};

struct VideoModel {
    Horizon global{30, 600, 300};
    Horizon recent{3, 25, 60};
    Horizon context{30, 600, 100};
    Horizon shorts{30, 600, 300};
    QHash<QString, double> channels;
    QHash<QString, double> categories;
    QHash<QString, double> formats;
    QHash<QString, double> watched;
    QHash<QString, int> session;
    QHash<QString, QPair<int, int>> evidence;
    std::deque<QString> momentum;
    Documents docs;
    CoWatch coWatch;
    int interactions = 0;
    int contextCount = 0;
    int sessionCount = 0;
    double categoryCount = 0;

    void learn(const Event &event, Words &words, const LocalPeriod &period, qint64 now) {
        const auto rate = learningRate(event);
        if (rate == 0)
            return;
        const auto &item = *event.item;
        const auto key = creator(item);
        const auto data = features(item, words, docs, rate > 0);
        ++interactions;
        const bool isShort = item.extra.value("isShort"_L1).toBool();
        const double adjusted = isShort ? rate * 0.01 : rate;
        global.learn(data, adjusted);
        recent.learn(data, adjusted);
        if (isShort)
            shorts.learn(data, rate);
        if (event.timestamp > 0 && period.includes(event.timestamp)) {
            context.learn(data, adjusted);
            ++contextCount;
        }
        if (!key.isEmpty()) {
            const auto current = channels.value(key, 0.5);
            channels[key] = item.extra.value("disliked"_L1).toBool()
                ? current * 0.5 : current * 0.95 + (rate > 0 ? 0.05 : 0);
        }
        if (rate > 0 && (event.favorite || event.fraction >= 0.40)) {
            coWatch.record(item, event.timestamp, now);
            const auto value = category(item);
            if (!value.isEmpty()) {
                ++categories[value];
                if (++categoryCount > 400) {
                    categoryCount *= 0.5;
                    for (auto &count : categories)
                        count *= 0.5;
                }
            }
        }
        if (!event.favorite && rate > 0)
            watched[item.id] = std::max(watched.value(item.id), event.fraction);
        if (rate > 0 && !isShort && !data.formats.isEmpty()) {
            for (auto it = formats.begin(); it != formats.end(); ++it) {
                if (!data.formats.contains(it.key()))
                    it.value() *= 0.99;
            }
            for (const auto &format : data.formats)
                formats[format] = formats.value(format) * 0.9 + 0.1;
        }
        if (!data.primary.isEmpty()) {
            auto &counts = evidence[data.primary];
            ++(rate > 0 ? counts.first : counts.second);
            if (event.timestamp > 0 && now - event.timestamp < 2 * hourMs) {
                ++sessionCount;
                if (rate > 0)
                    ++session[data.primary];
                momentum.push_back(rate > 0 ? data.primary : QString{});
                if (momentum.size() > momentumWindow)
                    momentum.pop_front();
            }
        }
    }

    void prepare(const Items &subscriptions, Words &words) {
        global.prepare();
        recent.prepare();
        context.prepare();
        shorts.prepare();
        coWatch.prepare(channels);
        auto &taste = global.profile.topics;
        if (interactions <= 5 || taste.isEmpty()) {
            QHash<QString, int> counts;
            for (const auto &channel : subscriptions) {
                for (const auto &key : words.parse(channel.title.left(300)).words)
                    ++counts[key];
            }
            for (auto it = counts.cbegin(); it != counts.cend(); ++it)
                taste[it.key()] = std::max(taste.value(it.key()), std::min(0.29, it.value() * 0.25));
            normalize(taste);
        }
        if (!recent.profile.topics.isEmpty()) {
            for (auto &value : taste)
                value *= 0.75;
            const auto &terms = recent.profile.topics;
            for (auto it = terms.cbegin(); it != terms.cend(); ++it)
                taste[it.key()] += it.value() * 0.25;
            normalize(taste);
        }
    }
};

qint64 ageDays(const MediaItem &item, qint64 now) {
    const auto publishedMs = item.extra.value("publishedMs"_L1).toInteger();
    if (publishedMs > 0 && publishedMs <= now)
        return (now - publishedMs) / dayMs;
    const auto published = item.extra.value("published"_L1).toInteger();
    if (published > 0 && published <= now / 1000)
        return (now - published * 1000) / dayMs;
    return -1;
}

double ageFactor(qint64 days, bool live) {
    if (live || days == 0)
        return 1.15;
    if (days < 0)
        return 0.85;
    if (days < 7)
        return 1.12;
    if (days < 30)
        return 1.08;
    if (days < 365)
        return std::max(0.75, 1.0 / (1.0 + 0.08 * (days / 30)));
    return 1.0 / (1.0 + 0.35 * (days / 365));
}

double channelSignal(const Pick &row, const VideoModel &model, qint64 age, bool isShort) {
    double signal = 0;
    if (row.followed) {
        const double fresh = age <= 0 ? 2.0 : age <= 2 ? 1.5 : age >= 7 && age < 14 ? 1.2 : 1.0;
        signal = std::min(0.30, 0.15 * fresh * (isShort ? 1.5 : 1.0));
    }
    if (model.channels.contains(row.creator)) {
        const double quality = 1.0 / (1.0 + std::exp(-8.0 * (model.channels.value(row.creator) - 0.35)));
        signal += 0.05 + 0.95 * quality - 0.7801;
    }
    return signal;
}

double engagement(qint64 views, qint64 likes, qint64 age, bool cold) {
    if (views < 1000 || likes <= 0)
        return 1;
    const double rate = double(likes) / views;
    const double floor = cold ? 0.02 : 0.01;
    if (views > (cold ? 10'000 : 50'000) && age > 0 && rate < floor)
        return 0.2 + 0.8 * rate / floor;
    return 1.0 + std::min(rate, 0.05);
}

double impressionFactor(const Pick &row, qint64 now, size_t count, const RecommendationOptions &options) {
    if (!options.learningEnabled)
        return 1;
    const auto last = options.impressions.value(row.item->id, -1);
    if (last < 0 || last > now)
        return 1;
    const auto hours = (now - last) / hourMs;
    const double factor = hours < 2 ? 0.05 : hours < 8 ? 0.15 : hours < 24 ? 0.35
        : hours < 72 ? 0.60 : hours < 168 ? 0.80 : hours < 336 ? 0.92 : 1.0;
    const int shows = options.impressionCounts.value(row.item->id, 1);
    const double repeated = shows >= 5 ? 0.7 : shows >= 3 ? 0.85 : 1;
    const double scarcity = count < 10 ? 0.4 : count < 25 ? 0.7 : 1;
    return 1.0 - (1.0 - factor * repeated) * scarcity;
}

double categoryFactor(const VideoModel &model, const Pick &row) {
    if (row.followed || row.preference > 0 || model.categoryCount < 20)
        return 1;
    const auto id = category(*row.item);
    if (id.isEmpty())
        return 1;
    const double share = model.categories.value(id) / model.categoryCount;
    const double specificity = id == "people & blogs" ? 0.3 : id == "entertainment" ? 0.5 : 1.0;
    return 1.0 - 0.35 * specificity * (1.0 - std::min(share / 0.10, 1.0));
}

double rewatchFactor(const MediaItem &item, double progress) {
    if (progress > 0.5 && item.durationMs <= 480'000
        && (item.extra.value("isArtTrack"_L1).toBool() || category(item) == "music"))
        return 1;
    return progress > 0.85 ? 0.02 : progress > 0.50 ? 0.3 : progress > 0.15 ? 0.7 : 1.0;
}

double ramp(double value) {
    return std::clamp(value, 0.0, 1.0);
}

struct RankedVideo {
    Pick *row;
    QSet<QString> title;
    QString primary;
    bool unrelated;
};

RankedVideo scoreVideo(Pick &row, Features video, const VideoModel &model, const Words &words,
                       size_t pool, qint64 now, const RecommendationOptions &options) {
    const auto &item = *row.item;
    const bool cold = model.interactions < coldThreshold;
    const bool isShort = item.extra.value("isShort"_L1).toBool();
    const auto global = similarity(model.global.profile, video, cold);
    const auto context = similarity(model.context.profile, video, cold);
    double personality = global.score;
    if (isShort && !model.shorts.profile.topics.isEmpty())
        personality = 0.4 * personality + 0.6 * similarity(model.shorts.profile, video, cold).score;
    const double t = ramp((personality - 0.08) / 0.1);
    const double novelty = (cold ? 1 : t * t * (3 - 2 * t)) * (1.0 - personality);
    const double contextWeight = 0.4 * ramp(model.contextCount / 30.0);
    double score = personality * (0.8 - contextWeight) + context.score * contextWeight + novelty * 0.20;
    const auto age = ageDays(item, now);
    double form = 0;
    for (const auto &format : std::as_const(video.formats))
        form = std::max(form, model.formats.value(format));
    score += form * 0.04 + channelSignal(row, model, age, isShort);
    score += model.coWatch.neighbors.value(row.creator) * 0.04;
    score += 0.1 * ramp((novelty - 0.4) / 0.4) * ramp((context.score - 0.3) / 0.4);
    const auto views = item.extra.value("viewCount"_L1).toInteger();
    const auto likes = item.extra.value("likeCount"_L1).toInteger();
    if (cold && views > 0)
        score += std::log10(1.0 + views) * 0.005;
    score *= engagement(views, likes, age, cold);
    const double freshness = ageFactor(age, item.live || item.extra.value("isLive"_L1).toBool());
    score *= row.followed || views >= 5'000'000 ? (freshness + 1.0) / 2.0 : freshness;
    score *= categoryFactor(model, row);
    const double curiosity = std::abs(model.global.profile.complexity - video.complexity);
    score += 0.1 * ramp((curiosity - 0.2) / 0.3) * ramp((personality - 0.5) / 0.3);
    score *= std::max(0.15, std::exp(-0.16 * model.session.value(video.primary)));
    if (model.sessionCount > 20)
        score *= 1.0 + (1.0 - personality) * 0.15;
    score += row.preference;
    score *= rewatchFactor(item, model.watched.value(item.id));
    if (!row.followed && model.interactions >= 80)
        score *= personality < 0.05 ? 0.15 : personality < 0.10 ? 0.4 : 1.0;
    score *= impressionFactor(row, now, pool, options);
    if (!video.primary.isEmpty()) {
        const auto count = std::count(model.momentum.begin(), model.momentum.end(), video.primary);
        if (count >= 3)
            score += 0.08 * count / momentumWindow * ramp((1.0 - personality) / 0.4);
        if (!cold) {
            const auto counts = model.evidence.value(video.primary);
            const double alpha = 1.0 + counts.first, beta = 1.0 + counts.second;
            const double total = alpha + beta;
            const double uncertainty = std::sqrt(alpha * beta / (total * total * (total + 1.0)));
            score += std::min(0.08, 0.28 * uncertainty * 0.6);
        }
    }
    row.score = score;
    if (row.followed) {
        row.signal = Signal::Subscription;
    } else if (row.preference > 0) {
        row.signal = Signal::Interest;
    } else if (!global.match.isEmpty()) {
        row.interest = words.display(global.match);
        row.signal = Signal::Topic;
    } else if (model.channels.value(row.creator) > 0.5) {
        row.signal = Signal::History;
    }
    const bool unrelated = !cold && row.preference == 0 && !row.followed
        && model.channels.value(row.creator) < 0.6 && global.topics < 0.002;
    return {&row, std::move(video.title), std::move(video.primary), unrelated};
}

bool similar(const QSet<QString> &a, const QSet<QString> &b, double threshold) {
    if (a.isEmpty() || b.isEmpty())
        return false;
    if (a.size() > b.size())
        return similar(b, a, threshold);
    const auto overlap = std::count_if(a.cbegin(), a.cend(), [&](const auto &token) { return b.contains(token); });
    return overlap > threshold * (a.size() + b.size() - overlap);
}

void diversify(std::vector<RankedVideo> &batch, Order &order) {
    std::stable_sort(batch.begin(), batch.end(), [](const auto &a, const auto &b) {
        return a.row->score > b.row->score;
    });
    QSet<QString> topics;
    for (const auto &candidate : std::as_const(batch)) {
        if (!candidate.primary.isEmpty())
            topics.insert(candidate.primary);
    }
    const int cap = topics.size() <= 2 ? 6 : topics.size() <= 4 ? 4 : 3;
    QSet<QString> channels;
    QHash<QString, int> placed;
    std::deque<const RankedVideo *> recent;
    std::vector<const RankedVideo *> deferred, tail;
    const auto place = [&](const RankedVideo &candidate) {
        order.push_back(candidate.row);
        recent.push_back(&candidate);
        if (recent.size() > 5)
            recent.pop_front();
    };
    const auto repeats = [&](const RankedVideo &candidate, double threshold) {
        return std::any_of(recent.begin(), recent.end(), [&](const auto *prior) {
            return similar(prior->title, candidate.title, threshold);
        });
    };
    order.clear();
    for (const auto &candidate : std::as_const(batch)) {
        const auto &creator = candidate.row->creator;
        if (order.size() >= 20 || candidate.unrelated || (!creator.isEmpty() && channels.contains(creator))
            || (!candidate.primary.isEmpty() && placed.value(candidate.primary) >= cap) || repeats(candidate, 0.55)) {
            deferred.push_back(&candidate);
            continue;
        }
        place(candidate);
        channels.insert(creator);
        ++placed[candidate.primary];
    }
    for (const auto *candidate : deferred) {
        const auto &creator = candidate->row->creator;
        const bool strong = candidate->row->score > batch.front().row->score * 0.8;
        const auto first = order.end() - std::min<size_t>(order.size(), strong ? 7 : 5);
        const auto count = std::count_if(first, order.end(), [&](const Pick *row) { return row->creator == creator; });
        if ((!creator.isEmpty() && count >= 2) || repeats(*candidate, 0.60))
            tail.push_back(candidate);
        else
            place(*candidate);
    }
    for (const auto *candidate : tail)
        order.push_back(candidate->row);
}

void addPreferences(QHash<QString, QString> &terms, Words &words, const QStringList &labels) {
    for (const auto &label : labels) {
        const auto parts = words.parse(label).words;
        if (parts.size() != 1 || (label.contains(' ') && !parts.first().contains(' ')))
            continue;
        if (!terms.contains(parts.first()))
            terms.insert(parts.first(), label.simplified());
    }
}

}

void rankVideos(Order &order, const Events &events, const Items &subscriptions, const QStringList &interests,
                qint64 now, const RecommendationOptions &options) {
    Words words(options.videoLanguage);
    VideoModel model;
    const LocalPeriod period(now);
    for (const auto &event : events)
        model.learn(event, words, period, now);
    model.prepare(subscriptions, words);

    QHash<QString, QString> chosen, imported;
    addPreferences(chosen, words, interests);
    addPreferences(imported, words, options.subscriptionInterests);
    std::vector<RankedVideo> batch;
    batch.reserve(order.size());
    for (auto *row : order) {
        auto data = features(*row->item, words, model.docs, false);
        if (row->preference < 0.15 && (!chosen.isEmpty() || !imported.isEmpty())) {
            for (auto it = data.topics.cbegin(); it != data.topics.cend(); ++it) {
                if (chosen.contains(it.key())) {
                    row->preference = 0.15;
                    row->interest = chosen.value(it.key());
                    break;
                }
                if (row->preference == 0 && imported.contains(it.key())) {
                    row->preference = 0.075;
                    row->interest = imported.value(it.key());
                }
            }
        }
        batch.push_back(scoreVideo(*row, std::move(data), model, words, order.size(), now, options));
    }
    diversify(batch, order);
}

namespace {

struct QueryEvidence {
    double score = 0;
    int positive = 0;
    int negative = 0;
    int watches = 0;
    bool favorite = false;
    bool multipleVideos = false;
    QString firstVideo;

    void observe(const Event &event, double rate) {
        if (rate < 0) {
            ++negative;
            return;
        }
        if (!event.favorite && event.fraction < 0.15)
            return;
        const auto &item = *event.item;
        if (firstVideo.isEmpty())
            firstVideo = item.id;
        multipleVideos |= item.id != firstVideo;
        favorite |= event.favorite;
        ++positive;
        if (!event.favorite && event.fraction >= 0.40)
            ++watches;
        const double weight = event.favorite ? 2.0 : event.fraction >= 0.85 ? 1.5 : event.fraction >= 0.4 ? 1 : 0.35;
        score += item.extra.value("isShort"_L1).toBool() ? weight * 0.35 : weight;
    }

    bool eligible(bool mature, bool phrase) const {
        if (negative >= positive)
            return false;
        if (favorite)
            return true;
        if (mature && !multipleVideos && !phrase)
            return false;
        return watches >= 2 || multipleVideos || score >= 1.2 || (positive >= 2 && score >= 0.5);
    }
};

}

QStringList discoverTopics(const Events &events, const Items &subscriptions,
                           const RecommendationOptions &options) {
    Words words(options.videoLanguage);
    Documents docs;
    QHash<QString, QueryEvidence> evidence;
    int interactions = 0;
    for (const auto &event : events) {
        const auto rate = learningRate(event);
        const auto &item = *event.item;
        if (rate == 0 || item.title.contains("://") || item.title.contains('@'))
            continue;
        ++interactions;
        const auto title = words.parse(item.title.left(1000));
        if (rate > 0)
            docs.record(item.id, title, title.phrases());
        QSet<QString> seen;
        for (const auto &token : title.words) {
            if (seen.contains(token))
                continue;
            seen.insert(token);
            evidence[token].observe(event, rate);
            if (seen.size() == 5)
                break;
        }
        for (const auto &phrase : title.phrases())
            evidence[phrase].observe(event, rate);
    }
    QMap<QString, double> scores;
    for (auto it = evidence.cbegin(); it != evidence.cend(); ++it) {
        const bool phrase = it.key().contains(' ');
        if (phrase && !docs.isPhrase(it.key()) && !Words::compound(it.key()))
            continue;
        if (it->eligible(interactions > 50, phrase))
            scores[it.key()] = docs.weight(it.key(), it->score * (phrase ? 1.2 : 0.5));
    }
    if (interactions <= 5 || scores.isEmpty()) {
        for (const auto &channel : subscriptions) {
            if (channel.title.contains('@') || channel.title.contains("://"))
                continue;
            for (const auto &token : words.parse(channel.title.left(300)).words) {
                if (!evidence.contains(token))
                    scores[token] = std::min(0.29, scores.value(token) + 0.25);
            }
        }
    }
    auto keys = scores.keys();
    std::stable_sort(keys.begin(), keys.end(), [&](const auto &a, const auto &b) {
        return scores.value(a) > scores.value(b);
    });
    QStringList queries;
    QSet<QString> included;
    for (const auto &key : std::as_const(keys)) {
        if (included.contains(key))
            continue;
        const auto label = words.display(key).simplified();
        if (label.isEmpty() || label.size() > 60)
            continue;
        queries.append(label);
        for (const auto &part : key.split(' '))
            included.insert(part);
        if (queries.size() == 12)
            break;
    }
    return queries;
}

}
