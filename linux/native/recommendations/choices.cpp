// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#include "choices.h"
#include "core/discovery.h"

#include <QJsonArray>

namespace videre::preferences {
namespace {

constexpr int recentLimit = 500;

QString cleanTerm(const QString &text) {
    static const QRegularExpression word(R"(\p{L})");
    const auto label = text.simplified();
    if (label.isEmpty() || label.size() > keywordLength || label.contains("://") ||
        label.contains('@') || label.startsWith('/') || !word.match(label).hasMatch())
        return {};
    return label;
}

bool usable(const MediaItem &item, const RecommendationOptions &options) {
    return !item.id.isEmpty() && item.isPublic && !item.url.isLocalFile() &&
           !item.extra.value("private").toBool() && !item.extra.value("isUnlisted").toBool() &&
           item.extra.value("isListed").toBool(true) && !options.ignoredSongs.contains(item.id);
}

Items eligibleRows(const Store &store, bool favorite, int limit, const RecommendationOptions &options) {
    if (!options.learningEnabled)
        return {};
    auto rows = store.items(favorite ? "favorites" : "history", limit);
    const auto now = QDateTime::currentMSecsSinceEpoch();
    rows.removeIf([&](const MediaItem &item) {
        const auto start = eventTime(item, now, favorite);
        const auto playlist = favorite ? QString{} : item.extra.value("playlistId").toString();
        return !usable(item, options) || !accepts(options, start, playlist);
    });
    return rows;
}

struct Labels {
    QHash<QString, QString> names;
    QStringList order;
    QString add(const QString &raw) {
        const auto label = cleanTerm(raw);
        if (label.isEmpty())
            return {};
        const auto key = label.toCaseFolded();
        if (!names.contains(key)) {
            names.insert(key, label);
            order.append(key);
        }
        return key;
    }
};

void countVideoWords(const MediaItem &item, Labels &labels, QHash<QString, int> &tags,
                     QHash<QString, int> &titles) {
    static const QRegularExpression word(R"(\p{L}[\p{L}\p{M}\p{N}]*)");
    static const QSet<QString> stop{
        "about", "and", "are", "best", "channel", "episode", "for", "from", "how", "into", "live",
        "new", "official", "part", "shorts", "that", "the", "this", "video", "watch", "what", "with", "you", "your"};
    QSet<QString> unique;
    const auto keywords = item.extra.value("keywords").toArray();
    for (int i = 0; i < std::min<qsizetype>(8, keywords.size()); ++i)
        unique.insert(labels.add(keywords.at(i).toString()));
    unique.insert(labels.add(item.extra.value("genre").toString()));
    for (const auto &key : std::as_const(unique))
        if (!key.isEmpty())
            ++tags[key];
    if (item.title.contains("://") || item.title.contains('@'))
        return;
    unique.clear();
    auto matches = word.globalMatch(item.title);
    for (int i = 0; i < 24 && matches.hasNext(); ++i) {
        const auto text = matches.next().captured();
        if (text.toUcs4().size() < 3)
            continue;
        const auto key = labels.add(text);
        if (!key.isEmpty() && !stop.contains(key))
            unique.insert(key);
    }
    for (const auto &key : std::as_const(unique))
        ++titles[key];
}

}

QStringList subscriptionSuggestions(const Store &store, bool music) {
    if (store.setting("incognito", false).toBool())
        return {};
    const auto options = profileOptions(store, music);
    QSet<QString> followed;
    QStringList names;
    for (const auto &channel : store.items("subscriptions", recentLimit)) {
        if ((!music && channel.kind == Kind::Artist) || options.hiddenIds.contains(channel.id) ||
            options.blockedCreators.contains(channel.id) || channel.id.isEmpty())
            continue;
        followed.insert(channel.id);
        names.append(channel.title);
    }
    if (followed.isEmpty())
        return {};
    Labels labels;
    QHash<QString, int> tags;
    QHash<QString, int> titles;
    if (options.learningEnabled) {
        auto rows = eligibleRows(store, false, recentLimit, options);
        rows.append(eligibleRows(store, true, recentLimit, options));
        for (const auto &item : filterRecommendations(rows, options)) {
            if (item.kind != (music ? Kind::Song : Kind::Video) || !followed.contains(item.authorId))
                continue;
            if (music) {
                for (const auto &credit : item.extra.value("artistCredits").toArray())
                    labels.add(credit.toObject().value("name").toString());
                labels.add(item.author);
            } else {
                countVideoWords(item, labels, tags, titles);
            }
        }
    }
    QStringList keys;
    if (music) {
        keys = labels.order;
    } else {
        for (auto it = titles.cbegin(); it != titles.cend(); ++it)
            if (it.value() >= 2)
                tags[it.key()] += it.value();
        keys = tags.keys();
        std::sort(keys.begin(), keys.end(), [&](const QString &a, const QString &b) {
            return tags.value(a) == tags.value(b) ? a < b : tags.value(a) > tags.value(b);
        });
    }
    for (const auto &name : std::as_const(names)) {
        const auto key = labels.add(name);
        if (!key.isEmpty() && !keys.contains(key))
            keys.append(key);
    }
    QStringList candidates;
    for (const auto &key : std::as_const(keys)) {
        candidates.append(labels.names.value(key));
        if (candidates.size() == keywordCount)
            break;
    }
    return candidates;
}

QList<StarterArtist> artistSuggestions(const Store &store) {
    if (store.setting("incognito", false).toBool())
        return {};
    const auto options = profileOptions(store, true);
    if (!options.learningEnabled)
        return {};
    constexpr int sourceLimit = 100;
    QList<StarterArtist> names;
    QHash<QString, QString> byName;
    auto add = [&](const QString &raw, const QString &id) {
        const auto name = raw.simplified();
        if (!validArtistName(name) || options.blockedCreators.contains(id))
            return;
        const auto key = artistKey(name);
        const auto channel = validChannel(id) ? id : QString{};
        if (!channel.isEmpty()) {
            if (byName.contains(key) && byName.value(key) != channel)
                byName[key].clear();
            else
                byName.insert(key, channel);
        }
        names.append({name, channel});
    };
    for (const auto &artist : store.items("subscriptions", sourceLimit))
        if (artist.kind == Kind::Artist && !options.hiddenIds.contains(artist.id))
            add(artist.title, artist.id);
    auto songs = eligibleRows(store, true, sourceLimit, options);
    songs.append(eligibleRows(store, false, sourceLimit, options));
    constexpr int playlistTrackLimit = 250;
    int remaining = playlistTrackLimit;
    for (const auto &list : store.items("playlists", sourceLimit)) {
        if (!list.id.startsWith("playlist:") || options.excludedPlaylists.contains(playlistKey(recommendationPlaylistId(list))))
            continue;
        auto tracks = store.items(list.id, remaining);
        remaining -= tracks.size();
        songs.append(std::move(tracks));
        if (!remaining)
            break;
    }
    for (const auto &item : filterRecommendations(songs, options)) {
        if (item.kind != Kind::Song || !usable(item, options))
            continue;
        const auto credits = item.extra.value("artistCredits").toArray();
        for (const auto &credit : credits) {
            const auto fields = credit.toObject();
            add(fields.value("name").toString(), fields.value("id").toString());
        }
        if (credits.isEmpty())
            add(item.author, item.authorId);
    }
    QSet<QString> seen;
    QList<StarterArtist> result;
    for (auto &artist : names) {
        const auto normalized = artistKey(artist.name);
        if (artist.id.isEmpty())
            artist.id = byName.value(normalized);
        const auto key = artist.id.isEmpty() ? "name:" + normalized : artist.id;
        if (seen.contains(key))
            continue;
        seen.insert(key);
        result.append(std::move(artist));
        if (result.size() == maxSuggestions)
            break;
    }
    return result;
}

bool saveStarterArtists(Store &store, const QList<StarterArtist> &picks) {
    if (picks.size() > starterCount || store.setting("incognito", false).toBool())
        return false;
    QVariantList rows;
    QSet<QString> seen;
    for (const auto &pick : picks) {
        const auto key = pick.id.isEmpty() ? "name:" + artistKey(pick.name) : pick.id;
        if (!validArtistName(pick.name) || (!pick.id.isEmpty() && !validChannel(pick.id)) || seen.contains(key))
            return false;
        seen.insert(key);
        if (pick.id.isEmpty())
            rows.append(pick.name.simplified());
        else
            rows.append(QVariantMap{{"name", pick.name.simplified()}, {"id", pick.id}});
    }
    store.setSetting(starters, rows);
    return true;
}

bool saveImport(Store &store, bool music, const QStringList &terms) {
    if (store.setting("incognito", false).toBool())
        return false;
    QStringList labels;
    QSet<QString> seen;
    for (const auto &term : terms) {
        const auto label = cleanTerm(term);
        if (label.isEmpty() && !term.trimmed().isEmpty())
            return false;
        const auto key = label.toCaseFolded();
        if (!label.isEmpty() && !seen.contains(key)) {
            labels.append(label);
            seen.insert(key);
        }
    }
    if (labels.size() > keywordCount)
        return false;
    store.setSetting(importedKey(music), labels);
    return true;
}

void resetLearning(Store &store, bool music, qint64 now) {
    if (store.setting("incognito", false).toBool())
        return;
    using namespace profile_signals;
    const auto key = timelineKey(music);
    QVariantMap state{{"reset", now}};
    if (!preferences::enabled(store, music) || !store.setting("recommendations", true).toBool())
        state.insert("pause", now);
    store.setSetting(key, state);
    store.setSetting(importedKey(music), {});
    store.setSetting(music ? "musicInterests" : "interests", {});
    if (music) {
        for (const auto *ledger : {&musicViews, &feedback, &saves, &playlists, &searches})
            store.setSetting(ledger->name, {});
    } else {
        store.setSetting(watchViews.name, {});
    }
}

void setPlaylistExclusion(Store &store, const QString &id, bool exclude) {
    if (id.isEmpty() || store.setting("incognito", false).toBool())
        return;
    auto hashes = store.setting(excluded).toStringList();
    const auto digest = playlistKey(id);
    hashes.removeAll(digest);
    if (exclude)
        hashes.append(digest);
    store.setSetting(excluded, hashes.isEmpty() ? QVariant{} : QVariant{hashes});
}

}
