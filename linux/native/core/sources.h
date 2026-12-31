#pragma once

#include "core/app.h"
#include <QJsonArray>

namespace videre {

class PlaybackSources final : public QObject {
    Q_OBJECT
public:
    using Lookup = std::function<std::optional<MediaItem>(const MediaItem &)>;

    static PlaybackSources &forApp(App &app) {
        auto *sources = app.findChild<PlaybackSources *>(QString(), Qt::FindDirectChildrenOnly);
        return sources ? *sources : *new PlaybackSources(&app);
    }

    Lookup download;
    Lookup localSong;
    std::function<std::optional<Source>(const MediaItem &)> localVideo;
    std::function<std::optional<qint64>(const MediaItem &)> syncedPosition;

signals:
    void localVideoChanged();
    void lyricLineChanged(const QString &mediaKey, const QString &line);
    void lyricsRequested(const videre::MediaItem &item);
    void similarSongsRequested(const videre::MediaItem &item);
    void transcriptExportRequested(const videre::MediaItem &item, const QJsonArray &lines,
                                   const QString &language);
    void progressRecorded(const videre::MediaItem &item, qint64 positionMs,
                          qint64 durationMs, bool completed);

private:
    explicit PlaybackSources(App *app) : QObject(app) {}
};

}
