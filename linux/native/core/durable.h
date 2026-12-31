#pragma once

#include "core/models.h"

namespace videre {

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
    if (item.extra.value("authenticated").toBool()) {
        extra.insert("authenticated", true);
        item.isPublic = false;
    }
    if (!item.extra.value("isListed").toBool(true)) {
        extra.insert("isListed", false);
        item.isPublic = false;
    }
    item.extra = extra;
    return item;
}

}
