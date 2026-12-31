#pragma once

#include "core/app.h"

namespace videre {

class AccountHistory;
class AccountPlaylists;
class Catalog;
class HomeDiscovery;
class Subscriptions;

class Browser final : public QObject {
    Q_OBJECT
public:
    Browser(App &app, Catalog *view);
    void open(const QString &route, const MediaItem &item = {});
    static QStringList playlists(const Store &store);
    static QUrl itemLink(const MediaItem &item);
    static bool canFindSimilarSongs(const Store &store, const MediaItem &item);
    void clear();
    bool isSearch() const { return route_ == "search" || route_ == "music-search"; }
    void showSearchDraft();
    void cancel();
    bool canResume(const QString &route, const MediaItem &item) const;
    void reload();
    void activate(const MediaItem &item);
    void action(const QString &name, const MediaItem &item);
    void subscribe(const MediaItem &item, bool enabled);

signals:
    void openRequested(const QString &route, const videre::MediaItem &item = {});
    void playlistReplaced(const QString &previous, const QString &destination);

private:
    void pageAction(const QString &name);
    void requestNext();
    void receive(quint64 id, const Result &result);
    void refreshAccountPage();
    void showCollection();
    void showPlaylists();
    QString createPlaylist(const QString &previous = {});
    void addToPlaylist(MediaItem item);
    void move(const MediaItem &item, int delta);

    App &app_;
    Store &store_;
    Catalog *view_;
    AccountHistory *accountHistory_;
    AccountPlaylists *accountPlaylists_;
    Subscriptions *subscriptions_;
    HomeDiscovery *discovery_;
    QString route_;
    MediaItem item_;
    QString collection_;
    QString title_;
    Query query_;
    quint64 pending_ = 0;
    quint64 preview_ = 0;
    bool music_ = false;
    bool hasPage_ = false;
    bool pendingDiscoveryPage_ = false;
};

}
