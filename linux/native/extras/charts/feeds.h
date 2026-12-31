#pragma once

#include <QStringList>
#include <QUrl>

namespace videre::charts {

enum class Provider { YouTube, Spotify, Apple, Amazon };
enum class Feed { Playlist, Top50, Apple, AppleGenre, Store, Soundcharts, ListenBrainz };

struct Edition {
    QString label;
    Feed feed;
    QString code;
    QUrl url;
    bool verifyPublisher = false;
};

struct Entry {
    int rank;
    QString title;
    QString artist;
    bool operator==(const Entry &) const = default;
};

struct Snapshot {
    QList<Entry> rows;
    QString note;
};

constexpr auto maxEntries = 50;
QString providerKey(Provider provider);
QStringList markets(Provider provider);
QList<Edition> editions(Provider provider, const QString &market);
int byteLimit(Feed feed);
QByteArray accept(Feed feed);
Snapshot parse(const Edition &edition, const QByteArray &bytes);

}
