#pragma once

#include <QString>
#include <optional>

namespace videre {

class Store;
struct MediaItem;

struct PlaylistPosition {
    QString itemKey;
    QString title;
    qint64 positionMs;
    QString sponsorEditId;
    int occurrence = 0;

    bool matches(const MediaItem &item) const;
};

MediaItem withoutPlaybackContext(MediaItem item);
bool validResumePlaylistId(const QString &id);
std::optional<PlaylistPosition> playlistPosition(const Store &store, const QString &playlistId,
                                                  const QString &collection = {});

}
