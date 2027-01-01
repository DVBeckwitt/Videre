#include "Catalog.h"
#include "AccountHistory.h"
#include "Browser.h"
#include "CollectionPages.h"
#include "MusicShelf.h"
#include "PlaylistResume.h"
#include "Subscriptions.h"
#include "TouchScroll.h"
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
#include <QScrollArea>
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
#include <QRegularExpression>
#include <QResizeEvent>
#include <QShortcut>
#include <QStyle>
#include <QStyledItemDelegate>
#include <QTextDocument>
#include <QTextLayout>
#include <QToolButton>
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

bool hasCreator(const MediaItem &item) {
    static const QRegularExpression identifier(R"(\A[A-Za-z0-9_-]{1,128}\z)");
    if (item.authorId.isEmpty() || !identifier.match(item.authorId).hasMatch()
        || item.extra.value("libraryPath").toBool()
        || (item.instanceId.isEmpty() && restrictedPlaybackOrigin(item)))
        return false;
    if (item.kind == Kind::Album || item.kind == Kind::Playlist)
        return !item.url.isLocalFile() && identifier.match(item.id).hasMatch();
    return remoteVideo(item);
}

QString byline(const MediaItem &item, int &authorStart) {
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
    const auto separator = QStringLiteral("  ·  ");
    if (fields.isEmpty() || !item.isPlayable()) {
        const auto kind = kindLabel(item.kind);
        fields.prepend(kind);
        authorStart = kind.size() + separator.size();
    }
    return fields.join(separator);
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

QString videoStats(const MediaItem &entry, const QLocale &locale) {
    auto views = entry.extra.value("viewCountText").toString();
    const auto count = entry.extra.value("viewCount").toInteger(-1);
    if (views.isEmpty() && count >= 0) {
        const auto shortCount = [&](qint64 scale) {
            return locale.toString(double(count) / scale, 'f', count < 10 * scale ? 1 : 0);
        };
        if (count >= 1000000000)
            views = Catalog::tr("%1B views").arg(shortCount(1000000000));
        else if (count >= 1000000)
            views = Catalog::tr("%1M views").arg(shortCount(1000000));
        else if (count >= 1000)
            views = Catalog::tr("%1K views").arg(shortCount(1000));
        else
            views = count == 1 ? Catalog::tr("1 view") : Catalog::tr("%1 views").arg(locale.toString(count));
    }
    auto published = entry.extra.value("publishedText").toString();
    const auto timestamp = entry.extra.value("published").toInteger();
    if (published.isEmpty() && timestamp > 0)
        published = locale.toString(QDateTime::fromSecsSinceEpoch(timestamp).date(), QLocale::ShortFormat);
    return views.isEmpty() ? published : published.isEmpty() ? views : views + " · " + published;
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

    QString subtitle(const QModelIndex &index, int *authorStart = nullptr) const {
        const auto &entry = item(index);
        int start = 0;
        auto text = byline(entry, start);
        if (watched(entry)) {
            const auto format = Catalog::tr("Watched · %1");
            start += format.indexOf("%1");
            text = format.arg(text);
        }
        const auto label = communityLabels_.value(sourceRow(index));
        if (!label.isEmpty() && !masked(index)) {
            const auto prefix = label + " · ";
            text.prepend(prefix);
            start += prefix.size();
        }
        if (authorStart) {
            const bool link = route_ != "search-history" && entry.author != entry.title
                && !entry.author.trimmed().isEmpty() && hasCreator(entry);
            *authorStart = link ? start : -1;
        }
        return text;
    }

    bool hasLabels(const QModelIndex &index) const { return communityLabels_.contains(sourceRow(index)); }
    int hiddenCount() const { return hiddenCount_; }
    bool showingHidden() const { return showingHidden_; }

    bool masked(const QModelIndex &index) const { return masked_.contains(sourceRow(index)); }

    void reveal(const QModelIndex &index) {
        const int row = sourceRow(index);
        entries_[row] = masked_.take(row);
        orderDirty_ = order_ != Order::Original;
        watch_.insert(watchStates({entries_.at(row)}));
        emit dataChanged(index, index);
    }

    bool reloadFilters(bool showHidden) {
        if (source_.isEmpty())
            return false;
        const auto filter = filter_;
        const auto order = order_;
        replace(source_, route_, music_, showHidden);
        if (!filter.isEmpty() || order != Order::Original || !creatorFilter_.isEmpty())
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
        orderDirty_ = false;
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
        if (!originalOrder()) {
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

    bool canFilterCreator(const QString &id) const {
        if (id.isEmpty())
            return false;
        bool same = false;
        bool other = false;
        for (const auto &entry : entries_) {
            if (entry.authorId == id)
                same = true;
            else
                other = true;
            if (same && other)
                return true;
        }
        return false;
    }

    void filterCreator(const QString &id) {
        if (creatorFilter_ == id)
            return;
        creatorFilter_ = id;
        arrange(filter_, order_);
    }

    void arrange(const QString &filter, Order order) {
        beginResetModel();
        const bool refining = !orderDirty_ && order == order_ && filter.size() > filter_.size()
            && filter.startsWith(filter_);
        filter_ = filter;
        order_ = order;
        orderDirty_ = false;
        if (!refining) {
            rows_.resize(entries_.size());
            std::iota(rows_.begin(), rows_.end(), 0);
        }
        if (!refining && !creatorFilter_.isEmpty())
            rows_.removeIf([&](int row) { return entries_.at(row).authorId != creatorFilter_; });
        if (!filter.isEmpty()) {
            rows_.removeIf([&](int row) {
                const auto &entry = entries_.at(row);
                return !entry.title.contains(filter, Qt::CaseInsensitive)
                    && !entry.author.contains(filter, Qt::CaseInsensitive)
                    && !entry.album.contains(filter, Qt::CaseInsensitive)
                    && !playlistFolder(entry).contains(filter, Qt::CaseInsensitive);
            });
        }
        if (!refining && order != Order::Original) {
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
    bool sameSource(const Items &items) const {
        return std::equal(source_.cbegin(), source_.cend(), items.cbegin(), items.cend(),
                          [](const MediaItem &a, const MediaItem &b) { return a.toJson() == b.toJson(); });
    }
    bool originalOrder() const { return filter_.isEmpty() && creatorFilter_.isEmpty() && order_ == Order::Original; }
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
    QString creatorFilter_;
    Order order_ = Order::Original;
    bool orderDirty_ = false;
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
    void updateLayout(int previousHeight = -1);
    const QPixmap *artwork(const QModelIndex &index);
    QRect logicalMenuRect(const QRect &rect) const;
    QRect menuRect(const QRect &rect) const {
        return QStyle::visualRect(layoutDirection(), rect, logicalMenuRect(rect));
    }

    bool visibleRow(const QModelIndex &index) const {
        const auto rect = visualRect(index);
        return related || musicShelf ? viewport()->visibleRegion().intersects(rect)
                                     : viewport()->rect().intersects(rect);
    }

    WatchData watchData(const QModelIndex &index) {
        const auto &item = model_->item(index);
        if (savedPage || !watch_.lookup || !item.isPublic || !item.url.isEmpty() || !watchable(item)
            || item.extra.value("cachedAt").toInteger() > 0
            || restrictedPlaybackOrigin(item)
            || !isVisible() || !visibleRow(index))
            return {};
        visibleVideos_.insert(index.row(), item.id);
        return watch_.view(item, false, showThumbnails);
    }

    bool savedPage = false;
    bool grid = true;
    bool automaticLayout = true;
    int density = 0;
    bool music = false;
    bool musicShelf = false;
    void setShelfMode(bool enabled) {
        if (musicShelf == enabled)
            return;
        musicShelf = enabled;
        setWrapping(!enabled);
        setHorizontalScrollMode(enabled ? ScrollPerPixel : ScrollPerItem);
        setVerticalScrollBarPolicy(enabled ? Qt::ScrollBarAlwaysOff : Qt::ScrollBarAsNeeded);
        if (!enabled) {
            setMinimumHeight(0);
            setMaximumHeight(QWIDGETSIZE_MAX);
            horizontalScrollBar()->setValue(0);
        }
        updateLayout();
    }
    bool showThumbnails = true;
    bool related = false;
    bool listControls = false;
    bool compactRelated() const { return related && !listControls; }
    qint64 rowsHeight() const {
        const auto rows = (qint64(model_->rowCount()) + columns_ - 1) / columns_;
        return rows * gridSize().height() + 2 * frameWidth();
    }
    bool cards() const { return !compactRelated() && grid && showThumbnails; }
    bool stackedCards() const { return cards() && (!automaticLayout || music || columns_ > 1); }
    std::function<void(const QModelIndex &, const QPoint &)> menu;
    std::function<void(const QModelIndex &)> open;
    std::function<void(const QModelIndex &)> channel;
    void setAuthorRegion(int row, const QRegion &region) {
        if (region.isEmpty())
            authorRegions_.remove(row);
        else
            authorRegions_.insert(row, region);
    }

private:
    void resizeEvent(QResizeEvent *event) override {
        const int previousHeight = event->oldSize().height();
        QListView::resizeEvent(event);
        updateLayout(previousHeight);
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
                if (event->modifiers().testAnyFlags(Qt::ControlModifier | Qt::ShiftModifier))
                    break;
                [[fallthrough]];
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
        if (related && currentIndex().isValid() &&
            (index != currentIndex() || event->key() == Qt::Key_Home || event->key() == Qt::Key_End))
            revealOnWatchPage();
    }

    void revealOnWatchPage() {
        for (auto *parent = parentWidget(); parent; parent = parent->parentWidget()) {
            auto *page = qobject_cast<QScrollArea *>(parent);
            if (!page || page->objectName() != "watchScroll")
                continue;
            const auto row = visualRect(currentIndex());
            const int top = viewport()->mapTo(page->viewport(), row.topLeft()).y();
            const int available = page->viewport()->height();
            const int delta = top < 0 || row.height() > available ? top : qMax(0, top + row.height() - available);
            auto *bar = page->verticalScrollBar();
            bar->setValue(bar->value() + delta);
            return;
        }
    }

    void mousePressEvent(QMouseEvent *event) override {
        pressed_ = event->pos();
        selecting_ = event->modifiers().testAnyFlags(Qt::ControlModifier | Qt::ShiftModifier);
        QListView::mousePressEvent(event);
    }

    void mouseMoveEvent(QMouseEvent *event) override {
        if (event->buttons().testFlag(Qt::LeftButton)
            && (pressed_ - event->pos()).manhattanLength() >= QApplication::startDragDistance())
            selecting_ = true;
        QListView::mouseMoveEvent(event);
    }

    void mouseReleaseEvent(QMouseEvent *event) override {
        released_ = event->pos();
        if ((pressed_ - released_).manhattanLength() >= QApplication::startDragDistance())
            selecting_ = true;
        QListView::mouseReleaseEvent(event);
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
    void cancelOffscreenRequests(const QRegion &visible);
    void requestImages();
    void scrollContentsBy(int dx, int dy) override;

    App &app_;
    CatalogModel *model_;
    WatchServices &watch_;
    QHash<int, QString> visibleVideos_;
    QSize artworkSize_;
    int columns_ = 1;
    QSet<int> waiting_;
    QHash<int, QRegion> authorRegions_;
    QPoint pressed_;
    QPoint released_;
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
    enableTouchScroll(this);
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
        const auto rect = visualRect(index);
        if (menuRect(rect).contains(pressed_)) {
            menu(index, viewport()->mapToGlobal(pressed_));
            return;
        }
        const auto author = authorRegions_.value(index.row());
        const bool pressedAuthor = author.contains(pressed_ - rect.topLeft());
        const bool releasedAuthor = author.contains(released_ - rect.topLeft());
        if (pressedAuthor && releasedAuthor)
            channel(index);
        else if (!pressedAuthor && !releasedAuthor)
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
    authorRegions_.clear();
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
    const auto offscreen = [this](const auto &entry) {
        return !viewport()->rect().intersects(visualRect(model_->index(entry.key())));
    };
    authorRegions_.removeIf(offscreen);
    visibleVideos_.removeIf(offscreen);
    reported_.removeIf([this](int row) {
        return !viewport()->rect().intersects(visualRect(model_->index(row)));
    });
    cancelOffscreenRequests(viewport()->rect());
    requestImages();
}

void CatalogView::cancelOffscreenRequests(const QRegion &visible) {
    for (const auto id : pending_.keys()) {
        if (!visible.intersects(visualRect(model_->index(pending_.value(id))))) {
            pending_.remove(id);
            app_.cancel(id);
        }
    }
}

void CatalogView::requestImages() {
    constexpr int maxConcurrentCovers = 8;
    if ((related || musicShelf) && pending_.size() == maxConcurrentCovers && !waiting_.isEmpty())
        cancelOffscreenRequests(viewport()->visibleRegion());
    while (pending_.size() < maxConcurrentCovers && !waiting_.isEmpty()) {
        const int row = *waiting_.cbegin();
        waiting_.remove(row);
        const auto index = model_->index(row);
        if (visibleRow(index))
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

static int relatedCoverWidth(int width, int em) {
    return qMin(256, std::clamp(width - 10 * em, width / 3, width * 54 / 100));
}

void CatalogView::updateLayout(int previousHeight) {
    const int em = fontMetrics().height();
    const int width = qMax(1, viewport()->width());
    if (musicShelf) {
        const int columns = qMax(1, qRound(double(width) / (em * (15 + density * 2))));
        const int cell = qMax(120, (width - 1) / columns);
        const int height = (cell - 24) * 9 / 16 + 3 * em + 38;
        artworkSize_ = QSize(480, 270);
        if (gridSize() != QSize(cell, height))
            setGridSize({cell, height});
        if (minimumHeight() != height)
            setFixedHeight(height);
        return;
    }
    const int minCard = em * ((music ? 11 : 15) + density * 3);
    const int columns = cards() ? qMax(1, width / minCard) : 1;
    const int previousColumns = std::exchange(columns_, columns);
    // QListView wraps a grid cell when its right edge reaches the viewport boundary.
    const int cellWidth = qMax(1, viewport()->rect().right() / columns);
    const int cover = qMax(1, cellWidth - 24);
    const int imageHeight = music ? cover : cover * 9 / 16;
    const int normalRow = showThumbnails ? qMax(80, 3 * em + 24) : 2 * em + 32;
    const int rowHeight = qMax(2 * em + 16, normalRow + density * em);
    int cellHeight = stackedCards() ? imageHeight + 3 * em + 38
        : cards() ? qMax(rowHeight, 3 * em + 24) : rowHeight;
    if (compactRelated()) {
        const int thumbnail = showThumbnails ? relatedCoverWidth(cellWidth, em) * 9 / 16 : 0;
        cellHeight = qMax(thumbnail, 5 * em + 3) + 8;
    }
    const int visibleHeight = related ? qMin(window()->height(), viewport()->height()) : viewport()->height();
    const int visibleRows = visibleHeight / cellHeight + 2;
    const int bytesPerCover = artworkBudgetBytes / (columns * visibleRows);
    const QSize maximum = music ? QSize(320, 320) : QSize(480, 270);
    const double scale = std::min(1.0, std::sqrt(double(bytesPerCover) / (maximum.width() * maximum.height() * 4)));
    artworkSize_ = QSize(qMax(1, int(maximum.width() * scale)), qMax(1, int(maximum.height() * scale)));
    const QSize size(cellWidth, cellHeight);
    const int oldCellHeight = gridSize().height();
    const bool reflow = columns != previousColumns || cellHeight != oldCellHeight;
    const bool shrinking = previousHeight > viewport()->height();
    const auto index = currentIndex();
    QModelIndex anchor;
    const int offset = verticalScrollBar()->value();
    if ((reflow || shrinking) && oldCellHeight > 0 && isVisible() && index.isValid()
        && (offset > 0 || index.row() > 0)) {
        const int oldHeight = previousHeight > 0 ? previousHeight : viewport()->height();
        const int firstRow = offset / oldCellHeight;
        const int lastRow = (offset + oldHeight - 1) / oldCellHeight;
        const int currentRow = index.row() / previousColumns;
        if (firstRow <= currentRow && currentRow <= lastRow)
            anchor = index;
        else if (reflow && offset > 0)
            anchor = model_->index(firstRow * previousColumns);
    }
    if (gridSize() != size)
        setGridSize(size);
    if (anchor.isValid())
        scrollTo(anchor, anchor == index ? EnsureVisible : PositionAtTop);
}

QRect CatalogView::logicalMenuRect(const QRect &rect) const {
    const int size = qMax(32, fontMetrics().height() * 2);
    if (compactRelated())
        return QRect(rect.right() - size + 1, rect.top() + 1, size, size);
    const int top = stackedCards() ? rect.bottom() - 3 * fontMetrics().height() - 15
                                   : rect.center().y() - size / 2;
    return QRect(rect.right() - size - 7, top, size, size);
}

namespace {

void paintCover(QPainter &painter, const QRect &area, const QPixmap *cover, const QImage &alternate,
                const MediaItem &item,
                const QStyleOptionViewItem &option, bool hovered, bool showTime) {
    const auto &palette = option.palette;
    painter.save();
    const auto accent = palette.color(QPalette::Highlight);
    QPainterPath shape;
    shape.addRoundedRect(area, 10, 10);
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
    if (!showTime || time.isEmpty())
        return;
    painter.save();
    QFont font = painter.font();
    font.setWeight(QFont::DemiBold);
    painter.setFont(font);
    const QFontMetrics metrics(font);
    QRect badge(0, 0, metrics.horizontalAdvance(time) + 12, metrics.height() + 4);
    if (badge.width() + 8 > area.width() || badge.height() + 8 > area.height()) {
        painter.restore();
        return;
    }
    badge.moveBottomRight(area.bottomRight() - QPoint(4, 4));
    badge = QStyle::visualRect(option.direction, area, badge);
    painter.setBrush(item.live ? QColor(182, 22, 47) : QColor(0, 0, 0, 202));
    painter.setPen(Qt::NoPen);
    painter.drawRoundedRect(badge, 7, 7);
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
    const bool stacked = view_->stackedCards();
    const bool related = view_->compactRelated();
    const QRect card = related ? option.rect : option.rect.adjusted(4, 4, -4, -4);
    const auto visual = [&option](const QRect &rect) {
        return QStyle::visualRect(option.direction, option.rect, rect);
    };
    const auto alignment = QStyle::visualAlignment(option.direction, Qt::AlignLeading);
    const QRect menu = view_->logicalMenuRect(option.rect);
    const int em = option.fontMetrics.height();
    const int coverWidth = related ? relatedCoverWidth(card.width(), em) : stacked ? card.width() - 16
        : qMin((card.height() - 16) * (view_->music ? 1 : 16) / (view_->music ? 1 : 9), card.width() / 3);
    const int coverHeight = view_->music && !view_->musicShelf ? coverWidth : coverWidth * 9 / 16;
    const int coverTop = related ? 4 : stacked ? 8 : (card.height() - coverHeight) / 2;
    const QRect image(card.left() + (related ? 0 : 8), card.top() + coverTop, coverWidth, coverHeight);
    painter->save();
    painter->setClipRect(card, Qt::IntersectClip);
    painter->setRenderHint(QPainter::Antialiasing);
    painter->setPen(focused || selected ? QPen(palette.highlight(), focused ? 2 : 1) : QPen(Qt::NoPen));
    painter->setBrush(hovered || focused || selected ? palette.button()
                                                    : view_->musicShelf ? palette.window() : palette.alternateBase());
    if (!related || hovered || focused || selected)
        painter->drawRoundedRect(card.adjusted(1, 1, -1, -1), 16, 16);
    const int x = stacked || !view_->showThumbnails ? image.left() + 4 : image.right() + 10;
    const int y = related ? image.top() : stacked ? image.bottom() + 10 : card.center().y() - em;
    int right = menu.left() - 4;
    const bool separateTime = !grid && !related && right - x > 12 * em;
    if (view_->showThumbnails) {
        const auto *cover = watch.thumbnail.isNull() ? view_->artwork(index) : nullptr;
        paintCover(*painter, visual(image), cover, watch.thumbnail, entry, option, hovered,
                   related || stacked || (!separateTime && !hovered));
    }
    painter->setPen(palette.color(QPalette::PlaceholderText));
    if (separateTime && !duration(entry).isEmpty()) {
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
    int width = qMax(0, right - x);
    const bool wrap = (grid || related) && width > 0 && titleMetrics.horizontalAdvance(title) > width;
    const int titleTop = wrap && !stacked && !related ? y - em / 2 : y;
    auto lineRect = visual(QRect(x, titleTop, width, em));
    if (wrap) {
        QTextLayout layout(title, titleFont);
        QTextOption textOption;
        textOption.setAlignment(alignment);
        textOption.setWrapMode(QTextOption::WrapAtWordBoundaryOrAnywhere);
        layout.setTextOption(textOption);
        layout.beginLayout();
        int consumed = 0;
        const int maxLines = related ? 3 : 2;
        for (int i = 1; i < maxLines; ++i) {
            auto line = layout.createLine();
            if (!line.isValid())
                break;
            line.setLineWidth(width);
            if (consumed + line.textLength() >= title.size())
                break;
            consumed += line.textLength();
            line.draw(painter, lineRect.topLeft());
            lineRect.translate(0, em);
        }
        layout.endLayout();
        title = title.mid(consumed);
    }
    painter->drawText(lineRect, alignment | Qt::AlignVCenter, titleMetrics.elidedText(title, Qt::ElideRight, width));
    painter->setFont(option.font);
    painter->setPen(palette.color(QPalette::PlaceholderText));
    const int subtitleTop = lineRect.top() + em + 3;
    if (related && subtitleTop > menu.bottom())
        width = qMax(0, card.right() - x - 4);
    const auto subtitleRect = visual(QRect(x, subtitleTop, width, em));
    int start;
    const auto subtitle = model_->subtitle(index, &start);
    const auto text = option.fontMetrics.elidedText(subtitle, Qt::ElideRight, width);
    QRegion author;
    if (start >= 0 && start < text.size() && text.at(start) == entry.author.front()) {
        int length = 0;
        while (length < entry.author.size() && start + length < text.size()
               && text.at(start + length) == entry.author.at(length))
            ++length;
        QTextLayout layout(text, option.font);
        layout.setCacheEnabled(true);
        QTextOption textOption;
        textOption.setAlignment(alignment);
        textOption.setWrapMode(QTextOption::NoWrap);
        layout.setTextOption(textOption);
        QTextCharFormat link;
        link.setForeground(palette.link());
        layout.setFormats({{start, length, link}});
        layout.beginLayout();
        auto line = layout.createLine();
        line.setLineWidth(width);
        layout.endLayout();
        const QPointF origin(subtitleRect.x(), subtitleRect.y() + (em - line.height()) / 2);
        layout.draw(painter, origin);
        for (const auto &run : line.glyphRuns(start, length))
            author += run.boundingRect().translated(origin).toAlignedRect().intersected(subtitleRect);
    } else {
        painter->drawText(subtitleRect, alignment | Qt::AlignVCenter, text);
    }
    if (related) {
        auto stats = videoStats(entry, option.locale);
        if (!view_->showThumbnails && !duration(entry).isEmpty())
            stats = stats.isEmpty() ? duration(entry) : duration(entry) + " · " + stats;
        const auto statsRect = visual(QRect(x, subtitleTop + em, qMax(0, card.right() - x - 4), em));
        auto statsFont = option.font;
        if (statsFont.pointSizeF() > 0)
            statsFont.setPointSizeF(statsFont.pointSizeF() * 0.9);
        painter->setFont(statsFont);
        painter->drawText(statsRect, alignment | Qt::AlignVCenter,
                          painter->fontMetrics().elidedText(stats, Qt::ElideRight, statsRect.width()));
    }
    view_->setAuthorRegion(index.row(), author.translated(-option.rect.topLeft()));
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
        actions = new QHBoxLayout;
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
        int actionWidth = sort->sizeHint().width();
        for (const auto *button : {play, mode})
            if (!button->isHidden())
                actionWidth += gap + button->sizeHint().width();
        const int withShuffle = actionWidth + gap + shuffle->sizeHint().width();
        const bool showShuffle = !play->isHidden() && width >= compactWidth && withShuffle <= available;
        shuffle->setVisible(showShuffle);
        actions->setDirection(actionWidth > available ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
        const int required = filter->minimumWidth() + gap + (showShuffle ? withShuffle : actionWidth);
        toolbar->setDirection(required > available ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
    }

    QWidget *relatedBar = nullptr;
    int relatedHeight = 0;
    bool measuringRelated = false;
    QString creatorId;
    QLabel *relatedTitle = nullptr;
    QPushButton *all = nullptr, *creator = nullptr;
    QAction *listControls = nullptr, *playRelated = nullptr, *shuffleRelated = nullptr;
    bool rememberPlaylist = false;
    QString playlistId;
    QString playlistTitle;
    QBoxLayout *toolbar, *actions;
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
    view_->channel = [this](const QModelIndex &index) {
        const auto item = model_->item(index);
        emit actionRequested("channel", item);
    };
    view_->menu = [this](const QModelIndex &index, const QPoint &position) { showActions(index, position); };
    auto refreshThumbnails = [this] {
        const bool show = app_.store().setting("showThumbnails", true).toBool();
        if (show == view_->showThumbnails)
            return;
        view_->showThumbnails = show;
        updateMusicShelves();
        controls_->mode->setVisible(show);
        controls_->fitToolbar(width());
        view_->resetArtwork();
        view_->updateLayout();
        view_->viewport()->update();
        updateRelatedHeight();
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
    connect(find, &QShortcut::activated, this, [this, ui] {
        if (view_->related)
            ui->listControls->setChecked(true);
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
        view_->automaticLayout = false;
        view_->grid = !view_->grid;
        updateMusicShelves();
        controls_->mode->setText(view_->grid ? tr("List") : tr("Grid"));
        controls_->fitToolbar(width());
        view_->updateLayout();
        view_->viewport()->update();
        updateRelatedHeight();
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

int Catalog::relatedHeight() const {
    if (!view_->related)
        return 0;
    if (view_->isHidden())
        return layout()->minimumSize().height();
    const auto *list = layout()->itemAt(layout()->indexOf(view_));
    const int controls = layout()->sizeHint().height() - list->sizeHint().height();
    return int(qMin<qint64>(QWIDGETSIZE_MAX, controls + view_->rowsHeight()));
}

void Catalog::updateRelatedHeight() {
    if (controls_->measuringRelated || (!view_->related && !controls_->relatedHeight))
        return;
    controls_->measuringRelated = true;
    QMetaObject::invokeMethod(this, [this] {
        controls_->measuringRelated = false;
        const int height = relatedHeight();
        if (std::exchange(controls_->relatedHeight, height) != height)
            emit relatedHeightChanged();
    }, Qt::QueuedConnection);
}

void Catalog::setRelatedMode(bool enabled, const MediaItem &current) {
    auto *ui = controls_;
    const auto creator = enabled && hasCreator(current) ? current.authorId : QString{};
    if (view_->related == enabled && ui->creatorId == creator)
        return;
    if (!ui->relatedBar) {
        ui->relatedBar = new QWidget(this);
        auto *bar = new QHBoxLayout(ui->relatedBar);
        bar->setContentsMargins(0, 0, 0, 0);
        bar->setSpacing(6);
        ui->relatedTitle = new QLabel(tr("Related videos"), ui->relatedBar);
        bar->addWidget(ui->relatedTitle);
        ui->all = new QPushButton(tr("All"), ui->relatedBar);
        ui->all->setObjectName("relatedAll");
        ui->creator = new QPushButton(tr("From creator"), ui->relatedBar);
        ui->creator->setObjectName("relatedCreator");
        for (auto *chip : {ui->all, ui->creator}) {
            chip->setCheckable(true);
            chip->setAutoExclusive(true);
            bar->addWidget(chip);
            connect(chip, &QPushButton::clicked, this, [this, ui, chip] {
                model_->filterCreator(chip == ui->creator ? ui->creatorId : QString{});
                updateResults();
                view_->scrollToTop();
            });
        }
        bar->addStretch();
        auto *options = new QToolButton(ui->relatedBar);
        options->setObjectName("relatedOptions");
        options->setText("⋮");
        options->setMinimumSize(32, 32);
        options->setAccessibleName(tr("Related video options"));
        options->setToolTip(options->accessibleName());
        options->setPopupMode(QToolButton::InstantPopup);
        options->setStyleSheet("QToolButton { padding: 4px 10px; border-radius: 10px; }"
                               "QToolButton:hover, QToolButton:focus { background: palette(button); }"
                               "QToolButton::menu-indicator { image: none; }");
        auto *menu = new QMenu(options);
        connect(model_, &QAbstractItemModel::modelAboutToBeReset, menu, &QMenu::close);
        connect(&app_.store(), &Store::profileAboutToChange, menu, &QMenu::close);
        ui->playRelated = menu->addAction(ui->play->text(), this, [this] { playAll(false); });
        ui->playRelated->setObjectName("playRelated");
        ui->shuffleRelated = menu->addAction(ui->shuffle->text(), this, [this] { playAll(true); });
        ui->sort->menu()->setTitle(ui->sort->text());
        menu->addMenu(ui->sort->menu());
        ui->listControls = menu->addAction(tr("Show list controls"));
        ui->listControls->setCheckable(true);
        connect(ui->listControls, &QAction::toggled, this, [this, ui](bool show) {
            view_->listControls = show;
            if (!show)
                ui->filter->clear();
            view_->updateLayout();
            updateResults();
        });
        options->setMenu(menu);
        bar->addWidget(options);
        static_cast<QVBoxLayout *>(layout())->insertWidget(1, ui->relatedBar);
    }
    view_->related = enabled;
    ui->relatedHeight = 0;
    ui->creatorId = creator;
    ui->listControls->setChecked(false);
    ui->all->setChecked(true);
    model_->filterCreator({});
    layout()->setContentsMargins(enabled ? QMargins() : QMargins(12, 8, 12, 8));
    view_->updateLayout();
    updateResults();
}

QSet<QString> Catalog::watchedIds(const Items &items) const {
    return model_->watchedIds(items);
}

void Catalog::applyLayout() {
    const auto layout = app_.store().setting("catalogLayout", "auto").toString();
    const auto density = app_.store().setting("catalogDensity", "standard").toString();
    view_->density = density == "compact" ? -1 : density == "large" ? 1 : 0;
    const bool list = route_ == "history" || route_ == "later" || route_ == "search-history"
        || route_ == "favorites" || route_ == "playlist" || route_ == "account-playlist" || route_.startsWith("playlist:");
    view_->automaticLayout = layout == "auto";
    view_->grid = layout == "grid" || (layout != "list" && !list);
    updateMusicShelves();
    controls_->mode->setText(view_->grid ? tr("List") : tr("Grid"));
    controls_->fitToolbar(width());
    view_->updateLayout();
    view_->viewport()->update();
    updateRelatedHeight();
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
                items.reserve(model_->rowCount());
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
        command(tr("Top charts"), "music-charts");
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

void Catalog::setMusicShelves(const Items &listenAgain, const Items &forgotten, bool enabled) {
    if (!enabled && !musicHome_)
        return;
    musicHome_ = enabled;
    auto makeRow = [this](const QString &name) {
        auto *model = new CatalogModel(app_, this);
        auto *view = new CatalogView(app_, model, this);
        view->setObjectName(name);
        view->setSelectionMode(QAbstractItemView::SingleSelection);
        view->music = true;
        view->setShelfMode(true);
        connect(&CommunityServices::forApp(app_), &CommunityServices::changed, view, [model, view] {
            if (model->reloadFilters(false))
                view->resetArtwork();
        });
        view->open = [this, model](const QModelIndex &index) {
            const auto item = model->item(index);
            emit activated(item);
        };
        view->channel = [this, model](const QModelIndex &index) {
            const auto item = model->item(index);
            emit actionRequested("channel", item);
        };
        view->menu = [this, view, model](const QModelIndex &index, const QPoint &point) {
            auto *menu = new QMenu(view);
            menu->setAttribute(Qt::WA_DeleteOnClose);
            connect(model, &QAbstractItemModel::modelAboutToBeReset, menu, &QMenu::close);
            connect(&app_.store(), &Store::profileAboutToChange, menu, &QMenu::close);
            const auto item = model->item(index);
            auto add = [this, item, menu](const QString &label, const QString &action) {
                menu->addAction(label, this, [this, item, action] { emit actionRequested(action, item); });
            };
            add(tr("Play now"), "play");
            add(tr("Play next"), "play-next");
            add(tr("Add to queue"), "queue");
            add(tr("Add to local playlist"), "playlist");
            if (hasCreator(item))
                add(tr("View channel"), "channel");
            menu->popup(point);
        };
        return view;
    };
    if (!shelves_) {
        listenAgain_ = makeRow("musicListenAgain");
        forgotten_ = makeRow("musicForgotten");
        shelves_ = new MusicShelf(listenAgain_, forgotten_, view_, controls_->tools, controls_->empty, this);
    }
    const auto fill = [](CatalogView *view, const Items &items) {
        auto *model = static_cast<CatalogModel *>(view->model());
        if (model->sameSource(items))
            return;
        view->resetArtwork();
        model->replace(items, "music", true);
        view->horizontalScrollBar()->setValue(0);
    };
    fill(listenAgain_, listenAgain);
    fill(forgotten_, forgotten);
    updateMusicShelves();
}

void Catalog::updateMusicShelves() {
    if (!shelves_)
        return;
    const bool enabled = musicHome_ && route_ == "music" && view_->cards();
    view_->setShelfMode(enabled);
    for (auto *row : {listenAgain_, forgotten_}) {
        row->density = view_->density;
        row->updateLayout();
    }
    shelves_->present(enabled);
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
    if (view_->related) {
        ui->all->setChecked(true);
        model_->filterCreator({});
        ui->listControls->setChecked(false);
    }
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
    updateRelatedHeight();
    const auto hidden = model_->hiddenCount();
    controls_->community->setVisible(hidden > 0);
    if (hidden > 0) {
        const auto label = model_->showingHidden() ? tr("Hide these results") : tr("Show hidden results");
        controls_->community->setText(tr("%1 (%2)").arg(label, locale().toString(hidden)));
    }
    if (controls_->relatedBar) {
        auto *ui = controls_;
        ui->relatedBar->setVisible(view_->related && !model_->empty());
        const bool split = view_->related && model_->canFilterCreator(ui->creatorId);
        ui->relatedTitle->setVisible(!split);
        ui->all->setVisible(split);
        ui->creator->setVisible(split);
        if (!split) {
            ui->all->setChecked(true);
            model_->filterCreator({});
        }
    }
    const bool empty = !model_->rowCount();
    const bool playable = route_ != "search-history" && model_->hasPlayable();
    view_->setVisible(!empty);
    controls_->tools->setVisible(!model_->empty() && !view_->compactRelated());
    if (view_->related) {
        controls_->playRelated->setEnabled(playable);
        controls_->shuffleRelated->setEnabled(playable);
    }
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
    updateRelatedHeight();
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
        && !item.extra.value(QLatin1String("mix")).toBool() && !restrictedPlaybackOrigin(item)) {
        const int occurrence = model_->playlistOccurrence(index);
        if (occurrence < 0)
            return item;
        item.extra.insert(QLatin1String("playlistId"), controls_->playlistId);
        item.extra.insert(QLatin1String("playlistTitle"), controls_->playlistTitle);
        item.extra.insert(QLatin1String("playlistOccurrence"), occurrence);
    }
    return item;
}

void Catalog::playAll(bool shuffle) {
    if (collection_ && collection_->hasMore()) {
        readRemaining([this, shuffle] { playAll(shuffle); });
        return;
    }
    Items playable;
    playable.reserve(model_->rowCount());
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
    }
    if (!query && !local) {
        if (hasCreator(item))
            add(tr("View channel"), "channel");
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
