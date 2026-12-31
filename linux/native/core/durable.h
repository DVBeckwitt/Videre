#pragma once

#include "core/models.h"

namespace videre {

inline bool restrictedPlaybackOrigin(const QJsonObject &origin) {
    return origin.value("authenticated").toBool() || !origin.value("isListed").toBool(true);
}

inline bool restrictedPlaybackOrigin(const MediaItem &source) {
    return restrictedPlaybackOrigin(source.extra);
}

inline void preserveOrigin(MediaItem &target, const QJsonObject &origin) {
    if (origin.value("authenticated").toBool()) {
        target.extra.insert("authenticated", true);
        target.isPublic = false;
    }
    if (!origin.value("isListed").toBool(true)) {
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
