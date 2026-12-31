#pragma once

#include <QString>
#include <optional>

namespace videre {

class Store;

struct PlaylistPosition {
    QString itemKey;
    QString title;
    qint64 positionMs;
};

bool validResumePlaylistId(const QString &id);
std::optional<PlaylistPosition> playlistPosition(const Store &store, const QString &playlistId,
                                                  const QString &collection = {});

}
