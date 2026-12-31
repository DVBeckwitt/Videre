// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#pragma once

#include "learning.h"
#include "ratings.h"

#include <QDateTime>

namespace videre {

namespace preferences {

inline const QString ignored = QStringLiteral("ignoredMusic");
inline const QString starters = QStringLiteral("music-starter-artists-v1");
inline const QString excluded = QStringLiteral("ranking/excludedPlaylists");
inline QString enabledKey(bool music) {
    return music ? QStringLiteral("musicLearningEnabled") : QStringLiteral("watchLearningEnabled");
}

inline QString importedKey(bool music) {
    return music ? QStringLiteral("musicSubscriptionInterests") : QStringLiteral("watchSubscriptionInterests");
}

inline QString timelineKey(bool music) {
    return music ? QStringLiteral("ranking/musicTimeline") : QStringLiteral("ranking/watchTimeline");
}

inline QList<StarterArtist> starterArtists(const Store &store) {
    QList<StarterArtist> result;
    const auto saved = store.setting(starters).toList();
    for (const auto &field : saved) {
        const auto map = field.toMap();
        const auto name = map.isEmpty() ? field.toString() : map.value("name").toString();
        const auto id = map.value("id").toString();
        if (validArtistName(name) && (id.isEmpty() || validChannel(id)))
            result.append({name.simplified(), id});
        if (result.size() == starterCount)
            break;
    }
    return result;
}

inline bool enabled(const Store &store, bool music) {
    return store.setting(enabledKey(music), true).toBool();
}

inline void updateLearningWindow(Store &store, bool music, qint64 now) {
    const auto key = timelineKey(music);
    auto state = store.setting(key).toMap();
    const qint64 pause = state.value("pause").toLongLong();
    if (!enabled(store, music) || !store.setting("recommendations", true).toBool()) {
        if (pause > 0)
            return;
        state.insert("pause", now);
    } else {
        if (pause <= 0)
            return;
        state.remove("pause");
        auto ranges = state.value("ranges").toList();
        if (pause < now)
            ranges.append(QVariant{QVariantList{pause, now}});
        constexpr qsizetype retainedHistoryRows = 500;
        if (ranges.size() > retainedHistoryRows) {
            const auto previous = ranges.takeFirst().toList().value(1).toLongLong();
            state.insert("reset", std::max(state.value("reset").toLongLong(), previous));
        }
        state.insert("ranges", ranges);
    }
    store.setSetting(key, state);
}

}

inline QString recommendationPlaylistId(const MediaItem &item) {
    const auto imported = item.extra.value("portablePlaylistId").toString();
    if (imported.startsWith("local:"))
        return imported;
    if (item.id.startsWith("playlist:"))
        return "local:" + preferences::playlistKey(item.id);
    return item.id;
}

inline bool musicIgnored(const Store &store, const MediaItem &item) {
    return store.contains(preferences::ignored, item);
}

inline bool setMusicIgnored(Store &store, const MediaItem &item, bool ignored) {
    if ((item.kind != Kind::Song && item.kind != Kind::LocalAudio) || !validRecordingId(item.id) ||
        item.live || store.setting("incognito", false).toBool())
        return false;
    if (ignored) {
        MediaItem row;
        row.kind = item.kind;
        row.id = item.id;
        row.title = item.title;
        row.author = item.author;
        store.save(preferences::ignored, row);
    } else {
        store.remove(preferences::ignored, item);
    }
    return true;
}

inline void applyRecommendationPreferences(const Store &store, bool music, RecommendationOptions &options) {
    options.learningEnabled = options.learningEnabled && preferences::enabled(store, music);
    if (!options.learningEnabled)
        return;
    const auto state = store.setting(preferences::timelineKey(music)).toMap();
    options.learnedAfterMs = state.value("reset", -1).toLongLong();
    const auto ranges = state.value("ranges").toList();
    for (const auto &range : ranges) {
        const auto times = range.toList();
        if (times.size() == 2 && times.first().toLongLong() > 0 &&
            times.first().toLongLong() < times.last().toLongLong())
            options.pausedLearning.insert(times.first().toLongLong(), times.last().toLongLong());
    }
    options.subscriptionInterests = store.setting(preferences::importedKey(music)).toStringList();
    if (music) {
        options.starterArtists = preferences::starterArtists(store);
        for (const auto &row : store.items(preferences::ignored))
            options.ignoredSongs.insert(row.id);
        const auto hashes = store.setting(preferences::excluded).toStringList();
        options.excludedPlaylists = QSet<QString>(hashes.cbegin(), hashes.cend());
    }
}

}
