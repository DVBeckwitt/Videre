#include "Catalog.h"
#include "AccountHistory.h"
#include "Browser.h"
#include "CollectionPages.h"
#include "PlaylistResume.h"
#include "Subscriptions.h"
#include "VideoFilters.h"
#include "core/app.h"
#include "core/community.h"
#include "core/cover.h"
#include "core/durable.h"
#include "core/instance_presets.h"
#include "core/portable.h"
#include "core/watch.h"
#include "recommendations/profile_signals.h"
#include "recommendations/ratings.h"

#include <QAbstractListModel>
#include <QActionGroup>
#include <QApplication>
#include <QScrollBar>
#include <QBoxLayout>
#include <QCache>
#include <QContextMenuEvent>
#include <QDateTime>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QListView>
#include <QMenu>
#include <QMessageBox>
#include <QPointer>
#include <QPainter>
#include <QPainterPath>
#include <QPushButton>
#include <QShortcut>
#include <QStyle>
#include <QStyledItemDelegate>
#include <QTextDocument>
#include <QTextLayout>
#include <QWindow>
#include <utility>

#include <algorithm>
#include <cmath>
#include <numeric>
#include <optional>

namespace videre {

namespace {

QString kindLabel(Kind kind) {
    switch (kind) {
    case Kind::Video: return Catalog::tr("Video");
    case Kind::Song: return Catalog::tr("Song");
    case Kind::Channel: return Catalog::tr("Channel");
    case Kind::Playlist: return Catalog::tr("Playlist");
    case Kind::Album: return Catalog::tr("Album");
    case Kind::Artist: return Catalog::tr("Artist");
    case Kind::Podcast: return Catalog::tr("Podcast");
    case Kind::Episode: return Catalog::tr("Episode");
    case Kind::LocalAudio: return Catalog::tr("Local audio");
    case Kind::LocalVideo: return Catalog::tr("Local video");
    case Kind::Comment: return Catalog::tr("Comment");
    }
    return {};
}

QString name(const MediaItem &item) {
    return item.title.isEmpty() ? item.id : item.title;
}

bool watchable(const MediaItem &item) {
    return item.kind == Kind::Video && remoteVideo(item);
}

QString playlistFolder(const MediaItem &item) {
    if (item.kind == Kind::Playlist && item.id.startsWith("playlist:"))
        return item.extra.value("folder").toString();
    return {};
}

QString byline(const MediaItem &item) {
    if (item.kind == Kind::Comment && item.id.isEmpty())
        return Catalog::tr("Open to reveal");
    QStringList fields;
    if (!item.author.isEmpty() && item.author != item.title)
        fields.append(item.author);
    if (!item.album.isEmpty() && item.album != item.title)
        fields.append(item.album);
    const auto folder = playlistFolder(item);
    if (!folder.isEmpty())
        fields.append(folder);
    if (fields.isEmpty() || !item.isPlayable())
        fields.prepend(kindLabel(item.kind));
    return fields.join(QStringLiteral("  ·  "));
}

QString duration(const MediaItem &item) {
    if (item.live)
        return Catalog::tr("LIVE");
    if (item.durationMs <= 0)
        return {};
    const auto seconds = item.durationMs / 1000;
    auto two = [](qint64 part) { return QString::number(part).rightJustified(2, '0'); };
    const QString minutes = seconds >= 3600
        ? QString::number(seconds / 3600) + ":" + two(seconds / 60 % 60)
        : QString::number(seconds / 60);
    return minutes + ":" + two(seconds % 60);
}

enum class Order { Original, Title, Author, Duration };

}

class CatalogModel final : public QAbstractListModel {
    struct WatchState {
        std::optional<bool> manual;
        bool localPlayback = false;
        bool completed = false;
    };

    QHash<QString, WatchState> watchStates(const Items &items) const {
        QStringList keys;
        for (const auto &item : items) {
            if (watchable(item))
                keys.append(item.key());
        }
        QHash<QString, WatchState> states;
        if (keys.isEmpty())
            return states;
        for (const auto &record : store_.itemsByKeys("watchState", keys)) {
            const auto state = QJsonDocument::fromJson(record.extra.value("text").toString().toUtf8()).object();
            if (record.id != state.value("videoId").toString() || record.id.isEmpty())
                continue;
            WatchState watch;
            const auto manual = state.value("manualWatched");
            if (manual.isBool())
                watch.manual = manual.toBool();
            watch.localPlayback = state.value("localPlayback").toBool();
            watch.completed = state.value("completed").toBool();
            states.insert(record.id, watch);
        }
        return states;
    }

public:
    CatalogModel(App &app, QObject *parent)
        : QAbstractListModel(parent), store_(app.store()), community_(CommunityServices::forApp(app)) {}

    void reloadWatchState() {
        watch_ = watchStates(entries_);
        if (rowCount())
            emit dataChanged(index(0), index(rowCount() - 1));
    }

    static bool watched(const MediaItem &item, const WatchState &record) {
        if (item.kind != Kind::Video || item.url.isLocalFile())
            return false;
        if (record.manual.has_value())
            return *record.manual;
        const auto position = item.extra.value("positionMs").toInteger();
        const bool nearlyFinished = item.durationMs > 0 && position >= item.durationMs - item.durationMs / 10;
        return (record.localPlayback || position > 0) && (record.completed || nearlyFinished);
    }

    bool watched(const MediaItem &item) const { return watched(item, watch_.value(item.id)); }

    QSet<QString> watchedIds(const Items &items) const {
        const auto states = watchStates(items);
        QSet<QString> ids;
        for (const auto &item : items)
            if (watched(item, states.value(item.id)))
                ids.insert(item.id);
        return ids;
    }

    void markWatched(const MediaItem &item, bool value) {
        const auto original = watch_.value(item.id);
        const QJsonObject state{{"videoId", item.id}, {"manualWatched", value},
                                {"localPlayback", original.localPlayback}, {"completed", value && original.completed}};
        MediaItem record;
        record.id = item.id;
        const auto previous = store_.itemsByKeys("watchState", {record.key()});
        if (!previous.isEmpty())
            preserveOrigin(record, previous.first());
        preserveOrigin(record, item);
        record.extra["text"] = QString::fromUtf8(QJsonDocument(state).toJson(QJsonDocument::Compact));
        store_.save("watchState", record);
    }

    QString subtitle(const QModelIndex &index) const {
        const auto &entry = item(index);
        const auto text = watched(entry) ? Catalog::tr("Watched · %1").arg(byline(entry)) : byline(entry);
        const auto label = communityLabels_.value(sourceRow(index));
        return label.isEmpty() || masked(index) ? text : label + " · " + text;
    }

    bool hasLabels(const QModelIndex &index) const { return communityLabels_.contains(sourceRow(index)); }
    int hiddenCount() const { return hiddenCount_; }
    bool showingHidden() const { return showingHidden_; }

    bool masked(const QModelIndex &index) const { return masked_.contains(sourceRow(index)); }

    void reveal(const QModelIndex &index) {
        const int row = sourceRow(index);
        entries_[row] = masked_.take(row);
        watch_.insert(watchStates({entries_.at(row)}));
        emit dataChanged(index, index);
    }

    bool reloadFilters(bool showHidden) {
        if (source_.isEmpty())
            return false;
        const auto filter = filter_;
        const auto order = order_;
        replace(source_, route_, music_, showHidden);
        if (!filter.isEmpty() || order != Order::Original)
            arrange(filter, order);
        return true;
    }

    int rowCount(const QModelIndex &parent = {}) const override {
        return parent.isValid() ? 0 : rows_.size();
    }
    int sourceRow(const QModelIndex &index) const { return rows_.at(index.row()); }
    QModelIndex indexForRow(int row) const { return index(rows_.indexOf(row)); }
    const MediaItem &item(const QModelIndex &index) const { return entries_.at(sourceRow(index)); }

    int playlistOccurrence(const QModelIndex &index) {
        const int row = sourceRow(index);
        while (occurrences_.size() <= row) {
            const auto &entry = entries_.at(occurrences_.size());
            const bool edited = profile::editedTimeline(entry.extra);
            const auto edit = edited ? entry.extra.value("sponsorEditId").toString() : QString{};
            occurrences_.append(edited && edit.isEmpty() ? -1 : occurrenceCounts_[{entry.key(), edit}]++);
        }
        return occurrences_.at(row);
    }

    bool matchesPosition(const QModelIndex &index, const PlaylistPosition &position) {
        return position.matches(item(index)) && playlistOccurrence(index) == position.occurrence;
    }

    QVariant data(const QModelIndex &index, int role) const override {
        if (!index.isValid() || index.row() >= rows_.size())
            return {};
        const auto &entry = item(index);
        switch (role) {
        case Qt::DisplayRole: return name(entry);
        case Qt::ToolTipRole: {
            QString text = name(entry) + "\n" + subtitle(index);
            const auto reason = entry.extra.value("recommendationReason").toString();
            if (!reason.isEmpty())
                text += "\n" + reason;
            return Qt::convertFromPlainText(text, Qt::WhiteSpaceNormal);
        }
        case Qt::AccessibleTextRole: return name(entry) + ", " + subtitle(index) + " " + duration(entry);
        default: return {};
        }
    }

    void replace(const Items &entries, const QString &route, bool music = false, bool showHidden = false) {
        beginResetModel();
        route_ = route;
        filterVideos_ = route.isEmpty() || route == "home" || route == "trending"
            || route == "feed" || route == "local-feed" || route == "search";
        music_ = music;
        discovery_ = filterVideos_ || route == "music" || route == "music-search" || route == "radio";
        source_ = discovery_ ? entries : Items{};
        showingHidden_ = showHidden;
        hiddenCount_ = 0;
        communityLabels_.clear();
        masked_.clear();
        occurrences_.clear();
        occurrenceCounts_.clear();
        entries_ = project(entries, 0);
        watch_ = watchStates(entries_);
        filter_.clear();
        order_ = Order::Original;
        rows_.resize(entries_.size());
        std::iota(rows_.begin(), rows_.end(), 0);
        endResetModel();
    }

    void append(const Items &page) {
        if (discovery_)
            source_.append(page);
        const auto entries = project(page, entries_.size());
        watch_.insert(watchStates(entries));
        if (entries.isEmpty())
            return;
        if (!filter_.isEmpty() || order_ != Order::Original) {
            entries_.append(entries);
            arrange(filter_, order_);
            return;
        }
        const int previous = rowCount();
        beginInsertRows({}, previous, previous + entries.size() - 1);
        entries_.append(entries);
        rows_.resize(entries_.size());
        std::iota(rows_.begin() + previous, rows_.end(), previous);
        endInsertRows();
    }

    void arrange(const QString &filter, Order order) {
        beginResetModel();
        filter_ = filter;
        order_ = order;
        rows_.clear();
        rows_.reserve(entries_.size());
        for (int i = 0; i < entries_.size(); ++i) {
            const auto &entry = entries_.at(i);
            if (filter.isEmpty() || entry.title.contains(filter, Qt::CaseInsensitive)
                || entry.author.contains(filter, Qt::CaseInsensitive)
                || entry.album.contains(filter, Qt::CaseInsensitive)
                || playlistFolder(entry).contains(filter, Qt::CaseInsensitive))
                rows_.append(i);
        }
        if (order != Order::Original) {
            std::stable_sort(rows_.begin(), rows_.end(), [&](int a, int b) {
                const auto &left = entries_.at(a);
                const auto &right = entries_.at(b);
                if (order == Order::Duration)
                    return left.durationMs > right.durationMs;
                if (order == Order::Author)
                    return QString::compare(left.author, right.author, Qt::CaseInsensitive) < 0;
                return QString::compare(left.title, right.title, Qt::CaseInsensitive) < 0;
            });
        }
        endResetModel();
    }

    bool empty() const { return entries_.isEmpty(); }
    bool originalOrder() const { return filter_.isEmpty() && order_ == Order::Original; }
    Order order() const { return order_; }

    bool hasPlayable() const {
        return std::any_of(rows_.cbegin(), rows_.cend(), [&](int row) { return entries_.at(row).isPlayable(); });
    }

private:
    Items project(const Items &items, int offset) {
        if (!discovery_ || items.isEmpty())
            return items;
        const auto saved = filterVideos_ ? store_.items("filters") : Items{};
        if (saved.isEmpty() && !community_.lookup)
            return items;
        const VideoFilters filters(saved);
        const auto now = QDateTime::currentDateTime();
        const bool feed = route_ == "feed" || route_ == "local-feed";
        Items visible;
        visible.reserve(items.size());
        for (const auto &item : items) {
            if (item.url.isLocalFile() || item.extra.value("libraryPath").toBool()) {
                visible.append(item);
                continue;
            }
            const auto visibility = item.kind == Kind::Video ? filters.visibility(item, now) : VideoFilters::Visibility::Show;
            const bool masked = visibility == VideoFilters::Visibility::Mask;
            if (visibility == VideoFilters::Visibility::Hide || (masked && !feed && route_ != "search"))
                continue;

            const int row = offset + visible.size();
            const bool candidate = music_ ? item.kind == Kind::Song
                                          : item.kind == Kind::Video || item.kind == Kind::Channel;
            if (candidate) {
                const auto match = community_.view(item, music_);
                if (match.hidden) {
                    ++hiddenCount_;
                    if (!showingHidden_)
                        continue;
                }
                if (!match.labels.isEmpty())
                    communityLabels_.insert(row, match.labels.join(" · "));
                else if (match.hidden)
                    communityLabels_.insert(row, Catalog::tr("Hidden in browsing"));
            }
            if (masked) {
                masked_.insert(row, item);
                MediaItem mask;
                mask.kind = Kind::Comment;
                mask.title = Catalog::tr("Filtered video");
                visible.append(mask);
            } else {
                visible.append(item);
            }
        }
        return visible;
    }

    Store &store_;
    CommunityServices &community_;
    QHash<int, QString> communityLabels_;
    int hiddenCount_ = 0;
    bool showingHidden_ = false;
    bool music_ = false;
    bool discovery_ = false;
    QHash<QString, WatchState> watch_;
    QHash<int, MediaItem> masked_;
    QString route_;
    bool filterVideos_ = false;
    Items source_;
    Items entries_;
    QList<int> rows_;
    QList<int> occurrences_;
    QHash<QPair<QString, QString>, int> occurrenceCounts_;
    QString filter_;
    Order order_ = Order::Original;
};

class CatalogView final : public QListView {
public:
    CatalogView(App &app, CatalogModel *model, QWidget *parent);
    ~CatalogView() override { resetArtwork(); }
    void resetArtwork();
    void setImpressionPage(const QString &route) {
        impressionProfile_ = (route == "home" || route == "music") ? app_.store().profileId() : QString{};
        impressionMusic_ = route == "music";
        resetImpressions();
    }
    void notePainted(const QModelIndex &index);
    void updateLayout();
    const QPixmap *artwork(const QModelIndex &index);
    QRect logicalMenuRect(const QRect &rect) const;
    QRect menuRect(const QRect &rect) const {
        return QStyle::visualRect(layoutDirection(), rect, logicalMenuRect(rect));
    }

    WatchData watchData(const QModelIndex &index) {
        const auto &item = model_->item(index);
        if (savedPage || !watch_.lookup || !item.isPublic || !item.url.isEmpty() || !watchable(item)
            || item.extra.value("cachedAt").toInteger() > 0
            || restrictedPlaybackOrigin(item)
            || !isVisible() || !viewport()->rect().intersects(visualRect(index)))
            return {};
        visibleVideos_.insert(index.row(), item.id);
        return watch_.view(item, false, showThumbnails);
    }

    bool savedPage = false;
    bool grid = true;
    int density = 0;
    bool music = false;
    bool showThumbnails = true;
    bool cards() const { return grid && showThumbnails; }
    std::function<void(const QModelIndex &, const QPoint &)> menu;
    std::function<void(const QModelIndex &)> open;

private:
    void resizeEvent(QResizeEvent *event) override {
        QListView::resizeEvent(event);
        updateLayout();
    }

    void hideEvent(QHideEvent *event) override {
        painted_.clear();
        cancelRequests();
        QListView::hideEvent(event);
    }

    void contextMenuEvent(QContextMenuEvent *event) override {
        const bool keyboard = event->reason() == QContextMenuEvent::Keyboard;
        const auto index = keyboard ? currentIndex() : indexAt(event->pos());
        if (index.isValid()) {
            if (!selectionModel()->isSelected(index))
                setCurrentIndex(index);
            menu(index, keyboard ? viewport()->mapToGlobal(menuRect(visualRect(index)).center()) : event->globalPos());
        }
    }

    void keyPressEvent(QKeyEvent *event) override {
        const auto index = currentIndex();
        if (index.isValid()) {
            switch (event->key()) {
            case Qt::Key_Space:
            case Qt::Key_Return:
            case Qt::Key_Enter:
                if (!event->isAutoRepeat())
                    open(index);
                return;
            case Qt::Key_F10:
                if (event->modifiers() != Qt::ShiftModifier)
                    break;
                [[fallthrough]];
            case Qt::Key_Menu:
                menu(index, viewport()->mapToGlobal(menuRect(visualRect(index)).center()));
                return;
            }
        }
        QListView::keyPressEvent(event);
    }

    void mousePressEvent(QMouseEvent *event) override {
        pressed_ = event->pos();
        selecting_ = event->modifiers().testAnyFlags(Qt::ControlModifier | Qt::ShiftModifier);
        QListView::mousePressEvent(event);
    }

    void resetImpressions() {
        painted_.clear();
        reported_.clear();
    }
    bool activePage() const {
        return !impressionProfile_.isEmpty() && isVisible() && !window()->isMinimized()
            && QApplication::activeWindow() == window() && app_.store().profileId() == impressionProfile_;
    }
    QString impressionProfile_;
    bool impressionMusic_ = false;
    bool flushPending_ = false;
    QSet<int> painted_;
    QSet<int> reported_;

    void cancelRequests();
    void requestImages();
    void scrollContentsBy(int dx, int dy) override;

    App &app_;
    CatalogModel *model_;
    WatchServices &watch_;
    QHash<int, QString> visibleVideos_;
    QSize artworkSize_;
    QSet<int> waiting_;
    QPoint pressed_;
    bool selecting_ = false;
    QHash<quint64, int> pending_;
    QSet<int> unavailable_;
    static constexpr int artworkBudgetBytes = 32 * 1024 * 1024;
    QCache<int, QPixmap> images_{artworkBudgetBytes};
};

class CatalogDelegate final : public QStyledItemDelegate {
public:
    CatalogDelegate(CatalogView *view, CatalogModel *model)
        : QStyledItemDelegate(view), view_(view), model_(model) {}

    QSize sizeHint(const QStyleOptionViewItem &, const QModelIndex &) const override {
        return view_->gridSize();
    }

    void paint(QPainter *painter, const QStyleOptionViewItem &option, const QModelIndex &index) const override;

private:
    CatalogView *view_;
    CatalogModel *model_;
};

CatalogView::CatalogView(App &app, CatalogModel *model, QWidget *parent)
    : QListView(parent), app_(app), model_(model), watch_(WatchServices::forApp(app)) {
    setObjectName("catalogResults");
    setAccessibleName(Catalog::tr("Results"));
    setFrameShape(QFrame::NoFrame);
    setBackgroundRole(QPalette::Window);
    viewport()->setBackgroundRole(QPalette::Window);
    setViewMode(QListView::IconMode);
    setResizeMode(QListView::Adjust);
    setMovement(QListView::Static);
    setSelectionMode(QAbstractItemView::ExtendedSelection);
    setEditTriggers(QAbstractItemView::NoEditTriggers);
    setUniformItemSizes(true);
    setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
    setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    setMouseTracking(true);
    setCursor(Qt::PointingHandCursor);
    updateLayout();
    setModel(model_);
    setItemDelegate(new CatalogDelegate(this, model_));
    connect(this, &QListView::clicked, this, [this](const QModelIndex &index) {
        if (selecting_)
            return;
        if (menuRect(visualRect(index)).contains(pressed_))
            menu(index, viewport()->mapToGlobal(pressed_));
        else
            open(index);
    });
    connect(&watch_, &WatchServices::changed, this, [this](const QString &id) {
        if (!isVisible())
            return;
        if (id.isEmpty()) {
            viewport()->update();
            return;
        }
        for (auto it = visibleVideos_.cbegin(); it != visibleVideos_.cend(); ++it)
            if (it.value() == id)
                viewport()->update(visualRect(model_->index(it.key())));
    });
    connect(model_, &QAbstractItemModel::modelAboutToBeReset, this, &CatalogView::cancelRequests);
    connect(model_, &QAbstractItemModel::modelAboutToBeReset, this, &CatalogView::resetImpressions);
    connect(&app_.store(), &Store::profileAboutToChange, this, [this] { setImpressionPage({}); });
    connect(&app_.store(), &Store::settingChanged, this, [this](const QString &key) {
        if (key == "incognito" || key == "rememberHistory" || key == "recommendations") {
            resetImpressions();
            viewport()->update();
        }
    });
    connect(qApp, &QGuiApplication::focusWindowChanged, this, [this](QWindow *focused) {
        painted_.clear();
        if (focused && focused == window()->windowHandle() && !impressionProfile_.isEmpty())
            viewport()->update();
    });
    connect(verticalScrollBar(), &QScrollBar::sliderReleased, this, [this] { viewport()->update(); });
    connect(&app_, &App::imageReady, this, [this](quint64 id, const QImage &image) {
        const auto request = pending_.find(id);
        if (request == pending_.end())
            return;
        const auto index = model_->index(request.value());
        pending_.erase(request);
        const int row = model_->sourceRow(index);
        if (image.isNull()) {
            unavailable_.insert(row);
        } else {
            const auto cover = image.width() <= artworkSize_.width() && image.height() <= artworkSize_.height()
                ? image : image.scaled(artworkSize_, Qt::KeepAspectRatio, Qt::SmoothTransformation);
            images_.insert(row, new QPixmap(QPixmap::fromImage(cover)), cover.width() * cover.height() * 4);
        }
        update(index);
        requestImages();
    });
}

void CatalogView::notePainted(const QModelIndex &index) {
    if (!activePage() || reported_.contains(index.row()) || verticalScrollBar()->isSliderDown()
        || !profile_signals::eligible(model_->item(index), impressionMusic_))
        return;
    painted_.insert(index.row());
    if (flushPending_)
        return;
    flushPending_ = true;
    QMetaObject::invokeMethod(this, [this] {
        flushPending_ = false;
        const auto painted = std::exchange(painted_, {});
        if (painted.isEmpty() || !activePage() || verticalScrollBar()->isSliderDown())
            return;
        const auto visible = viewport()->visibleRegion();
        Items batch;
        for (int row : painted) {
            const auto index = model_->index(row);
            if (index.isValid() && visible.intersects(visualRect(index).adjusted(4, 4, -4, -4))
                && !model_->masked(index)) {
                reported_.insert(row);
                batch.append(model_->item(index));
            }
        }
        recordRecommendationImpressions(app_.store(), impressionMusic_, batch);
    }, Qt::QueuedConnection);
}

void CatalogView::cancelRequests() {
    visibleVideos_.clear();
    waiting_.clear();
    const auto pending = std::exchange(pending_, {});
    for (const auto id : pending.keys())
        app_.cancel(id);
}

void CatalogView::resetArtwork() {
    cancelRequests();
    images_.clear();
    unavailable_.clear();
}

void CatalogView::scrollContentsBy(int dx, int dy) {
    QListView::scrollContentsBy(dx, dy);
    visibleVideos_.removeIf([this](const auto &entry) {
        return !viewport()->rect().intersects(visualRect(model_->index(entry.key())));
    });
    reported_.removeIf([this](int row) {
        return !viewport()->rect().intersects(visualRect(model_->index(row)));
    });
    for (const auto id : pending_.keys()) {
        if (!visualRect(model_->index(pending_.value(id))).intersects(viewport()->rect())) {
            pending_.remove(id);
            app_.cancel(id);
        }
    }
    requestImages();
}

void CatalogView::requestImages() {
    constexpr int maxConcurrentCovers = 8;
    while (pending_.size() < maxConcurrentCovers && !waiting_.isEmpty()) {
        const int row = *waiting_.cbegin();
        waiting_.remove(row);
        const auto index = model_->index(row);
        if (visualRect(index).intersects(viewport()->rect()))
            pending_.insert(app_.image(model_->item(index), artworkSize_), row);
    }
}

const QPixmap *CatalogView::artwork(const QModelIndex &index) {
    const int row = model_->sourceRow(index);
    if (auto *image = images_.object(row))
        return image;
    if (!isVisible())
        return nullptr;
    const auto &item = model_->item(index);
    if (savedPage || item.extra.value("cachedAt").toInteger() > 0)
        return nullptr;
    if (item.kind == Kind::Playlist && item.id.startsWith("playlist:") && item.extra.contains("cover")
        && !unavailable_.contains(row)) {
        const auto cover = playlistCover(item);
        if (!cover.isNull()) {
            images_.insert(row, new QPixmap(QPixmap::fromImage(cover)), cover.width() * cover.height() * 4);
            return images_.object(row);
        }
        unavailable_.insert(row);
    }
    if ((!item.thumbnail.isEmpty() || item.extra.value("libraryPath").toBool())
        && !unavailable_.contains(row)
        && std::find(pending_.cbegin(), pending_.cend(), index.row()) == pending_.cend()) {
        waiting_.insert(index.row());
        requestImages();
    }
    return nullptr;
}

void CatalogView::updateLayout() {
    const int em = fontMetrics().height();
    const int width = qMax(1, viewport()->width());
    const int minCard = em * ((music ? 11 : 15) + density * 3);
    const int columns = cards() ? qMax(1, width / minCard) : 1;
    // QListView wraps a grid cell when its right edge reaches the viewport boundary.
    const int cellWidth = qMax(1, viewport()->rect().right() / columns);
    const int cover = qMax(1, cellWidth - 24);
    const int imageHeight = music ? cover : cover * 9 / 16;
    const int normalRow = showThumbnails ? qMax(80, 3 * em + 24) : 2 * em + 32;
    const int rowHeight = qMax(2 * em + 16, normalRow + density * em);
    const int cellHeight = cards() ? imageHeight + 3 * em + 42 : rowHeight;
    const int visibleRows = viewport()->height() / cellHeight + 2;
    const int bytesPerCover = artworkBudgetBytes / (columns * visibleRows);
    const QSize maximum = music ? QSize(320, 320) : QSize(480, 270);
    const double scale = std::min(1.0, std::sqrt(double(bytesPerCover) / (maximum.width() * maximum.height() * 4)));
    artworkSize_ = QSize(qMax(1, int(maximum.width() * scale)), qMax(1, int(maximum.height() * scale)));
    const QSize size(cellWidth, cellHeight);
    if (gridSize() != size)
        setGridSize(size);
}

QRect CatalogView::logicalMenuRect(const QRect &rect) const {
    const int size = qMax(32, fontMetrics().height() * 2);
    return QRect(rect.right() - size - 7,
                 cards() ? rect.bottom() - 3 * fontMetrics().height() - 19
                      : rect.center().y() - size / 2,
                 size, size);
}

namespace {

void paintCover(QPainter &painter, const QRect &area, const QPixmap *cover, const QImage &alternate,
                const MediaItem &item,
                const QStyleOptionViewItem &option, bool hovered, bool grid) {
    const auto &palette = option.palette;
    painter.save();
    const auto accent = palette.color(QPalette::Highlight);
    QPainterPath shape;
    shape.addRoundedRect(area, 8, 8);
    painter.setClipPath(shape, Qt::IntersectClip);
    if (cover || !alternate.isNull()) {
        const auto size = cover ? cover->size() : alternate.size();
        const QSize scaled = size.scaled(area.size(), Qt::KeepAspectRatioByExpanding);
        QRect target({}, scaled);
        target.moveCenter(area.center());
        painter.setRenderHint(QPainter::SmoothPixmapTransform);
        if (cover)
            painter.drawPixmap(target, *cover);
        else
            painter.drawImage(target, alternate);
    } else {
        QLinearGradient gradient(area.topLeft(), area.bottomRight());
        QColor tint = accent;
        tint.setAlpha(52);
        gradient.setColorAt(0, tint);
        gradient.setColorAt(1, palette.color(QPalette::Base));
        painter.fillRect(area, gradient);
        painter.setPen(accent);
        auto font = painter.font();
        font.setPixelSize(qBound(16, area.height() / 3, 54));
        font.setWeight(QFont::Bold);
        painter.setFont(font);
        painter.drawText(area, Qt::AlignCenter, name(item).simplified().left(1).toUpper());
    }
    if (hovered && item.isPlayable()) {
        painter.fillRect(area, QColor(0, 0, 0, 80));
        painter.setPen(Qt::NoPen);
        painter.setBrush(accent);
        painter.drawEllipse(area.center(), 19, 19);
        painter.setBrush(palette.highlightedText());
        const QPoint center = area.center();
        painter.drawPolygon(QPolygon({center + QPoint(-5, -8), center + QPoint(8, 0), center + QPoint(-5, 8)}));
    }
    painter.restore();
    const QString time = duration(item);
    if (!grid || time.isEmpty())
        return;
    painter.save();
    QFont font = painter.font();
    font.setWeight(QFont::DemiBold);
    painter.setFont(font);
    const QFontMetrics metrics(font);
    QRect badge(0, 0, metrics.horizontalAdvance(time) + 12, metrics.height() + 4);
    badge.moveBottomRight(area.bottomRight() - QPoint(6, 6));
    badge = QStyle::visualRect(option.direction, area, badge);
    painter.setBrush(item.live ? QColor(182, 22, 47) : QColor(0, 0, 0, 202));
    painter.setPen(Qt::NoPen);
    painter.drawRoundedRect(badge, 4, 4);
    painter.setPen(Qt::white);
    painter.drawText(badge, Qt::AlignCenter, time);
    painter.restore();
}

}

void CatalogDelegate::paint(QPainter *painter, const QStyleOptionViewItem &option,
                            const QModelIndex &index) const {
    const auto &entry = model_->item(index);
    view_->notePainted(index);
    const auto watch = view_->watchData(index);
    const auto &palette = option.palette;
    const bool hovered = option.state.testFlag(QStyle::State_MouseOver);
    const bool focused = option.state.testFlag(QStyle::State_HasFocus);
    const bool selected = option.state.testFlag(QStyle::State_Selected) && view_->hasFocus();
    const bool grid = view_->cards();
    const QRect card = option.rect.adjusted(4, 4, -4, -4);
    const auto visual = [&option](const QRect &rect) {
        return QStyle::visualRect(option.direction, option.rect, rect);
    };
    const auto alignment = QStyle::visualAlignment(option.direction, Qt::AlignLeading);
    const QRect menu = view_->logicalMenuRect(option.rect);
    const int em = option.fontMetrics.height();
    const int coverWidth = grid ? card.width() - 16
        : qMin((card.height() - 16) * (view_->music ? 1 : 16) / (view_->music ? 1 : 9), card.width() / 3);
    const int coverHeight = grid ? (view_->music ? coverWidth : coverWidth * 9 / 16) : card.height() - 16;
    const QRect image(card.left() + 8, card.top() + 8, coverWidth, coverHeight);
    painter->save();
    painter->setClipRect(card, Qt::IntersectClip);
    painter->setRenderHint(QPainter::Antialiasing);
    painter->setPen(focused || selected ? QPen(palette.highlight(), focused ? 2 : 1) : QPen(Qt::NoPen));
    painter->setBrush(hovered || focused || selected ? palette.button() : palette.alternateBase());
    painter->drawRoundedRect(card.adjusted(1, 1, -1, -1), 12, 12);
    if (view_->showThumbnails) {
        const auto *cover = watch.thumbnail.isNull() ? view_->artwork(index) : nullptr;
        paintCover(*painter, visual(image), cover, watch.thumbnail, entry, option, hovered, grid);
    }

    const int x = grid || !view_->showThumbnails ? image.left() + 4 : image.right() + 14;
    const int y = grid ? image.bottom() + 10 : card.center().y() - em;
    int right = menu.left() - 4;
    painter->setPen(palette.color(QPalette::PlaceholderText));
    if (!grid && !duration(entry).isEmpty() && right - x > 12 * em) {
        const auto time = duration(entry);
        const int width = option.fontMetrics.horizontalAdvance(time);
        painter->drawText(visual(QRect(right - width, y, width, em * 2)), Qt::AlignCenter, time);
        right -= width + em;
    }
    auto titleFont = option.font;
    titleFont.setWeight(QFont::DemiBold);
    painter->setFont(titleFont);
    painter->setPen(palette.color(QPalette::Text));
    QString title = (watch.title.isEmpty() ? name(entry) : watch.title).simplified();
    const QFontMetrics titleMetrics(titleFont);
    const int width = qMax(0, right - x);
    auto lineRect = visual(QRect(x, y, width, em));
    if (grid && width > 0 && titleMetrics.horizontalAdvance(title) > width) {
        QTextLayout layout(title, titleFont);
        QTextOption textOption;
        textOption.setAlignment(alignment);
        textOption.setWrapMode(QTextOption::WrapAtWordBoundaryOrAnywhere);
        layout.setTextOption(textOption);
        layout.beginLayout();
        auto line = layout.createLine();
        line.setLineWidth(width);
        layout.endLayout();
        line.draw(painter, lineRect.topLeft());
        title = title.mid(line.textLength());
        lineRect.translate(0, em);
    }
    painter->drawText(lineRect, alignment | Qt::AlignVCenter, titleMetrics.elidedText(title, Qt::ElideRight, width));
    painter->setFont(option.font);
    painter->setPen(palette.color(QPalette::PlaceholderText));
    painter->drawText(lineRect.translated(0, em + 3), alignment | Qt::AlignVCenter,
                      option.fontMetrics.elidedText(model_->subtitle(index), Qt::ElideRight, width));
    painter->setPen(Qt::NoPen);
    painter->setBrush(palette.placeholderText());
    const auto menuCenter = visual(menu).center();
    for (int offset : {-6, 0, 6})
        painter->drawEllipse(menuCenter + QPoint(0, offset), 2, 2);
    painter->restore();
}

namespace {

class Heading final : public QLabel {
public:
    Heading(QWidget *parent, const QString &style) : QLabel(parent) {
        setObjectName(style);
        setTextFormat(Qt::PlainText);
        setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    }
    void setContent(const QString &text) {
        full_ = text.simplified();
        setToolTip(Qt::convertFromPlainText(full_));
        setVisible(!full_.isEmpty());
        updateText();
    }
private:
    void resizeEvent(QResizeEvent *event) override {
        QLabel::resizeEvent(event);
        updateText();
    }
    void updateText() { setText(fontMetrics().elidedText(full_, Qt::ElideRight, width())); }
    QString full_;
};

class WelcomeMark final : public QWidget {
public:
    explicit WelcomeMark(QWidget *parent) : QWidget(parent) {
        setFixedSize(104, 78);
    }
    void paintEvent(QPaintEvent *) override {
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        const auto accent = palette().color(QPalette::Highlight);
        painter.setPen(Qt::NoPen);
        QColor halo = accent;
        halo.setAlpha(24);
        painter.setBrush(halo);
        painter.drawEllipse(QPoint(52, 39), 39, 39);
        painter.setBrush(accent);
        painter.drawRoundedRect(QRect(23, 18, 58, 42), 12, 12);
        painter.setBrush(palette().highlightedText());
        painter.drawPolygon(QPolygon({{46, 28}, {64, 39}, {46, 50}}));
    }
};

}

class CatalogControls final : public QObject {
public:
    explicit CatalogControls(Catalog *owner, CatalogView *view) : QObject(owner) {
        auto *layout = new QVBoxLayout(owner);
        layout->setContentsMargins(12, 8, 12, 8);
        layout->setSpacing(8);
        auto *heading = new QHBoxLayout;
        auto *titles = new QVBoxLayout;
        titles->setSpacing(2);
        title = new Heading(owner, "title");
        subtitle = new Heading(owner, "muted");
        titles->addWidget(title);
        titles->addWidget(subtitle);
        heading->addLayout(titles, 1);
        quick = new QPushButton(owner);
        heading->addWidget(quick);
        page = new QPushButton(tr("Options"), owner);
        heading->addWidget(page);
        layout->addLayout(heading);

        tools = new QWidget(owner);
        tools->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        toolbar = new QHBoxLayout(tools);
        toolbar->setContentsMargins(0, 0, 0, 0);
        toolbar->setSpacing(6);
        filter = new QLineEdit(tools);
        filter->setPlaceholderText(tr("Filter this list"));
        filter->setAccessibleName(filter->placeholderText());
        filter->setClearButtonEnabled(true);
        filter->setMinimumWidth(58);
        toolbar->addWidget(filter, 1);
        play = new QPushButton(tr("Play all"), tools);
        play->setObjectName("primary");
        shuffle = new QPushButton(tr("Shuffle"), tools);
        sort = new QPushButton(tr("Sort"), tools);
        mode = new QPushButton(tools);
        mode->setAccessibleName(tr("Change layout"));
        auto *actions = new QHBoxLayout;
        actions->setSpacing(toolbar->spacing());
        for (auto *button : {play, shuffle, sort, mode})
            actions->addWidget(button);
        toolbar->addLayout(actions);
        layout->addWidget(tools);
        layout->addWidget(view, 1);

        empty = new QWidget(owner);
        auto *center = new QVBoxLayout(empty);
        center->addStretch();
        mark = new WelcomeMark(empty);
        center->addWidget(mark, 0, Qt::AlignHCenter);
        message = new QLabel(empty);
        message->setTextFormat(Qt::PlainText);
        message->setWordWrap(true);
        message->setAlignment(Qt::AlignCenter);
        center->addWidget(message);
        presets = new QWidget(empty);
        auto *choices = new QHBoxLayout(presets);
        choices->setContentsMargins(0, 0, 0, 0);
        for (const auto &preset : instancePresets()) {
            auto *choice = new QPushButton(preset.name, presets);
            choice->setObjectName("instancePreset-" + preset.key);
            choice->setAccessibleDescription(preset.url.toDisplayString());
            choice->setToolTip(preset.url.toDisplayString());
            choices->addWidget(choice);
            connect(choice, &QPushButton::clicked, owner, [owner, key = preset.key] {
                emit owner->pageActionRequested("add-instance:" + key);
            });
        }
        center->addWidget(presets, 0, Qt::AlignHCenter);
        retry = new QPushButton(tr("Try again"), empty);
        accounts = new QPushButton(tr("Connect an instance"), empty);
        accounts->setObjectName("primary");
        library = new QPushButton(tr("Browse local music"), empty);
        for (auto *button : {retry, accounts, library})
            center->addWidget(button, 0, Qt::AlignHCenter);
        center->addStretch();
        layout->addWidget(empty, 1);

        auto *footer = new QHBoxLayout;
        error = new Heading(owner, "muted");
        footer->addWidget(error, 1);
        community = new QPushButton(owner);
        community->setObjectName("communityHidden");
        footer->addWidget(community);
        more = new QPushButton(tr("Load more"), owner);
        footer->addWidget(more);
        layout->addLayout(footer);
    }

    void fitToolbar(int width) {
        constexpr int compactWidth = 445;
        const auto margins = tools->parentWidget()->layout()->contentsMargins();
        const int available = width - margins.left() - margins.right();
        const int gap = toolbar->spacing();
        int actions = sort->sizeHint().width();
        for (const auto *button : {play, mode})
            if (!button->isHidden())
                actions += gap + button->sizeHint().width();
        const int withShuffle = actions + gap + shuffle->sizeHint().width();
        const bool showShuffle = !play->isHidden() && width >= compactWidth && withShuffle <= available;
        shuffle->setVisible(showShuffle);
        const int required = filter->minimumWidth() + gap + (showShuffle ? withShuffle : actions);
        toolbar->setDirection(required > available ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
    }

    bool rememberPlaylist = false;
    QString playlistId;
    QString playlistTitle;
    QBoxLayout *toolbar;
    Heading *title, *subtitle, *error;
    QWidget *tools, *empty, *mark, *presets;
    QLineEdit *filter;
    QLabel *message;
    QPushButton *quick, *page, *play, *shuffle, *sort, *mode, *retry, *accounts, *library, *community, *more;
};


Catalog::Catalog(App &app, QWidget *parent)
    : QWidget(parent), app_(app), model_(new CatalogModel(app, this)),
      view_(new CatalogView(app, model_, this)), controls_(new CatalogControls(this, view_)) {
    auto *ui = controls_;
    setFocusProxy(view_);
    auto reloadFilters = [this](bool showHidden = false) {
        const int scroll = view_->verticalScrollBar()->value();
        if (!model_->reloadFilters(showHidden))
            return;
        view_->resetArtwork();
        updateResults();
        view_->verticalScrollBar()->setValue(scroll);
    };
    connect(ui->community, &QPushButton::clicked, this, [this, reloadFilters] {
        reloadFilters(!model_->showingHidden());
    });
    connect(&CommunityServices::forApp(app), &CommunityServices::changed, this, [reloadFilters] { reloadFilters(); });
    connect(&app_.store(), &Store::collectionChanged, this, [this, reloadFilters](const QString &name) {
        if (name == "watchState")
            model_->reloadWatchState();
        if (name == "filters")
            reloadFilters();
    });
    connect(&app_.store(), &Store::profileChanged, this, [this, reloadFilters] {
        model_->reloadWatchState();
        reloadFilters();
    });
    view_->open = [this](const QModelIndex &index) {
        if (model_->masked(index)) {
            model_->reveal(index);
            updateResults();
            return;
        }
        emit activated(playbackItem(index));
    };
    view_->menu = [this](const QModelIndex &index, const QPoint &position) { showActions(index, position); };
    auto refreshThumbnails = [this] {
        const bool show = app_.store().setting("showThumbnails", true).toBool();
        if (show == view_->showThumbnails)
            return;
        view_->showThumbnails = show;
        controls_->mode->setVisible(show);
        controls_->fitToolbar(width());
        view_->resetArtwork();
        view_->updateLayout();
        view_->viewport()->update();
    };
    connect(&app_.store(), &Store::settingChanged, this, [refreshThumbnails](const QString &key) {
        if (key == "showThumbnails")
            refreshThumbnails();
    });
    connect(&app_.store(), &Store::profileChanged, this, refreshThumbnails);
    auto updatePlaylistPrivacy = [this] {
        controls_->rememberPlaylist = !app_.store().setting("incognito", false).toBool()
            && app_.store().setting("rememberHistory", true).toBool();
    };
    connect(&app_.store(), &Store::settingChanged, this, [updatePlaylistPrivacy](const QString &key) {
        if (key == "rememberHistory" || key == "incognito")
            updatePlaylistPrivacy();
    });
    connect(&app_.store(), &Store::profileChanged, this, updatePlaylistPrivacy);
    updatePlaylistPrivacy();
    connect(&app_.store(), &Store::profileAboutToChange, this, [this] {
        if (collection_)
            setPage({}, {}, {});
    });
    connect(&app_.store(), &Store::settingChanged, this, [this](const QString &key) {
        if (key == "catalogLayout" || key == "catalogDensity")
            applyLayout();
    });
    connect(&app_.store(), &Store::profileChanged, this, &Catalog::applyLayout);
    refreshThumbnails();
    connect(ui->filter, &QLineEdit::textChanged, this, [this](const QString &text) {
        model_->arrange(text.trimmed(), model_->order());
        arrangeCollection();
    });
    connect(ui->filter, &QLineEdit::returnPressed, this, &Catalog::focusResults);
    auto *find = new QShortcut(QKeySequence::Find, this);
    find->setContext(Qt::WidgetWithChildrenShortcut);
    connect(find, &QShortcut::activated, this, [ui] {
        if (ui->filter->isVisible()) {
            ui->filter->setFocus(Qt::ShortcutFocusReason);
            ui->filter->selectAll();
        }
    });
    connect(ui->play, &QPushButton::clicked, this, [this] { playAll(false); });
    connect(ui->shuffle, &QPushButton::clicked, this, [this] { playAll(true); });
    connect(ui->retry, &QPushButton::clicked, this, &Catalog::retryRequested);
    connect(ui->accounts, &QPushButton::clicked, this, [this] { emit pageActionRequested("accounts"); });
    connect(ui->library, &QPushButton::clicked, this, [this] { emit pageActionRequested("library"); });
    connect(ui->quick, &QPushButton::clicked, this, [this] {
        if (route_ == "account-playlists")
            emit pageActionRequested("account-playlist-create");
        else
            emit pageActionRequested(route_ == "playlists" ? "create-playlist" : "library");
    });
    connect(ui->more, &QPushButton::clicked, this, [this] {
        controls_->more->setEnabled(false);
        controls_->more->setText(tr("Loading…"));
        if (collection_) {
            const auto page = collection_->next();
            appendItems(page);
            updateLocalPage(page.isEmpty());
        } else {
            emit moreRequested();
        }
    });
    connect(ui->mode, &QPushButton::clicked, this, [this] {
        view_->grid = !view_->grid;
        controls_->mode->setText(view_->grid ? tr("List") : tr("Grid"));
        controls_->fitToolbar(width());
        view_->updateLayout();
        view_->scrollTo(view_->currentIndex());
    });
    auto *orderMenu = new QMenu(ui->sort);
    ui->sort->setMenu(orderMenu);
    auto *orders = new QActionGroup(orderMenu);
    for (const auto &[label, order] : QList<QPair<QString, Order>>{
             {tr("Original order"), Order::Original}, {tr("Title"), Order::Title},
             {tr("Creator"), Order::Author}, {tr("Longest first"), Order::Duration}}) {
        auto *action = orders->addAction(orderMenu->addAction(label));
        action->setCheckable(true);
        connect(action, &QAction::triggered, this, [this, order] {
            model_->arrange(controls_->filter->text().trimmed(), order);
            arrangeCollection();
        });
    }
    setRoute({});
    setPage({}, {}, {});
}

Catalog::~Catalog() = default;

QSet<QString> Catalog::watchedIds(const Items &items) const {
    return model_->watchedIds(items);
}

void Catalog::applyLayout() {
    const auto layout = app_.store().setting("catalogLayout", "auto").toString();
    const auto density = app_.store().setting("catalogDensity", "standard").toString();
    view_->density = density == "compact" ? -1 : density == "large" ? 1 : 0;
    const bool list = route_ == "history" || route_ == "later" || route_ == "search-history"
        || route_ == "favorites" || route_ == "playlist" || route_ == "account-playlist" || route_.startsWith("playlist:");
    view_->grid = layout == "grid" || (layout != "list" && !list);
    controls_->mode->setText(view_->grid ? tr("List") : tr("Grid"));
    controls_->fitToolbar(width());
    view_->updateLayout();
    view_->viewport()->update();
}

void Catalog::setRoute(const QString &id, const MediaItem &listing) {
    collection_.reset();
    view_->setImpressionPage({});
    route_ = id;
    controls_->playlistId.clear();
    controls_->playlistTitle.clear();
    const bool localPlaylist = id.startsWith("playlist:");
    const bool publicPlaylist = id == "playlist" && listing.kind == Kind::Playlist && listing.isPublic
        && !listing.extra.value("mix").toBool() && !restrictedPlaybackOrigin(listing);
    if (localPlaylist || publicPlaylist) {
        const auto key = localPlaylist ? recommendationPlaylistId(listing) : listing.id;
        if (validResumePlaylistId(key) && localPlaylist == key.startsWith("local:")) {
            controls_->playlistId = key;
            controls_->playlistTitle = listing.title;
        }
    }
    const bool music = id == "music" || id == "music-search";
    applyLayout();
    auto *ui = controls_;
    ui->quick->setVisible(music || id == "playlists" || id == "account-playlists");
    ui->quick->setText(music ? tr("On device") : id == "account-playlists"
                       ? tr("New account playlist…") : tr("New local playlist"));
    ui->page->setVisible(!id.isEmpty());
    if (auto *previous = ui->page->menu())
        previous->deleteLater();
    auto *menu = new QMenu(ui->page);
    ui->page->setMenu(menu);
    auto command = [this, menu](const QString &label, const QString &action) {
        return menu->addAction(label, this, [this, action] { emit pageActionRequested(action); });
    };
    auto facet = [this, menu](const QString &label, const QString &key, const QStringList &values) {
        auto *sub = menu->addMenu(label);
        auto *choices = new QActionGroup(sub);
        for (const auto &value : values) {
            QString caption = value;
            if (caption.isEmpty())
                caption = tr("Any");
            else
                caption[0] = caption[0].toUpper();
            auto *option = choices->addAction(sub->addAction(caption));
            option->setCheckable(true);
            option->setChecked(value == values.first());
            connect(option, &QAction::triggered, this, [this, key, value] { emit filterRequested(key, value); });
        }
    };
    if (id == "search" || id == "music-search") {
        facet(tr("Result type"), "type", music ? QStringList{"all", "songs", "artists", "albums", "playlists"}
                                              : QStringList{"all", "video", "channel", "playlist", "movie", "show"});
        facet(tr("Order by"), "sort", {"relevance", "rating", "date", "views"});
        facet(tr("Published"), "date", {"", "hour", "today", "week", "month", "year"});
        facet(tr("Duration"), "duration", {"", "short", "medium", "long"});
    }
    if (id == "trending")
        facet(tr("Category"), "type", {"", "Music", "Gaming", "Movies"});
    if (id == "feed" || id == "subscriptions" || id == "local-feed") {
        auto *groups = menu->addMenu(tr("On-device feed"));
        connect(groups, &QMenu::aboutToShow, groups, [this, groups] {
            groups->clear();
            for (const auto &[group, label] : Subscriptions::groups(app_.store()))
                groups->addAction(QString(label).replace('&', "&&"), this, [this, group] { emit pageActionRequested("local-feed:" + group); });
        });
        command(tr("Manage subscription groups…"), "subscription-groups");
        if (id != "feed")
            command(tr("Account feed"), "account-feed");
    }
    if (id == "home" || id == "music") {
        command(tr("Available offline"), "offline");
        auto *edit = music ? command(tr("Edit music interests…"), "music-interests")
                           : command(tr("Edit video interests…"), "watch-interests");
        const auto update = [this, edit] {
            edit->setVisible(!app_.store().setting("incognito", false).toBool());
        };
        connect(&app_.store(), &Store::settingChanged, edit, [update](const QString &key) {
            if (key == "incognito")
                update();
        });
        connect(&app_.store(), &Store::profileChanged, edit, update);
        update();
    }
    if (!controls_->playlistId.isEmpty()) {
        const auto bucket = localPlaylist ? id : QString{};
        auto *resume = menu->addAction(tr("Resume playlist"));
        resume->setVisible(false);
        connect(menu, &QMenu::aboutToShow, menu, [this, resume, bucket] {
            resume->setVisible(false);
            if (!model_->originalOrder() || !model_->hasPlayable())
                return;
            const auto position = playlistPosition(app_.store(), controls_->playlistId, bucket);
            if (!position)
                return;
            if (bucket.isEmpty()) {
                bool loaded = false;
                for (int row = 0; row < model_->rowCount() && !loaded; ++row)
                    loaded = model_->matchesPosition(model_->index(row), *position);
                if (!loaded)
                    return;
            }
            resume->setToolTip(Qt::convertFromPlainText(position->title));
            resume->setVisible(true);
        });
        const auto profile = app_.store().profileId();
        connect(resume, &QAction::triggered, menu, [this, bucket, profile, key = controls_->playlistId] {
            if (!model_->originalOrder() || key != controls_->playlistId || profile != app_.store().profileId())
                return;
            readRemaining([this, bucket, profile, key] {
                const auto position = playlistPosition(app_.store(), key, bucket);
                if (!position || !model_->originalOrder() || key != controls_->playlistId || profile != app_.store().profileId())
                    return;
                Items items;
                int current = -1;
                for (int row = 0; row < model_->rowCount(); ++row) {
                    const auto index = model_->index(row);
                    if (!model_->item(index).isPlayable())
                        continue;
                    if (current < 0 && model_->matchesPosition(index, *position))
                        current = items.size();
                    items.append(playbackItem(index));
                }
                if (current >= 0)
                    app_.resumeQueue(items, current, position->positionMs);
            });
        });
    }
    if (id == "playlist" && publicPlaylist) {
        connect(menu, &QMenu::aboutToShow, menu, [this, menu, listing, bell = QPointer<QAction>()]() mutable {
            delete bell.data();
            const auto before = menu->actions().size();
            Subscriptions::addNotificationAction(*menu, app_, listing);
            if (menu->actions().size() > before)
                bell = menu->actions().last();
        });
    }
    if (id == "playlist" || id == "account-playlist" || id == "album" || id == "favorites"
        || id == "history" || id == "later" || id.startsWith("playlist:")) {
        auto *download = menu->addAction(tr("Download all…"), this, &Catalog::downloadAll);
        connect(menu, &QMenu::aboutToShow, menu, [this, download] {
            download->setVisible(model_->hasPlayable());
            const bool partial = !collection_ && !controls_->more->isHidden();
            download->setText(partial ? tr("Download loaded items…") : tr("Download all…"));
        });
    }
    const bool playlists = id == "playlists" || id.startsWith("playlist:");
    if (id == "music") {
        command(tr("Listening statistics…"), "music-stats");
        command(tr("Charts…"), "music-charts");
        command(tr("Choose starter artists…"), "starter-artists");
    }
    if (playlists) {
        command(tr("Playlist tools…"), "playlist-tools");
        command(tr("Smart playlists…"), "smart-playlists");
        command(tr("Recently deleted…"), "deleted-playlists");
    }
    if (id == "music" || playlists) {
        command(tr("Saved queues…"), "saved-queues");
        command(tr("Share queue…"), "shared-queue");
    }
    if (id.startsWith("playlist:")) {
        command(tr("Rename playlist"), "rename-playlist");
        command(tr("Delete playlist"), "delete-playlist");
    }
    if (id == "history" || id == "search-history")
        command(tr("Clear history"), "clear-history");
    if (id == "account-history")
        command(tr("Clear account history…"), "account-history-clear");
    if (id == "history" || id == "playlists" || id == "subscriptions")
        command(tr("View on account"), "account-" + id);
    if (!menu->isEmpty())
        menu->addSeparator();
    command(tr("Refresh"), "refresh");
}

void Catalog::setCollection(const QString &title, const QString &bucket) {
    auto pages = std::make_unique<CollectionPages>(app_, bucket);
    const auto page = pages->next();
    if (!collection_ || page.isEmpty()) {
        setPage(title, {}, page);
        collection_ = std::move(pages);
        updateLocalPage(page.isEmpty());
        return;
    }
    const int previous = model_->rowCount();
    const auto order = model_->order();
    const auto filter = controls_->filter->text().trimmed();
    const int scroll = view_->verticalScrollBar()->value();
    const int current = view_->currentIndex().row();
    collection_ = std::move(pages);
    view_->resetArtwork();
    model_->replace(page, route_);
    if (!filter.isEmpty() || order != Order::Original)
        model_->arrange(filter, order);
    updateResults();
    setHasMore(collection_->hasMore());
    auto restore = [this, scroll, current] {
        if (current >= 0 && current < model_->rowCount())
            view_->setCurrentIndex(model_->index(current));
        view_->verticalScrollBar()->setValue(scroll);
    };
    if (!model_->originalOrder()) {
        readRemaining(restore);
    } else if (previous > model_->rowCount() && collection_->hasMore()) {
        controls_->more->setEnabled(false);
        controls_->more->setText(tr("Loading…"));
        collection_->readPages(previous - model_->rowCount(), [this, restore](const Items &items) {
            appendItems(items);
            setHasMore(collection_->hasMore());
            restore();
        });
    } else {
        restore();
    }
}

void Catalog::updateLocalPage(bool emptyPage) {
    setHasMore(collection_->hasMore());
    if (!emptyPage || !collection_->hasMore())
        return;
    if (model_->empty())
        controls_->message->setText(tr("Loading…"));
    controls_->more->setEnabled(false);
    controls_->more->setText(tr("Loading…"));
    collection_->readPages(1, [this](const Items &items) {
        appendItems(items);
        setHasMore(collection_->hasMore());
    });
}

void Catalog::cancelCollection() {
    if (collection_) {
        collection_->stop();
        setHasMore(collection_->hasMore());
    }
}

void Catalog::arrangeCollection() {
    updateResults();
    if (model_->originalOrder())
        cancelCollection();
    else
        readRemaining();
}

void Catalog::readRemaining(std::function<void()> done) {
    if (!collection_ || !collection_->hasMore()) {
        if (done)
            done();
        return;
    }
    controls_->more->setEnabled(false);
    controls_->more->setText(tr("Loading…"));
    collection_->readPages(std::nullopt, [this, done = std::move(done)](Items remaining) {
        appendItems(remaining);
        if (done)
            done();
    });
}

void Catalog::setPreview(const QString &title, const QString &subtitle, const Items &items, bool music) {
    setPage(title, subtitle, items, music);
    view_->savedPage = true;
    view_->setImpressionPage({});
}

void Catalog::setSubtitle(const QString &subtitle) {
    controls_->subtitle->setContent(subtitle);
}

void Catalog::setPage(const QString &title, const QString &subtitle, const Items &items, bool music) {
    collection_.reset();
    auto *ui = controls_;
    ui->title->setContent(title);
    ui->subtitle->setContent(subtitle);
    ui->page->setVisible(!route_.isEmpty());
    ui->quick->setVisible(route_ == "music" || route_ == "music-search" || route_ == "playlists"
                          || route_ == "account-playlists");
    ui->retry->hide();
    ui->accounts->hide();
    ui->library->hide();
    ui->mark->hide();
    ui->presets->hide();
    ui->sort->menu()->actions().first()->setChecked(true);
    const QSignalBlocker blocker(ui->filter);
    ui->filter->clear();
    view_->resetArtwork();
    view_->savedPage = false;
    view_->music = music;
    view_->updateLayout();
    view_->setImpressionPage(route_);
    model_->replace(items, route_, music);
    setHasMore(false);
    updateResults();
    view_->scrollToTop();
}

void Catalog::setLoading(const QString &title) {
    setMessage(title, tr("Loading…"));
}

void Catalog::setMessage(const QString &title, const QString &message, bool retry, bool accounts) {
    setPage(title, {}, {});
    controls_->message->setText(message);
    controls_->retry->setVisible(retry);
    controls_->accounts->setVisible(accounts);
    controls_->library->setVisible(accounts);
    controls_->mark->setVisible(accounts && !retry && height() >= 320);
    controls_->presets->setVisible(accounts && !retry && route_ == "home" && app_.store().instances().isEmpty());
    controls_->quick->hide();
    controls_->page->setVisible(route_ == "home" || route_ == "music" || route_ == "local-feed"
                                || route_ == "feed" || route_ == "subscriptions");
}

void Catalog::appendItems(const Items &items) {
    const auto current = view_->currentIndex();
    const int selected = current.isValid() ? model_->sourceRow(current) : -1;
    model_->append(items);
    if (selected >= 0 && !view_->currentIndex().isValid())
        view_->setCurrentIndex(model_->indexForRow(selected));
    updateResults();
    setHasMore(false);
}

void Catalog::setHasMore(bool more) {
    controls_->more->setVisible(more);
    controls_->more->setText(tr("Load more"));
    controls_->more->setEnabled(more);
    controls_->error->setContent({});
}

void Catalog::setMoreError(const QString &error) {
    setHasMore(true);
    controls_->more->setText(tr("Try again"));
    controls_->error->setContent(error);
}

void Catalog::updateResults() {
    const auto hidden = model_->hiddenCount();
    controls_->community->setVisible(hidden > 0);
    if (hidden > 0) {
        const auto label = model_->showingHidden() ? tr("Hide these results") : tr("Show hidden results");
        controls_->community->setText(tr("%1 (%2)").arg(label, locale().toString(hidden)));
    }
    const bool empty = !model_->rowCount();
    const bool playable = route_ != "search-history" && model_->hasPlayable();
    view_->setVisible(!empty);
    controls_->tools->setVisible(!model_->empty());
    controls_->play->setVisible(playable);
    controls_->fitToolbar(width());
    controls_->empty->setVisible(empty);
    if (!empty) {
        if (!view_->currentIndex().isValid())
            view_->setCurrentIndex(model_->index(0));
        return;
    }
    QString message = tr("No results");
    if (!model_->empty())
        message = tr("No matches. Try a different filter.");
    else if (hidden > 0)
        message = tr("Community filters hid these results.");
    else if (route_ == "playlists")
        message = tr("Create a playlist to organize videos and songs.");
    else if (route_ == "offline")
        message = tr("Completed downloads will appear here.");
    else if (route_ == "history")
        message = tr("Your recently played videos and songs will appear here.");
    else if (route_ == "later")
        message = tr("Choose Watch later from a video’s menu to save it here.");
    else if (route_ == "subscriptions")
        message = tr("Channels you subscribe to will appear here.");
    else if (route_ == "favorites")
        message = tr("Choose Add to favorites from a song or video’s menu.");
    controls_->message->setText(message);
}

void Catalog::focusResults() {
    if (view_->isVisible())
        view_->setFocus(Qt::ShortcutFocusReason);
}

void Catalog::resizeEvent(QResizeEvent *event) {
    QWidget::resizeEvent(event);
    auto *ui = controls_;
    ui->mark->setVisible(!ui->accounts->isHidden() && ui->retry->isHidden() && height() >= 320);
    ui->fitToolbar(width());
}

void Catalog::downloadAll() {
    readRemaining([this] {
        Items items;
        QSet<QString> seen;
        for (int row = 0; row < model_->rowCount(); ++row) {
            const auto &item = model_->item(model_->index(row));
            if (!remoteVideo(item) || item.live || seen.contains(item.key()) || item.extra.value("isUpcoming").toBool()
                || item.extra.value("downloaded").toBool() || item.extra.value("libraryPath").toBool())
                continue;
            seen.insert(item.key());
            items.append(item);
        }
        if (items.isEmpty()) {
            app_.notice(tr("No downloadable items in this list."));
            return;
        }
        const auto profile = app_.store().profileId();
        const auto question = tr("Download %1 items from this list to the current profile?").arg(items.size());
        if (QMessageBox::question(this, tr("Download items"), question, QMessageBox::Yes | QMessageBox::Cancel,
                                  QMessageBox::Cancel) == QMessageBox::Yes && profile == app_.store().profileId())
            emit app_.downloadBatchRequested(profile, items);
    });
}

MediaItem Catalog::playbackItem(const QModelIndex &index) const {
    auto item = model_->item(index);
    if (!item.isPlayable())
        return item;
    item = withoutPlaybackContext(std::move(item));
    if (controls_->rememberPlaylist && !controls_->playlistId.isEmpty() && item.kind != Kind::Episode && !item.live
        && !item.extra.value("mix").toBool() && !restrictedPlaybackOrigin(item)) {
        const int occurrence = model_->playlistOccurrence(index);
        if (occurrence < 0)
            return item;
        item.extra["playlistId"] = controls_->playlistId;
        item.extra["playlistTitle"] = controls_->playlistTitle;
        item.extra["playlistOccurrence"] = occurrence;
    }
    return item;
}

void Catalog::playAll(bool shuffle) {
    if (collection_ && collection_->hasMore()) {
        readRemaining([this, shuffle] { playAll(shuffle); });
        return;
    }
    Items playable;
    for (int row = 0; row < model_->rowCount(); ++row) {
        const auto index = model_->index(row);
        if (model_->item(index).isPlayable())
            playable.append(playbackItem(index));
    }
    if (!playable.isEmpty())
        emit playAllRequested(playable, shuffle);
}

void Catalog::showActions(const QModelIndex &index, const QPoint &position) {
    const MediaItem item = model_->item(index);
    auto *menu = new QMenu(view_);
    menu->setAttribute(Qt::WA_DeleteOnClose);
    connect(model_, &QAbstractItemModel::modelAboutToBeReset, menu, &QMenu::close);
    connect(&app_.store(), &Store::profileAboutToChange, menu, &QMenu::close);
    connect(&app_.store(), &Store::instancesChanged, menu, &QMenu::close);
    connect(&app_, &App::accountSessionChanged, menu, &QMenu::close);
    const QPersistentModelIndex target(index);
    if (model_->masked(index)) {
        menu->addAction(tr("Reveal video"), this, [this, target] {
            if (target.isValid() && model_->masked(target))
                view_->open(target);
        });
        menu->popup(position);
        return;
    }
    auto selected = view_->selectionModel()->selectedRows();
    if (selected.size() > 1 && route_ != "search-history" && view_->selectionModel()->isSelected(index)) {
        std::sort(selected.begin(), selected.end());
        Items tracks;
        tracks.reserve(selected.size());
        for (const auto &row : selected) {
            if (model_->item(row).isPlayable())
                tracks.append(playbackItem(row));
        }
        if (!tracks.isEmpty()) {
            menu->addAction(tr("Play selection (%1)").arg(tracks.size()), this,
                            [this, tracks] { emit playAllRequested(tracks, false); });
            menu->addAction(tr("Shuffle selection"), this, [this, tracks] { emit playAllRequested(tracks, true); });
            menu->addAction(tr("Play next"), this, [this, tracks] { app_.enqueue(tracks, true); });
            menu->addAction(tr("Add to queue"), this, [this, tracks] { app_.enqueue(tracks); });
            menu->popup(position);
            return;
        }
    }
    auto add = [this, menu, target](const QString &label, const QString &action) {
        menu->addAction(label, this, [this, target, action] {
            if (!target.isValid())
                return;
            const bool replay = route_ == "history" || route_ == "account-history";
            const bool playback = action == "play" || action == "play-next" || action == "queue";
            emit actionRequested(action, replay || playback ? playbackItem(target) : model_->item(target));
        });
    };
    const bool query = route_ == "search-history";
    const bool playlist = route_.startsWith("playlist:");
    const bool local = item.kind == Kind::LocalAudio || item.kind == Kind::LocalVideo
        || item.id.startsWith("playlist:") || item.url.isLocalFile();
    menu->addAction(query ? tr("Search again") : tr("Open"), this, [this, target] {
        if (target.isValid())
            emit activated(playbackItem(target));
    });
    if (item.isPlayable() && !query) {
        add(tr("Play now"), "play");
        add(tr("Play next"), "play-next");
        add(tr("Add to queue"), "queue");
        if (item.kind == Kind::Song)
            add(tr("Lyrics…"), "lyrics");
        if (!local && item.kind == Kind::Song && item.isPublic && !preferences::restrictedSuggestion(item)
            && !item.live && !item.id.isEmpty()) {
            add(tr("Browse mix"), "mix");
            add(tr("Related songs"), "radio");
            if (Browser::canFindSimilarSongs(app_.store(), item))
                add(tr("Similar songs with ListenBrainz…"), "similar-songs");
        }
        menu->addSeparator();
        if (route_ != "later")
            add(app_.store().contains("watchLater", item) ? tr("Remove from Watch later") : tr("Watch later"), "later");
        if (route_ != "favorites")
            add(app_.store().contains("favorites", item) ? tr("Remove from favorites") : tr("Add to favorites"), "favorite");
        if ((item.kind == Kind::Song || item.kind == Kind::LocalAudio) && !item.live
            && validRecordingId(item.id) && !app_.store().setting("incognito", false).toBool()) {
            add(tr("Rate recording…"), "rate-recording");
            if (musicIgnored(app_.store(), item))
                add(tr("Allow for recommendations"), "music-allow");
            else
                add(tr("Ignore for recommendations"), "music-ignore");
        }
        if (watchable(item)) {
            const bool watched = model_->watched(item);
            const auto profile = app_.store().profileId();
            menu->addAction(watched ? tr("Mark as unwatched") : tr("Mark as watched"), this,
                            [this, item, watched, profile] {
                if (app_.store().profileId() == profile)
                    model_->markWatched(item, !watched);
            });
        }
        add(tr("Add to local playlist"), "playlist");
        if (!local)
            add(tr("Download"), "download");
        if (!item.authorId.isEmpty())
            add(tr("View channel"), "channel");
    }
    if (!query && !local) {
        const auto accounts = app_.store().instances();
        if (!accounts.isEmpty() && accountOriginAllowed(item, accounts.first().id)
            && AccountActions::forApp(app_).capture(accounts.first().id)) {
            if (remoteVideo(item)) {
                add(tr("Add to account playlist…"), "account-playlist-add");
                if (route_ == "account-playlist" && !item.extra.value("indexId").toString().isEmpty())
                    add(tr("Remove from account playlist…"), "account-playlist-remove");
                if (route_ == "account-history")
                    add(tr("Remove from account history…"), "account-history-remove");
                else
                    add(tr("Add to account history…"), "account-history-add");
            }
            if (item.kind == Kind::Channel || item.kind == Kind::Artist || (remoteVideo(item) && !item.authorId.isEmpty())) {
                if (route_ == "account-subscriptions")
                    add(tr("Unsubscribe on account…"), "account-unsubscribe");
                else
                    add(tr("Account subscription…"), "account-subscription");
            }
            if (route_ == "account-playlists" && item.kind == Kind::Playlist && item.extra.value("authenticated").toBool())
                add(tr("Delete account playlist…"), "account-playlist-delete");
        }
        if (model_->hasLabels(index)) {
            menu->addAction(tr("Community filters…"), this, [this, target] {
                if (target.isValid() && model_->hasLabels(target))
                    emit CommunityServices::forApp(app_).itemSettingsRequested(model_->item(target), view_->music);
            });
        }
        if (!Browser::itemLink(item).isEmpty())
            add(tr("Copy link"), "copy-link");
        add(tr("Share"), "share");
        if (item.isPublic && item.isPlayable() && route_ != "hidden")
            add(tr("Hide from recommendations"), "hide");
        if (route_ != "blockedChannels" && (!item.authorId.isEmpty() || item.kind == Kind::Channel || item.kind == Kind::Artist))
            add(tr("Block channel"), "block-channel");
    }
    if (playlist && model_->originalOrder()) {
        menu->addSeparator();
        if (index.row() > 0)
            add(tr("Move up"), "move-up");
        if (index.row() + 1 < model_->rowCount() || (collection_ && collection_->hasMore()))
            add(tr("Move down"), "move-down");
    }
    if (query || playlist || route_ == "later" || route_ == "history" || route_ == "favorites"
        || route_ == "subscriptions" || route_ == "hidden" || route_ == "blockedChannels") {
        menu->addSeparator();
        add(route_ == "blockedChannels" ? tr("Unblock channel") : route_ == "hidden" ? tr("Unhide") : tr("Remove"), "remove");
    }
    menu->popup(position);
}

}
