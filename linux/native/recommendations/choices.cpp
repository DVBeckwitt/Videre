// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#include "choices.h"
#include "core/discovery.h"

#include <QJsonArray>
#include <optional>

namespace videre::preferences {
namespace {

constexpr int recentLimit = 500;

QString cleanTerm(const QString &text) {
    static const QRegularExpression word(R"(\p{L})");
    const auto label = text.simplified();
    if (label.isEmpty() || label.size() > keywordLength || !word.match(label).hasMatch())
        return {};
    const auto normalized = label.normalized(QString::NormalizationForm_KC);
    if (normalized.contains(":/") || normalized.contains('@') || normalized.contains('\\') ||
        normalized.startsWith('/') || normalized.startsWith("file:", Qt::CaseInsensitive))
        return {};
    return label;
}

std::optional<QStringList> checkedTerms(const QStringList &terms, bool personal) {
    QStringList labels;
    QSet<QString> seen;
    for (const auto &term : terms) {
        const auto label = personal ? term.simplified() : cleanTerm(term);
        if (label.size() > keywordLength || (label.isEmpty() && !term.trimmed().isEmpty()))
            return std::nullopt;
        const auto key = label.toCaseFolded();
        if (!label.isEmpty() && !seen.contains(key)) {
            if (labels.size() == keywordCount)
                return std::nullopt;
            labels.append(label);
            seen.insert(key);
        }
    }
    return labels;
}

bool usable(const MediaItem &item, const RecommendationOptions &options) {
    return !item.id.isEmpty() && item.isPublic && !restrictedSuggestion(item) &&
           !options.ignoredSongs.contains(item.id);
}

Items eligibleRows(const Store &store, const QString &bucket, bool music, int limit,
                   const RecommendationOptions &options) {
    if (!options.learningEnabled)
        return {};
    const bool favorite = bucket == "favorites";
    auto rows = store.discoveryItems(bucket, music, limit);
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
    const auto subscriptions = store.items("subscriptions", recentLimit);
    const auto creators = music ? eligibleMusicSubscriptions(subscriptions, options)
                                : eligibleVideoSubscriptions(subscriptions, options);
    for (const auto &channel : creators) {
        followed.insert(channel.id);
        names.append(channel.title);
    }
    if (followed.isEmpty())
        return {};
    Labels labels;
    QHash<QString, int> tags;
    QHash<QString, int> titles;
    if (options.learningEnabled) {
        auto rows = eligibleRows(store, "history", music, recentLimit, options);
        rows.append(eligibleRows(store, "favorites", music, recentLimit, options));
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
    for (const auto &artist : eligibleMusicSubscriptions(store.items("subscriptions", sourceLimit), options))
        if (artist.kind == Kind::Artist)
            add(artist.title, artist.id);
    auto songs = eligibleRows(store, "favorites", true, sourceLimit, options);
    songs.append(eligibleRows(store, "history", true, sourceLimit, options));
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
    const auto labels = checkedTerms(terms, false);
    if (!labels || store.setting("incognito", false).toBool())
        return false;
    store.setSetting(importedKey(music), *labels);
    return true;
}

bool saveInterests(Store &store, bool music, const QStringList &interests, const QStringList &imported) {
    const auto personal = checkedTerms(interests, true);
    const auto suggestions = checkedTerms(imported, false);
    if (!personal || !suggestions || store.setting("incognito", false).toBool())
        return false;
    const auto owner = store.profileId();
    const auto key = music ? "musicInterests" : "interests";
    if (store.setting(key).toStringList() != *personal)
        store.setSetting(key, *personal);
    if (store.profileId() != owner || store.setting("incognito", false).toBool())
        return false;
    if (store.setting(importedKey(music)).toStringList() != *suggestions)
        store.setSetting(importedKey(music), *suggestions);
    return true;
}

void resetLearning(Store &store, bool music, qint64 now) {
    if (store.setting("incognito", false).toBool())
        return;
    using namespace profile_signals;
    const auto key = timelineKey(music);
    QVariantMap state{{"reset", now}};
    if (!learningAllowed(store, music))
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
