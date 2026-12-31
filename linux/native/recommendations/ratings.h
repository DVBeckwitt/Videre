// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#pragma once

#include "core/store.h"

#include <QRegularExpression>

namespace videre {

inline const QString recordingRatingsKey = QStringLiteral("music-recording-ratings-v1");
inline constexpr int recordingRatingsLimit = 10000;

inline bool validRecordingId(const QString &id) {
    static const QRegularExpression pattern(R"(\A(?:[A-Za-z0-9_-]{11}|device:[a-f0-9]{64})\z)");
    return pattern.match(id).hasMatch();
}

inline QMap<QString, int> recordingRatings(const Store &store) {
    QMap<QString, int> result;
    const auto root = QJsonObject::fromVariantMap(store.setting(recordingRatingsKey).toMap());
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

inline bool setRecordingRating(Store &store, const QString &id, int stars) {
    if (stars < 0 || stars > 5 || !validRecordingId(id))
        return false;
    auto ratings = recordingRatings(store);
    if (ratings.value(id) == stars)
        return true;
    if (stars == 0) {
        ratings.remove(id);
    } else {
        if (ratings.size() == recordingRatingsLimit && !ratings.contains(id))
            return false;
        ratings.insert(id, stars);
    }
    if (ratings.isEmpty()) {
        store.setSetting(recordingRatingsKey, {});
    } else {
        QVariantMap rows;
        for (auto it = ratings.cbegin(); it != ratings.cend(); ++it)
            rows.insert(it.key(), it.value());
        store.setSetting(recordingRatingsKey, QVariantMap{{"version", 1}, {"ratings", rows}});
    }
    return true;
}

}
