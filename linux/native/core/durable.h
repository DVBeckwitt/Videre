#pragma once

#include "core/models.h"

namespace videre {

inline bool authenticatedOrigin(const QJsonObject &origin) {
    const auto value = origin.value(QLatin1String("authenticated"));
    return !value.isUndefined() && value.toBool(true);
}

inline bool unlistedOrigin(const QJsonObject &origin) {
    const auto listed = origin.value(QLatin1String("isListed"));
    const auto unlisted = origin.value(QLatin1String("isUnlisted"));
    const auto hidden = origin.value(QLatin1String("private"));
    return (!listed.isUndefined() && !listed.toBool()) ||
           (!unlisted.isUndefined() && unlisted.toBool(true)) ||
           (!hidden.isUndefined() && hidden.toBool(true));
}

inline bool restrictedPlaybackOrigin(const QJsonObject &origin) {
    return authenticatedOrigin(origin) || unlistedOrigin(origin);
}

inline bool restrictedPlaybackOrigin(const MediaItem &source) {
    return restrictedPlaybackOrigin(source.extra);
}

inline void preserveOrigin(MediaItem &target, const QJsonObject &origin) {
    if (authenticatedOrigin(origin)) {
        target.extra.insert("authenticated", true);
        target.isPublic = false;
    }
    if (unlistedOrigin(origin)) {
        target.extra.insert("isListed", false);
        target.isPublic = false;
    }
}

inline void preserveOrigin(MediaItem &target, const MediaItem &source) {
    preserveOrigin(target, source.extra);
}

inline MediaItem storedPlaybackItem(MediaItem item) {
    if (!item.url.isLocalFile())
        item.url.clear();
    if (item.thumbnail.hasQuery() || item.thumbnail.host() == "127.0.0.1")
        item.thumbnail.clear();
    QJsonObject extra;
    for (const auto key : {"libraryPath", "downloaded", "mime", "artist", "genre", "isShort", "published",
                           "viewCount", "likeCount", "keywords", "watchedAt", "positionMs", "source",
                           "syncTimelineId", "artistCredits", "albumPlaylistId", "playlistId", "playlistTitle"}) {
        if (item.extra.contains(key))
            extra.insert(key, item.extra.value(key));
    }
    if (item.url.isLocalFile())
        extra = item.extra;
    item.extra.swap(extra);
    preserveOrigin(item, extra);
    return item;
}

}
