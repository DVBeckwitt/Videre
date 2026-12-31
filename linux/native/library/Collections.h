#pragma once

#include "Track.h"

namespace videre::library {

enum class PlaylistPathStyle { Relative, MusicFolder, Absolute, Windows };

struct PlaylistEntry {
    enum class Match { Exact, Suggested, Missing, Unsupported };
    QString reference;
    QString path;
    Match match;
};

struct CollectionResult {
    Tracks cues;
    QList<Playlist> playlists;
    QList<PlaylistEntry> preview;
    qsizetype unmatched = 0;
    qsizetype unreadable = 0;
};

CollectionResult readCollections(const QStringList &paths, const Tracks &library, bool portable = false);
std::optional<QByteArray> exportPlaylist(const Tracks &tracks, const QString &path, PlaylistPathStyle style);
std::optional<QByteArray> exportPlaylist(const Tracks &tracks, const QString &path, bool portable = false);

}
