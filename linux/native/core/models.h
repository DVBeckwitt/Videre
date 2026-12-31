#pragma once

#include <QJsonObject>
#include <QList>
#include <QMap>
#include <QMetaType>
#include <QStringList>
#include <QUrl>
#include <functional>
#include <memory>

namespace videre {

enum class Kind { Video, Song, Channel, Playlist, Album, Artist, Podcast, Episode, LocalAudio, LocalVideo, Comment };
enum class Page { Home, Search, Music, Subscriptions, Playlists, History, WatchLater, Downloads, LocalMusic, Podcasts, Player, Settings, Details };
enum class QueryType { Popular, Trending, Search, Suggestions, Video, Channel, Playlist, Comments, MusicSearch, MusicHome, Artist, Album, Lyrics, Subscriptions, Feed, SponsorSegments };
enum class PlaybackStatus { Stopped, Loading, Playing, Paused, Error };
enum class Repeat { None, All, One };

struct MediaItem {
    QString id;
    QString title;
    QString author;
    QString authorId;
    Kind kind = Kind::Video;
    QUrl thumbnail;
    QUrl url;
    qint64 durationMs = 0;
    QString description;
    QString album;
    QString instanceId;
    bool isPublic = false;
    bool live = false;
    QJsonObject extra;
    bool isAudio() const;
    bool isPlayable() const;
    QString key() const;
    QJsonObject toJson() const;
    static MediaItem fromJson(const QJsonObject &data);
};

using Items = QList<MediaItem>;
using Headers = QMap<QByteArray, QByteArray>;

struct Instance {
    QString id;
    QString name;
    QUrl url;
    QJsonObject options;
};

struct Query {
    QueryType type = QueryType::Search;
    QString text;
    QString id;
    QString instanceId;
    QString continuation;
    int page = 1;
    QJsonObject options;
};

struct Result {
    Items items;
    QString continuation;
    QString error;
    QString instanceId;
    QJsonObject extra;
};

struct Stream {
    QUrl url;
    QString label;
    QString mime;
    QString language;
    qint64 size = 0;
    bool audioOnly = false;
    bool videoOnly = false;
    Headers headers;
};

struct Source {
    MediaItem item;
    QUrl url;
    QUrl audioUrl;
    Headers headers;
    QList<Stream> formats;
    QList<Stream> subtitles;
    QString instanceId;
    QString error;
    QJsonObject extra;
    std::shared_ptr<void> lease;
    std::function<bool()> retryable;
};

struct PlayerState {
    MediaItem item;
    PlaybackStatus status = PlaybackStatus::Stopped;
    qint64 positionMs = 0;
    qint64 durationMs = 0;
    qint64 bufferedMs = 0;
    double volume = 1.0;
    double rate = 1.0;
    bool muted = false;
    bool seekable = false;
    bool hasVideo = false;
    QString error;
    bool casting = false;
};

}

Q_DECLARE_METATYPE(videre::MediaItem)
Q_DECLARE_METATYPE(videre::Items)
Q_DECLARE_METATYPE(videre::Source)
Q_DECLARE_METATYPE(videre::Query)
Q_DECLARE_METATYPE(videre::Result)
Q_DECLARE_METATYPE(videre::PlayerState)
