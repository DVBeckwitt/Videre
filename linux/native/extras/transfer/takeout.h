#pragma once

#include <QJsonObject>
#include <QList>

namespace videre::transfer {

enum class CollectionKind { LikedMusic, LikedVideos, MusicLibrary, Playlist };

struct TakeoutSong {
    QString id;
    QString title;
    QString artist;
    QString album;
};

struct TakeoutCollection {
    QString name;
    CollectionKind kind = CollectionKind::Playlist;
    QList<TakeoutSong> songs;
    int skipped = 0;
    int duplicates = 0;
    bool missingLabels = false;
};

struct Takeout {
    QList<TakeoutCollection> collections;
    QString error;
};

Takeout readTakeout(const QString &path);
QJsonObject takeoutProfile(const TakeoutCollection &collection, const QString &playlist);

}
