#pragma once

#include "core/models.h"
#include "podcast_feed.h"
#include <QSqlDatabase>
#include <optional>

namespace videre::podcasts {

MediaItem toItem(const Episode &episode, const QString &show);

class PodcastStore final {
public:
    enum class Access { ReadOnly, ReadWrite };
    explicit PodcastStore(const QString &directory, Access access = Access::ReadWrite);
    ~PodcastStore();
    Q_DISABLE_COPY_MOVE(PodcastStore)

    bool ready() const;
    QList<Subscription> subscriptions() const;
    QList<Episode> episodes(const QUrl &show) const;
    std::optional<MediaItem> find(const QString &episodeId) const;
    bool save(const Feed &feed);
    bool unsubscribe(const QUrl &url);
    bool setRefresh(const QUrl &url, int minutes);
    bool setDownloadLatest(const QUrl &url, bool enabled);
    std::optional<MediaItem> latestDownload(const Feed &feed) const;
    enum class RefreshResult { Failed, Cancelled };
    bool deferRefresh(const Subscription &show, QDateTime now, RefreshResult result);

private:
    bool replace(const Feed &feed);
    QSqlDatabase db_;
    bool ready_ = false;
};

}
