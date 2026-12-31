// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#pragma once

#include "rank.h"
#include "core/durable.h"

#include <QCryptographicHash>
#include <QDateTime>
#include <QRegularExpression>
#include <algorithm>

namespace videre::preferences {

inline constexpr int keywordCount = 32;
inline constexpr int keywordLength = 80;
inline constexpr int starterCount = 3;
inline constexpr int artistLength = 100;
inline constexpr int maxSuggestions = 8;

inline bool restrictedSuggestion(const MediaItem &item) {
    return restrictedPlaybackOrigin(item) || item.url.isLocalFile() ||
           item.extra.value("private").toBool() || item.extra.value("isUnlisted").toBool() ||
           item.extra.value("openedFile").toBool() || item.extra.value("libraryPath").toBool();
}

inline QString artistKey(const QString &text) {
    auto key = text.simplified().toCaseFolded().normalized(QString::NormalizationForm_D);
    key.removeIf([](QChar c) { return c.category() == QChar::Mark_NonSpacing; });
    return key;
}

inline bool validArtistName(const QString &name) {
    return !name.simplified().isEmpty() && name.toUcs4().size() <= artistLength && !name.contains("://") &&
           !name.startsWith('/') && std::none_of(name.cbegin(), name.cend(), [](QChar c) {
               return c.category() == QChar::Other_Control;
           });
}

inline bool validChannel(const QString &id) {
    static const QRegularExpression channel(R"(\AUC[A-Za-z0-9_-]{22}\z)");
    return channel.match(id).hasMatch();
}

inline QString playlistKey(const QString &id) {
    if (id.isEmpty())
        return {};
    return QString::fromLatin1(QCryptographicHash::hash(id.toUtf8(), QCryptographicHash::Sha256).toHex());
}

inline qint64 eventTime(const MediaItem &item, qint64 now, bool favorite) {
    using namespace Qt::StringLiterals;
    const auto raw = item.extra.value(favorite ? "savedAt"_L1 : "watchedAt"_L1);
    qint64 time = raw.toInteger();
    if (raw.isString()) {
        const auto parsed = QDateTime::fromString(raw.toString(), Qt::ISODateWithMs);
        if (parsed.isValid())
            time = parsed.toMSecsSinceEpoch();
    }
    return time > 0 && time <= now ? time : 0;
}

inline bool accepts(const RecommendationOptions &options, qint64 start, const QString &playlist = {}) {
    if (start <= options.learnedAfterMs)
        return false;
    if (!options.pausedLearning.isEmpty()) {
        auto interval = options.pausedLearning.upperBound(start);
        if (interval != options.pausedLearning.begin()) {
            --interval;
            if (start < interval.value())
                return false;
        }
    }
    return options.excludedPlaylists.isEmpty() || playlist.isEmpty() ||
           !options.excludedPlaylists.contains(playlistKey(playlist));
}

}
