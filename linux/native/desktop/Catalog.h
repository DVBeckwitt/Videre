#pragma once

#include "core/models.h"
#include <QSet>
#include <QWidget>
#include <functional>
#include <memory>

namespace videre {

class App;
class CatalogModel;
class CatalogView;
class CatalogControls;
class CollectionPages;
class MusicShelf;

class Catalog final : public QWidget {
    Q_OBJECT
public:
    explicit Catalog(App &app, QWidget *parent = nullptr);

    ~Catalog() override;
    void setRelatedMode(bool enabled = true, const MediaItem &current = {});
    int relatedHeight() const;

    void setRoute(const QString &id, const MediaItem &listing = {});
    void setMusicShelves(const Items &listenAgain, const Items &forgotten, bool enabled = true);
    void setCollection(const QString &title, const QString &bucket);
    void cancelCollection();
    QSet<QString> watchedIds(const Items &items) const;
    void setPreview(const QString &title, const QString &subtitle, const Items &items, bool music);
    void setSubtitle(const QString &subtitle);
    void setPage(const QString &title, const QString &subtitle, const Items &items, bool music = false);
    void setLoading(const QString &title);
    void setMessage(const QString &title, const QString &message, bool retry = false, bool accounts = false);
    void appendItems(const Items &items);
    void setHasMore(bool more);
    void setMoreError(const QString &error);
    void focusResults();

signals:
    void relatedHeightChanged();
    void activated(const videre::MediaItem &item);
    void actionRequested(const QString &action, const videre::MediaItem &item);
    void playAllRequested(const videre::Items &items, bool shuffle);
    void pageActionRequested(const QString &action);
    void filterRequested(const QString &key, const QString &value);
    void retryRequested();
    void moreRequested();

private:
    void updateResults();
    void updateRelatedHeight();
    void applyLayout();
    void updateMusicShelves();
    void arrangeCollection();
    void readRemaining(std::function<void()> done = {});
    void updateLocalPage(bool emptyPage);
    void downloadAll();
    void showActions(const QModelIndex &index, const QPoint &position);
    void playAll(bool shuffle);
    MediaItem playbackItem(const QModelIndex &index) const;
    void resizeEvent(QResizeEvent *event) override;

    App &app_;
    QString route_;
    CatalogModel *model_;
    CatalogView *view_;
    CatalogControls *controls_;
    std::unique_ptr<CollectionPages> collection_;
    bool musicHome_ = false;
    MusicShelf *shelves_ = nullptr;
    CatalogView *listenAgain_ = nullptr;
    CatalogView *forgotten_ = nullptr;
};

}
