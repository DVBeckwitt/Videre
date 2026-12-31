// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#pragma once

#include "core/store.h"
#include "preferences.h"

#include <QCryptographicHash>
#include <QDateTime>
#include <algorithm>
#include <array>

namespace videre {
namespace profile_signals {

constexpr qint64 minute = 60'000;
constexpr qint64 day = 24 * 60 * minute;

struct Ledger {
    const char *name;
    qsizetype limit;
    qint64 lifetime;
};

inline constexpr Ledger watchViews{"ranking/watchViews", 500, 14 * day};
inline constexpr Ledger musicViews{preferences::musicViewsKey, 256, 2 * day};
inline constexpr Ledger searches{"ranking/musicSearches", 80, 14 * day};
inline constexpr Ledger saves{"ranking/musicSaves", 200, 90 * day};
inline constexpr Ledger playlists{"ranking/musicPlaylists", 200, 90 * day};
inline constexpr Ledger feedback{"ranking/musicFeedback", 200, 14 * day};
inline constexpr std::array ledgers{&searches, &watchViews, &musicViews, &saves, &playlists, &feedback};

inline bool enabled(const Store &store, bool music = false) {
    return !store.setting("incognito", false).toBool() && preferences::learningAllowed(store, music);
}

inline qint64 timestamp(qint64 time) {
    return time < 0 ? QDateTime::currentMSecsSinceEpoch() : time;
}

inline qint64 lastTime(const QVariant &record) {
    const auto fields = record.toList();
    return fields.isEmpty() ? 0 : fields.last().toLongLong();
}

inline bool current(qint64 at, qint64 now, const Ledger &ledger) {
    return at > 0 && at <= now && now - at < ledger.lifetime;
}

inline QVariantMap read(const Store &store, const Ledger &ledger, qint64 now) {
    auto rows = store.setting(ledger.name).toMap();
    rows.removeIf([&](const auto &it) { return !current(lastTime(it.value()), now, ledger); });
    return rows;
}

inline void write(Store &store, const Ledger &ledger, QVariantMap rows) {
    if (rows.size() > ledger.limit) {
        QList<QPair<qint64, QString>> ages;
        ages.reserve(rows.size());
        for (auto it = rows.cbegin(); it != rows.cend(); ++it)
            ages.emplaceBack(lastTime(it.value()), it.key());
        const qsizetype excess = rows.size() - ledger.limit;
        std::nth_element(ages.begin(), ages.begin() + excess, ages.end());
        for (qsizetype i = 0; i < excess; ++i)
            rows.remove(ages[i].second);
    }
    store.setSetting(ledger.name, rows);
}

inline bool eligible(const MediaItem &item, bool music) {
    if (item.kind != (music ? Kind::Song : Kind::Video) || !item.isPublic ||
        preferences::restrictedSuggestion(item) || item.id.isEmpty() || item.id.size() > 128)
        return false;
    return std::all_of(item.id.cbegin(), item.id.cend(), [](QChar c) {
        return c.isLetterOrNumber() || c == '-' || c == '_';
    });
}

inline QString playlistId(const Store &store, const QString &id) {
    if (!id.startsWith("playlist:"))
        return id;
    MediaItem list;
    list.kind = Kind::Playlist;
    list.id = id;
    const auto saved = store.itemsByKeys("playlists", {list.key()});
    return recommendationPlaylistId(saved.isEmpty() ? list : saved.first());
}

inline void addTrack(Store &store, const MediaItem &item, const Ledger &ledger, qint64 now,
                     const QString &destination = {}) {
    if (!eligible(item, true) || !enabled(store, true) || musicIgnored(store, item))
        return;
    const auto source = item.extra.value("playlistId").toString();
    if (&ledger != &feedback && (!source.isEmpty() || !destination.isEmpty())) {
        const auto excluded = store.setting(preferences::excluded).toStringList();
        if (!excluded.isEmpty()) {
            for (const auto &id : {source, destination})
                if (!id.isEmpty() && excluded.contains(preferences::playlistKey(playlistId(store, id))))
                    return;
        }
    }
    auto entries = read(store, ledger, now);
    if (&ledger != &feedback && entries.contains(item.id))
        return;
    auto artist = item.extra.value("artistKey").toString(item.authorId).trimmed();
    if (artist.startsWith("name:") || artist.size() > 128 || artist.contains('/') || artist.contains('@'))
        artist.clear();
    entries.insert(item.id, QVariantList{artist, now});
    write(store, ledger, std::move(entries));
}

inline QString searchKey(const MediaItem &item) {
    if (!item.id.startsWith("music:") || !item.extra.value("music").toBool())
        return {};
    const auto term = item.title.normalized(QString::NormalizationForm_KC).toCaseFolded().simplified();
    if (term.size() < 2 || term.size() > 400
        || std::none_of(term.cbegin(), term.cend(), [](QChar c) { return c.isLetterOrNumber(); }))
        return {};
    return QString::fromLatin1(QCryptographicHash::hash(term.toUtf8(), QCryptographicHash::Sha256).toHex());
}

inline void addSearchEvidence(const Store &store, RecommendationOptions &options, qint64 now) {
    if (!store.setting("rememberSearch", true).toBool())
        return;
    auto records = read(store, searches, now);
    if (records.isEmpty())
        return;
    const auto history = store.items("searchHistory", searches.limit);
    for (const auto &item : history) {
        const auto times = records.take(searchKey(item)).toList();
        for (const auto &time : times) {
            const auto at = time.toLongLong();
            if (current(at, now, searches) && preferences::accepts(options, at))
                options.musicActions.append({MusicAction::Type::Search, at, {}, {}, item.title});
        }
    }
}

inline void addMusicFeedback(const Store &store, RecommendationOptions &options, qint64 now) {
    if (options.hiddenIds.isEmpty())
        return;
    const auto records = read(store, feedback, now);
    for (auto it = records.cbegin(); it != records.cend(); ++it) {
        if (!options.hiddenIds.contains(it.key()) || options.ignoredSongs.contains(it.key()))
            continue;
        const auto fields = it.value().toList();
        if (fields.size() != 2)
            continue;
        const auto creator = fields[0].toString();
        const auto time = fields[1].toLongLong();
        if (!creator.isEmpty() && preferences::accepts(options, time))
            options.dislikedArtists[creator] = std::max(options.dislikedArtists.value(creator), time);
    }
}

}

inline void recordRecommendationImpressions(Store &store, bool music, const Items &visible, qint64 at = -1) {
    using namespace profile_signals;
    if (visible.isEmpty() || !enabled(store, music) ||
        (music && store.setting("musicHistoryRecordingPaused", false).toBool()))
        return;
    QSet<QString> ignored;
    if (music && store.count(preferences::ignored)) {
        QStringList keys;
        keys.reserve(visible.size());
        for (const auto &item : visible)
            if (item.kind == Kind::Song)
                keys.append(item.key());
        for (const auto &row : store.itemsByKeys(preferences::ignored, keys))
            ignored.insert(row.id);
    }
    const auto now = timestamp(at);
    const auto &ledger = music ? musicViews : watchViews;
    auto entries = read(store, ledger, now);
    bool changed = false;
    for (const auto &item : visible) {
        if (!eligible(item, music) || ignored.contains(item.id))
            continue;
        const auto previous = entries.value(item.id).toList();
        if (previous.size() == 2 && now - previous.last().toLongLong() < 30 * minute)
            continue;
        const int count = previous.size() == 2 ? std::clamp(previous.first().toInt(), 0, 4) + 1 : 1;
        entries.insert(item.id, QVariantList{count, now});
        changed = true;
    }
    if (changed)
        write(store, ledger, std::move(entries));
}

inline void recordMusicSave(Store &store, const MediaItem &item, bool playlist, qint64 at = -1) {
    using namespace profile_signals;
    addTrack(store, item, playlist ? playlists : saves, timestamp(at));
}

inline void recordMusicPlaylistAdd(Store &store, const MediaItem &item, const QString &destination, qint64 at = -1) {
    using namespace profile_signals;
    addTrack(store, item, playlists, timestamp(at), destination);
}

inline void recordRecommendationHide(Store &store, const MediaItem &item, qint64 at = -1) {
    using namespace profile_signals;
    addTrack(store, item, feedback, timestamp(at));
}

inline void recordMusicSearch(Store &store, const MediaItem &item, qint64 at = -1) {
    using namespace profile_signals;
    if (!enabled(store, true) || !store.setting("rememberSearch", true).toBool())
        return;
    const auto key = searchKey(item);
    if (key.isEmpty())
        return;
    const auto now = timestamp(at);
    auto records = read(store, searches, now);
    auto times = records.value(key).toList();
    if (!times.isEmpty() && !store.contains("searchHistory", item)) {
        const auto recent = store.items("searchHistory", searches.limit);
        if (std::none_of(recent.cbegin(), recent.cend(), [&](const auto &row) { return searchKey(row) == key; }))
            times.clear();
    }
    if (!times.isEmpty() && now - times.last().toLongLong() < minute)
        return;
    times.removeIf([&](const QVariant &time) { return !current(time.toLongLong(), now, searches); });
    times.append(now);
    while (times.size() > 3)
        times.removeFirst();
    records.insert(key, times);
    write(store, searches, std::move(records));
}

inline void pruneMusicSearch(Store &store) {
    using namespace profile_signals;
    auto records = store.setting(searches.name).toMap();
    if (records.isEmpty())
        return;
    QSet<QString> retained;
    for (const auto &item : store.items("searchHistory", searches.limit)) {
        const auto key = searchKey(item);
        if (!key.isEmpty())
            retained.insert(key);
    }
    if (records.removeIf([&](const auto &it) { return !retained.contains(it.key()); }))
        store.setSetting(searches.name, records.isEmpty() ? QVariant{} : QVariant{records});
}

inline void loadMusicShelfSignals(const Store &store, RecommendationOptions &options) {
    using namespace profile_signals;
    if (options.learningEnabled && !options.hiddenIds.isEmpty() && enabled(store, true))
        addMusicFeedback(store, options, timestamp(options.nowMs));
}

inline void loadProfileSignals(const Store &store, bool music, RecommendationOptions &options) {
    using namespace profile_signals;
    if (!options.learningEnabled || !enabled(store, music))
        return;
    const auto now = timestamp(options.nowMs);
    const auto views = music && store.setting("musicHistoryRecordingPaused", false).toBool()
        ? QVariantMap{} : read(store, music ? musicViews : watchViews, now);
    for (auto it = views.cbegin(); it != views.cend(); ++it) {
        if (music && options.ignoredSongs.contains(it.key()))
            continue;
        const auto fields = it.value().toList();
        if (fields.size() != 2 || !preferences::accepts(options, fields[1].toLongLong()))
            continue;
        options.impressions.insert(it.key(), fields[1].toLongLong());
        options.impressionCounts.insert(it.key(), fields[0].toInt());
    }
    if (!music)
        return;
    addMusicFeedback(store, options, now);
    for (const auto *ledger : {&saves, &playlists}) {
        const auto records = read(store, *ledger, now);
        for (auto it = records.cbegin(); it != records.cend(); ++it) {
            const auto fields = it.value().toList();
            if (fields.size() != 2)
                continue;
            const auto creator = fields[0].toString();
            const auto time = fields[1].toLongLong();
            if (options.ignoredSongs.contains(it.key()) || !preferences::accepts(options, time))
                continue;
            if (!options.hiddenIds.contains(it.key()) && !options.blockedCreators.contains(creator)) {
                const auto type = ledger == &saves ? MusicAction::Type::Save : MusicAction::Type::PlaylistAdd;
                options.musicActions.append({type, time, it.key(), creator, {}});
            }
        }
    }
    addSearchEvidence(store, options, now);
}

inline void clearProfileSignals(Store &store, bool searchOnly = false) {
    using namespace profile_signals;
    for (const auto *ledger : ledgers)
        if (!searchOnly || ledger == &searches)
            store.setSetting(ledger->name, {});
}

}
