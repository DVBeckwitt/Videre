// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#pragma once

#include "core/store.h"

#include <QRegularExpression>

namespace videre {

inline const QString recordingRatingsKey = QStringLiteral("music-recording-ratings-v1");
inline const QString privateRecordingRatingsKey = QStringLiteral("listening/privateRatings");
inline constexpr int recordingRatingsLimit = 10000;

inline bool validRecordingId(const QString &id) {
    static const QRegularExpression pattern(R"(\A(?:[A-Za-z0-9_-]{11}|device:[a-f0-9]{64})\z)");
    return pattern.match(id).hasMatch();
}

namespace recording_ratings {

inline QMap<QString, int> read(const Store &store, const QString &key) {
    QMap<QString, int> result;
    const auto root = QJsonObject::fromVariantMap(store.setting(key).toMap());
    if (root.value("version").toInt() != 1)
        return result;
    const auto rows = root.value("ratings").toObject();
    for (auto it = rows.begin(); it != rows.end() && result.size() < recordingRatingsLimit; ++it) {
        const int rating = it.value().toInt();
        if (rating >= 1 && rating <= 5 && validRecordingId(it.key()))
            result.insert(it.key(), rating);
    }
    return result;
}

inline void write(Store &store, const QString &key, const QMap<QString, int> &ratings) {
    if (ratings.isEmpty()) {
        store.setSetting(key, {});
    } else {
        QVariantMap rows;
        for (auto it = ratings.cbegin(); it != ratings.cend(); ++it)
            rows.insert(it.key(), it.value());
        store.setSetting(key, QVariantMap{{"version", 1}, {"ratings", rows}});
    }
}

}

inline QMap<QString, int> recordingRatings(const Store &store) {
    auto ratings = recording_ratings::read(store, recordingRatingsKey);
    ratings.insert(recording_ratings::read(store, privateRecordingRatingsKey));
    return ratings;
}

inline bool setRecordingRating(Store &store, const QString &id, int stars, bool restricted = false) {
    if (stars < 0 || stars > 5 || !validRecordingId(id) || store.setting("incognito", false).toBool())
        return false;
    auto portable = recording_ratings::read(store, recordingRatingsKey);
    auto local = recording_ratings::read(store, privateRecordingRatingsKey);
    const bool localOnly = restricted || local.contains(id);
    auto &ratings = localOnly ? local : portable;
    if (stars && !local.contains(id) && !portable.contains(id) &&
        local.size() + portable.size() >= recordingRatingsLimit)
        return false;
    if (localOnly && portable.remove(id))
        recording_ratings::write(store, recordingRatingsKey, portable);
    if (ratings.value(id) == stars)
        return true;
    if (stars)
        ratings.insert(id, stars);
    else
        ratings.remove(id);
    recording_ratings::write(store, localOnly ? privateRecordingRatingsKey : recordingRatingsKey, ratings);
    return true;
}

}
