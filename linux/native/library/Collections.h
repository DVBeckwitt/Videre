#pragma once

#include "Track.h"

namespace videre::library {

struct CollectionResult {
    Tracks cues;
    QList<Playlist> playlists;
    qsizetype unmatched = 0;
    qsizetype unreadable = 0;
};

CollectionResult readCollections(const QStringList &paths, const Tracks &library, bool portable = false);
std::optional<QByteArray> exportPlaylist(const Tracks &tracks, const QString &path, bool portable = false);

}
