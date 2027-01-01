#include "Browser.h"
#include "Catalog.h"
#include "Details.h"
#include "DiscoveryBar.h"
#include "Navigation.h"
#include "PlaylistResume.h"
#include "Settings.h"
#include "Theme.h"
#include "TouchScroll.h"
#include "VideoFilters.h"
#include "core/community.h"
#include "core/discovery.h"
#include "core/durable.h"
#include "core/modules.h"
#include "core/seek_step.h"
#include "recommendations/preferences.h"
#include "recommendations/profile_signals.h"

#include <QAbstractButton>
#include <QApplication>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFileDialog>
#include <QFormLayout>
#include <QGridLayout>
#include <QKeyEvent>
#include <QLabel>
#include <QLineEdit>
#include <QMainWindow>
#include <QMouseEvent>
#include <QPainter>
#include <QPushButton>
#include <QRandomGenerator>
#include <QScreen>
#include <QScrollArea>
#include <QScrollBar>
#include <QSet>
#include <QShortcut>
#include <QSplitter>
#include <QStackedWidget>
#include <QStyle>
#include <QTimer>
#include <QToolButton>
#include <QVBoxLayout>
#include <QWheelEvent>

#include <algorithm>
#include <chrono>
#include <functional>
#include <optional>
#include <utility>

namespace videre {
namespace {

using namespace std::chrono_literals;

struct Location {
    QString route;
    MediaItem item;
    bool searchDraft = false;
    QVariantMap channelState = {};

    bool isSearch() const { return route == "search" || route == "music-search"; }
    bool isDetail() const { return route == "details" || route == "channel"; }
    bool isMusic() const {
        return route == "music" || route == "music-search" || route == "library" || route == "album"
            || item.kind == Kind::Artist || item.isAudio() || item.extra.value("music").toBool();
    }
    bool operator==(const Location &other) const {
        return route == other.route && item.id == other.item.id && item.kind == other.item.kind
            && item.instanceId == other.item.instanceId && item.title == other.item.title
            && item.extra == other.item.extra;
    }
};

MediaItem musicPage(const QString &route) {
    MediaItem item;
    item.extra["music"] = true;
    const auto prefix = QStringLiteral("playlist:");
    if (route.startsWith(prefix)) {
        item.kind = Kind::Playlist;
        item.id = route;
        item.title = route.sliced(prefix.size());
    }
    return item;
}

bool hasLocalPlaylist(const Store &store, const MediaItem &item) {
    const auto prefix = QStringLiteral("playlist:");
    return item.kind == Kind::Playlist && item.id.startsWith(prefix) && item.id.size() > prefix.size()
        && (store.contains("playlists", item) || store.count(item.id) > 0);
}

const QMap<Page, QString> pageRoutes{
    {Page::Home, "home"}, {Page::Music, "music"}, {Page::Subscriptions, "subscriptions"},
    {Page::Playlists, "playlists"}, {Page::History, "history"}, {Page::WatchLater, "later"},
    {Page::Downloads, "downloads"}, {Page::LocalMusic, "library"}, {Page::Podcasts, "podcasts"},
    {Page::Player, "player"}, {Page::Settings, "settings"}
};

void updateTheme(Store &store) {
    applyTheme(store.setting("theme", "dark").toString(), store.setting("palette", "purple").toString(),
               store.setting("blackBackground", false).toBool(), store.setting("reduceMotion", false).toBool());
}

bool partialPlayback(qint64 positionMs, qint64 durationMs) {
    return positionMs > 0 && positionMs < durationMs - durationMs / 10;
}

class FlowWatchLayout final : public QScrollArea {
public:
    FlowWatchLayout(QStackedWidget *pages, Details *details, QWidget *metadata)
        : pages_(pages), details_(details), metadata_(metadata), body_(details->watchBody()) {
        setObjectName("watchScroll");
        setFrameShape(QFrame::NoFrame);
        setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        setVerticalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        setFocusPolicy(Qt::NoFocus);
        setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Ignored);
        setWidget(row_);
        row_->setAutoFillBackground(false);
        body_->installEventFilter(this);
        row_->setObjectName("watchColumns");
        below_->setObjectName("theaterColumns");
        column_->setChildrenCollapsible(false);
        column_->setHandleWidth(12);
        column_->addWidget(pages_);
        column_->addWidget(below_);
        below_->hide();
        discussion_->setMinimumWidth(1);
        discussion_->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Ignored);
        discussionLayout_->setContentsMargins(0, 0, 0, 0);
        below_->addWidget(discussion_);
        row_->addWidget(column_);
        auto *handle = column_->handle(1);
        handle->setToolTip(tr("Drag to resize the video. Double-click to reset."));
        handle->installEventFilter(this);
        connect(column_, &QSplitter::splitterMoved, this, [this](int position, int) {
            if (!active() || theater_ || viewport()->height() <= 0)
                return;
            playerShare_ = double(position) / viewport()->height();
            applySplit();
        });
        connect(details_, &Details::relatedAvailable, this, [this] {
            if (active())
                updatePane();
        });
        for (auto *split : {row_, below_}) {
            split->setHandleWidth(paneGap);
            auto *host = new QWidget;
            host->setMinimumWidth(minimumRail);
            host->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Ignored);
            auto *rail = new QVBoxLayout(host);
            rail->setContentsMargins(0, 0, 0, 0);
            split->addWidget(host);
            split->setCollapsible(0, false);
            split->setStretchFactor(0, 1);
            host->hide();
            auto *grip = split->handle(1);
            grip->setToolTip(tr("Drag to resize suggestions. Double-click to reset."));
            grip->installEventFilter(this);
            auto *toggle = new QToolButton(grip);
            toggle->setObjectName(split == row_ ? "toggleRelated" : "toggleTheaterRelated");
            toggle->setCursor(Qt::PointingHandCursor);
            toggle->setAutoRaise(true);
            toggle->setGeometry(0, 4, paneGap, 30);
            connect(toggle, &QToolButton::clicked, this, [this] {
                collapsed_ = !collapsed_;
                applyRail();
                applySplit();
            });
            connect(split, &QSplitter::splitterMoved, this, [this, split] {
                const auto size = split->sizes().last();
                const bool collapsed = size == 0;
                if (!collapsed)
                    railWidth_ = size;
                if (std::exchange(collapsed_, collapsed) != collapsed) {
                    updateToggle();
                    applySplit();
                }
            });
        }
    }

    bool active() const { return details_->parentWidget() == discussion_; }

    void setTheater(bool enabled) {
        theater_ = enabled;
        if (!active())
            return;
        if (auto *focus = QApplication::focusWidget(); focus && isAncestorOf(focus) && !pages_->isAncestorOf(focus))
            focus->clearFocus();
        verticalScrollBar()->setValue(0);
        updateCorners();
        updatePane();
    }

    void resetSplit() {
        railWidth_.reset();
        collapsed_ = false;
        playerShare_.reset();
        if (active())
            updatePane();
    }

    void open(const MediaItem &item) {
        if (!active()) {
            enableTouchScroll(this);
            pages_->removeWidget(details_);
            discussionLayout_->addWidget(details_);
            if (metadata_)
                metadata_->hide();
            discussion_->setMinimumHeight(4 * details_->fontMetrics().lineSpacing());
            below_->show();
            setupCorners();
            updateCorners();
            verticalScrollBar()->setValue(0);
        }
        details_->showVideo(item, true);
        details_->show();
        updatePane();
    }

    void clear() {
        if (!active())
            return;
        QScroller::scroller(viewport())->stop();
        QScroller::ungrabGesture(viewport());
        dock(nullptr);
        details_->clear();
        details_->hide();
        below_->hide();
        pages_->addWidget(details_);
        updateCorners();
        pages_->setMinimumHeight(0);
        pages_->setMaximumHeight(QWIDGETSIZE_MAX);
        verticalScrollBar()->setValue(0);
        row_->resize(viewport()->size());
        if (metadata_)
            metadata_->show();
    }

protected:
    bool eventFilter(QObject *object, QEvent *event) override {
        if (object == body_) {
            if (active() && event->type() == QEvent::LayoutRequest)
                applySplit();
            return false;
        }
        if (object == controls_) {
            if (event->type() == QEvent::ParentChange)
                updateCorners();
            return false;
        }
        const bool vertical = object == column_->handle(1);
        if (!vertical && (!docked_ || object != docked_->handle(1)))
            return QScrollArea::eventFilter(object, event);
        if (event->type() == QEvent::Paint)
            return true;
        if (!vertical) {
            if (event->type() == QEvent::MouseButtonPress || event->type() == QEvent::MouseMove) {
                const auto *mouse = static_cast<QMouseEvent *>(event);
                if (mouse->buttons().testFlag(Qt::LeftButton)) {
                    const auto point = docked_->mapFromGlobal(mouse->globalPosition().toPoint());
                    const int x = QStyle::visualPos(docked_->layoutDirection(), docked_->rect(), point).x();
                    if (mouse->button() == Qt::LeftButton)
                        railGrip_ = x - docked_->widget(0)->width();
                    else if (railGrip_)
                        docked_->resizeFirst(x - *railGrip_);
                    return true;
                }
            }
            if (event->type() == QEvent::MouseButtonRelease || event->type() == QEvent::UngrabMouse
                || event->type() == QEvent::Hide) {
                railGrip_.reset();
                return event->type() == QEvent::MouseButtonRelease;
            }
        }
        if (event->type() == QEvent::MouseButtonDblClick
            && static_cast<QMouseEvent *>(event)->button() == Qt::LeftButton) {
            if (vertical) {
                playerShare_.reset();
            } else {
                collapsed_ = false;
                railWidth_.reset();
                applyRail();
            }
            applySplit();
            return true;
        }
        return false;
    }

    void resizeEvent(QResizeEvent *event) override {
        QScrollArea::resizeEvent(event);
        if (active())
            updatePane();
        else
            row_->resize(viewport()->size());
    }

    void wheelEvent(QWheelEvent *event) override {
        const int pixels = event->pixelDelta().y();
        if (!active() || event->angleDelta().y() || !pixels) {
            QScrollArea::wheelEvent(event);
            return;
        }
        auto *bar = verticalScrollBar();
        bar->setValue(bar->value() - pixels);
        event->accept();
    }

private:
    class Divider final : public QSplitter {
    public:
        using QSplitter::QSplitter;
        void resizeFirst(int size) { moveSplitter(size, 1); }
    };

    class Corner final : public QWidget {
    public:
        Corner(FlowWatchLayout &watch, QWidget *parent, bool leading)
            : QWidget(parent), watch_(watch), leading_(leading) {
            setFixedSize(24, 24);
            setAttribute(Qt::WA_AcceptTouchEvents);
            setFocusPolicy(Qt::TabFocus);
            setAccessibleName(tr("Resize video"));
            setToolTip(tr("Drag to resize the video. Double-click to reset."));
            updateDirection();
        }

    private:
        bool left() const { return leading_ != isRightToLeft(); }

        void updateDirection() {
            setObjectName(left() ? "watchResizeLeft" : "watchResizeRight");
            setCursor(left() ? Qt::SizeBDiagCursor : Qt::SizeFDiagCursor);
        }

        void resizePlayer(QSize start, QPoint delta) {
            const int targetWidth = start.width() + (left() ? -delta.x() : delta.x());
            const int targetHeight = start.height() + delta.y();
            if (watch_.docked_ && targetWidth != watch_.pages_->width())
                watch_.row_->resizeFirst(targetWidth);
            if (targetHeight != watch_.pages_->height())
                watch_.column_->resizeFirst(targetHeight);
        }

        bool event(QEvent *event) override {
            switch (event->type()) {
            case QEvent::LayoutDirectionChange:
                updateDirection();
                break;
            case QEvent::Enter:
            case QEvent::Leave:
                update();
                break;
            case QEvent::MouseButtonDblClick:
                if (static_cast<QMouseEvent *>(event)->button() == Qt::LeftButton) {
                    origin_.reset();
                    watch_.resetSplit();
                    return true;
                }
                break;
            case QEvent::MouseButtonPress:
            case QEvent::TabletPress:
                if (static_cast<QSinglePointEvent *>(event)->button() != Qt::LeftButton)
                    break;
                [[fallthrough]];
            case QEvent::TouchBegin:
            case QEvent::TouchUpdate:
            case QEvent::MouseMove:
            case QEvent::TabletMove: {
                auto *pointer = static_cast<QPointerEvent *>(event);
                if (pointer->pointCount() != 1) {
                    origin_.reset();
                    return true;
                }
                const auto position = pointer->point(0).globalPosition().toPoint();
                if (pointer->isBeginEvent()) {
                    origin_ = position;
                    start_ = watch_.pages_->size();
                    update();
                } else if (origin_) {
                    resizePlayer(start_, position - *origin_);
                }
                event->accept();
                return true;
            }
            case QEvent::TouchEnd:
            case QEvent::TouchCancel:
            case QEvent::MouseButtonRelease:
            case QEvent::TabletRelease:
                origin_.reset();
                update();
                event->accept();
                return true;
            case QEvent::Hide:
            case QEvent::WindowDeactivate:
            case QEvent::UngrabMouse:
                origin_.reset();
                update();
                break;
            default:
                break;
            }
            return QWidget::event(event);
        }

        void keyPressEvent(QKeyEvent *event) override {
            const int step = fontMetrics().lineSpacing();
            QPoint delta;
            switch (event->key()) {
            case Qt::Key_Home: watch_.resetSplit(); return;
            case Qt::Key_Up: delta.setY(-step); break;
            case Qt::Key_Down: delta.setY(step); break;
            case Qt::Key_Left: delta.setX(-step); break;
            case Qt::Key_Right: delta.setX(step); break;
            default: QWidget::keyPressEvent(event); return;
            }
            resizePlayer(watch_.pages_->size(), delta);
        }

        void paintEvent(QPaintEvent *) override {
            if (!underMouse() && !hasFocus() && !origin_)
                return;
            QPainter painter(this);
            painter.setRenderHint(QPainter::Antialiasing);
            painter.setPen(QPen(palette().highlight(), 2, Qt::SolidLine, Qt::RoundCap));
            if (left()) {
                painter.translate(width(), 0);
                painter.scale(-1, 1);
            }
            for (int offset : {6, 12})
                painter.drawLine(18 - offset, 18, 18, 18 - offset);
        }

        FlowWatchLayout &watch_;
        bool leading_;
        std::optional<QPoint> origin_;
        QSize start_;
    };

    void setupCorners() {
        if (leading_)
            return;
        auto *page = pages_->currentWidget();
        auto *timeline = page->findChild<QHBoxLayout *>("watchTimeline");
        if (!timeline)
            return;
        leading_ = new Corner(*this, timeline->parentWidget(), true);
        trailing_ = new Corner(*this, timeline->parentWidget(), false);
        timeline->insertWidget(0, leading_);
        timeline->addWidget(trailing_);
        controls_ = page->findChild<QWidget *>("playerControls");
        if (controls_)
            controls_->installEventFilter(this);
    }

    void updateCorners() {
        if (!leading_)
            return;
        const bool visible = active() && !theater_ && (!controls_ || controls_->window() == window());
        leading_->setVisible(visible);
        trailing_->setVisible(visible);
    }

    void updateToggle() {
        auto *toggle = docked_->handle(1)->findChild<QToolButton *>();
        const auto label = collapsed_ ? tr("Show suggestions") : tr("Hide suggestions");
        toggle->setAccessibleName(label);
        toggle->setToolTip(label);
        toggle->setArrowType(collapsed_ != isRightToLeft() ? Qt::LeftArrow : Qt::RightArrow);
    }

    int preferredRail() const {
        const int width = viewport()->width();
        const int maximum = qMax(minimumRail, width - paneGap - minimumPlayer);
        return qBound(minimumRail, railWidth_.value_or(qMin(qRound(width * 0.29), 480)), maximum);
    }

    void applyRail() {
        if (!docked_)
            return;
        const int available = qMax(0, viewport()->width() - paneGap);
        const int maximum = qMax(minimumRail, available - minimumPlayer);
        docked_->widget(1)->setMaximumWidth(maximum);
        const int suggestions = collapsed_ ? 0 : preferredRail();
        const int mainWidth = available - suggestions;
        if (docked_->widget(0)->width() != mainWidth)
            docked_->setSizes({mainWidth, suggestions});
        updateToggle();
    }

    void applySplit() {
        const auto size = viewport()->size();
        if (size.isEmpty() || !active())
            return;
        const int gap = column_->handleWidth();
        const int maximum = qMax(1, size.height() - discussion_->minimumHeight() - gap);
        const int minimum = qMin(maximum, qMax(minimumPlayerHeight, pages_->currentWidget()->minimumSizeHint().height()));
        const int fullHeight = qMin(qRound(size.width() * 9. / 16), qRound(size.height() * 0.86));
        int requested = fullHeight;
        if (!theater_) {
            if (playerShare_)
                requested = qRound(*playerShare_ * size.height());
            else if (wide())
                requested = qMin(qRound((size.width() - preferredRail() - paneGap) * 9. / 16),
                                 qRound(size.height() * 0.72));
            else
                requested = qRound(fullHeight * 0.75);
        }
        const int videoHeight = qBound(minimum, requested, maximum);
        const int content = qMax(discussion_->minimumHeight(), body_->minimumSizeHint().height());
        const int related = docked_ && !collapsed_ ? details_->relatedPane()->minimumSizeHint().height() : 0;
        const int railTop = theater_ ? videoHeight + gap : 0;
        const int height = qMax(size.height(), qMax(videoHeight + gap + content, railTop + related));
        pages_->setMinimumHeight(minimum);
        pages_->setMaximumHeight(maximum);
        row_->resize(size.width(), height);
        if (pages_->height() != videoHeight)
            column_->setSizes({videoHeight, height - gap - videoHeight});
    }

    bool wide() const {
        return viewport()->width() >= minimumPlayer + minimumRail + paneGap
            && window()->width() >= 840 && window()->width() > window()->height();
    }

    void updatePane() {
        column_->handle(1)->setEnabled(!theater_);
        dock(wide() && !details_->relatedPane()->isHidden() ? (theater_ ? below_ : row_) : nullptr);
        applySplit();
        applyRail();
    }

    void dock(Divider *target) {
        if (docked_ == target)
            return;
        auto *pane = details_->relatedPane();
        if (docked_) {
            auto *host = docked_->widget(1);
            host->layout()->removeWidget(pane);
            host->hide();
        }
        docked_ = target;
        details_->setRelatedDocked(target != nullptr);
        if (target) {
            auto *host = target->widget(1);
            host->layout()->addWidget(pane);
            host->show();
            pane->show();
        }
    }

    static constexpr int minimumPlayer = 464;
    static constexpr int minimumRail = 248;
    static constexpr int paneGap = 24;
    static constexpr int minimumPlayerHeight = 200;
    std::optional<double> playerShare_;
    std::optional<int> railGrip_;
    Corner *leading_ = nullptr;
    Corner *trailing_ = nullptr;
    QWidget *controls_ = nullptr;
    QStackedWidget *pages_;
    Details *details_;
    QWidget *metadata_;
    QWidget *body_;
    Divider *row_ = new Divider(Qt::Horizontal);
    Divider *column_ = new Divider(Qt::Vertical);
    Divider *below_ = new Divider(Qt::Horizontal);
    Divider *docked_ = nullptr;
    QWidget *discussion_ = new QWidget;
    QVBoxLayout *discussionLayout_ = new QVBoxLayout(discussion_);
    std::optional<int> railWidth_;
    bool collapsed_ = false;
    bool theater_ = false;
};

class MainWindow final : public QMainWindow {
public:
    MainWindow(App &app, const Views &views);
    ~MainWindow() override {
        browser_->cancel();
        details_->clear();
    }

protected:
    void resizeEvent(QResizeEvent *event) override;
    void keyPressEvent(QKeyEvent *event) override;
    void mousePressEvent(QMouseEvent *event) override;

private:
    void setUpContent();
    void setupShortcuts();
    void showShortcuts();
    void syncLayout();
    void setTheater(bool enabled);
    void setWatchNavigation(bool watching);
    void syncTransport();
    void showPlayingVideo();
    void updateDiscovery();
    void renderDiscovery();
    void openHome(bool music);
    void openMusicDestination(const QString &id);
    void showMusicMoods();
    bool musicSectionUnavailable() const;
    void refreshRoute(const QString &route);
    Items continuingVideos() const;
    void updateSidebar();
    void openSidebarRoute(const QString &route);
    void openStartupPage();
    void toggleQueue();
    void windowAction(const QString &action);
    void setProfile();
    void manageProfiles();
    void resetProfile();
    enum class SearchReset { Scope, Instances, LeavePrivate };
    void retireSearch(SearchReset reason);
    void search(const QString &text, bool music);
    void navigate(Page page, const MediaItem &item);
    Location currentLocation() const;
    void showLocation(const Location &location, bool allowResume = false);
    void go(const QString &route, const MediaItem &item = {});
    void back();
    void forward();
    void playAll(Items items, bool shuffle);
    void refresh();
    void notify(const QString &text);

    App &app_;
    Store &store_;
    Views views_;
    Sidebar *sidebar_ = new Sidebar;
    Header *header_ = new Header;
    DiscoveryBar *musicMoods_ = new DiscoveryBar(nullptr, "music");
    MusicBar *musicBar_ = new MusicBar(musicMoods_);
    QWidget *musicCharts_ = nullptr;
    DiscoveryBar *discovery_ = new DiscoveryBar;
    QPushButton *customizeHome_ = new QPushButton(tr("Customize Home…"));
    QStackedWidget *stack_ = new QStackedWidget;
    Catalog *catalog_;
    Browser *browser_;
    Details *details_;
    FlowWatchLayout *watch_;
    QSet<QString> signedInInstances_;
    bool watchRetired_ = false;
    Settings *settings_ = nullptr;
    QWidget *noticeArea_ = new QWidget;
    QLabel *notice_ = new QLabel;
    QToolButton *dismissNotice_ = popupCloseButton(this);
    QTimer noticeTimer_;
    QTimer continueRefresh_;
    std::optional<QStringList> homeTopics_;
    bool sidebarHidden_ = false;
    std::optional<bool> watchSidebarHidden_;
    bool queueOpen_ = false;
    bool wasMaximized_ = false;
    bool theater_ = false;
    bool preferTheater_ = true;
    Location current_;
    QList<Location> history_;
    QList<Location> forward_;
    QMap<QString, QWidget *> pages_;
};

MainWindow::MainWindow(App &app, const Views &views)
    : app_(app), store_(app.store()), views_(views), catalog_(new Catalog(app)),
      browser_(new Browser(app, catalog_)), details_(new Details(app)) {
    setWindowTitle(QStringLiteral("Videre"));
    setObjectName("mainWindow");
    const auto edge = style()->pixelMetric(QStyle::PM_LayoutLeftMargin, nullptr, this);
    const auto title = style()->pixelMetric(QStyle::PM_TitleBarHeight, nullptr, this);
    const auto available = screen()->availableGeometry().size() - QSize(2 * edge, 2 * edge + title);
    setMinimumSize(QSize(640, 430).boundedTo(available));
    setUpContent();
    setupShortcuts();
    setProfile();
    header_->enableSuggestions(app_);
    header_->enableVoiceInput(app_);
    connect(sidebar_, &Sidebar::activated, this, &MainWindow::openSidebarRoute);
    connect(sidebar_, &Sidebar::musicActivated, this, &MainWindow::openMusicDestination);
    const auto toggleSidebar = [this] {
        if (!watchSidebarHidden_) {
            store_.setSetting("sidebarHidden", !sidebarHidden_);
            return;
        }
        watchSidebarHidden_ = !*watchSidebarHidden_;
        syncLayout();
    };
    connect(sidebar_, &Sidebar::toggleRequested, this, toggleSidebar);
    connect(header_, &Header::toggleSidebarRequested, this, toggleSidebar);
    const auto goHome = [this] { openHome(current_.isMusic()); };
    connect(sidebar_, &Sidebar::homeRequested, this, goHome);
    connect(header_, &Header::homeRequested, this, goHome);
    connect(header_, &Header::backRequested, this, &MainWindow::back);
    connect(header_, &Header::modeRequested, this, &MainWindow::openHome);
    connect(header_, &Header::searchRequested, this, [this](const QString &text, bool music) {
        const QUrl url(text, QUrl::StrictMode);
        if (url.scheme() == "http" || url.scheme() == "https")
            app_.open(url);
        else
            search(text, music);
    });
    connect(header_, &Header::profileRequested, this, &MainWindow::manageProfiles);
    connect(browser_, &Browser::openRequested, this, [this](const QString &route, const MediaItem &item) {
        if (current_.isMusic() && route.startsWith("playlist:"))
            go(route, musicPage(route));
        else
            go(route, item);
    });
    connect(browser_, &Browser::playlistReplaced, this, [this](const QString &previous, const QString &destination) {
        auto shortcuts = store_.setting("musicPlaylistShortcuts").toStringList();
        if (shortcuts.contains(previous)) {
            if (destination.startsWith("playlist:"))
                std::replace(shortcuts.begin(), shortcuts.end(), previous, destination);
            else
                shortcuts.removeAll(previous);
            shortcuts.removeDuplicates();
            store_.setSetting("musicPlaylistShortcuts", shortcuts);
        }
        history_.removeIf([&](const Location &location) { return location.route == previous; });
        if (!history_.isEmpty() && history_.last().route == destination)
            history_.removeLast();
        forward_.clear();
        showLocation({destination, current_.isMusic() ? musicPage(destination) : MediaItem{}});
    });
    connect(catalog_, &Catalog::playAllRequested, this, &MainWindow::playAll);
    connect(details_, &Details::activated, browser_, &Browser::activate);
    connect(details_, &Details::actionRequested, browser_, &Browser::action);
    connect(details_, &Details::playAllRequested, this, &MainWindow::playAll);
    connect(details_, &Details::subscribe, browser_, &Browser::subscribe);
    connect(&app_, &App::navigationRequested, this, &MainWindow::navigate);
    connect(&app_, &App::windowRequested, this, &MainWindow::windowAction);
    connect(&app_, &App::notification, this, &MainWindow::notify);
    connect(&app_, &App::playRequested, this, [this] {
        watchRetired_ = false;
        showPlayingVideo();
    });
    connect(&app_, &App::stateChanged, this, [this](const PlayerState &state) {
        if (state.item.isAudio() || state.casting || state.status == PlaybackStatus::Stopped
            || state.status == PlaybackStatus::Error) {
            setTheater(false);
            setWatchNavigation(false);
        }
        if (watch_->active() && (state.item.kind != Kind::Video || state.item.id != current_.item.id
                                 || state.item.instanceId != current_.item.instanceId))
            watch_->clear();
        syncTransport();
    });
    connect(&app_, &App::queueChanged, this, &MainWindow::syncTransport);
    connect(&app_, &App::accountSessionChanged, this, [this](const QString &instanceId, bool signedIn) {
        if (signedIn)
            signedInInstances_.insert(instanceId);
        else
            signedInInstances_.remove(instanceId);
        const auto &playing = app_.state().item;
        if (playing.kind == Kind::Video && playing.instanceId == instanceId && authenticatedOrigin(playing.extra)) {
            watchRetired_ = true;
            watch_->clear();
            if (app_.state().status == PlaybackStatus::Loading && app_.source().url.isEmpty())
                app_.stop();
        }
        const auto retired = [&](const Location &location) {
            return location.item.instanceId == instanceId && authenticatedOrigin(location.item.extra);
        };
        history_.removeIf(retired);
        forward_.removeIf(retired);
        if (retired(current_)) {
            if (!history_.isEmpty() && history_.last().route == "playlists")
                history_.removeLast();
            showLocation({"playlists", {}});
        } else {
            header_->setBackEnabled(queueOpen_ || !history_.isEmpty());
        }
    });
    connect(&CommunityServices::forApp(app_), &CommunityServices::changed, this, &MainWindow::updateDiscovery);
    connect(&store_, &Store::profileAboutToChange, this, &MainWindow::resetProfile);
    connect(&store_, &Store::profileChanged, this, [this] {
        updateTheme(store_);
        setProfile();
    });
    connect(&store_, &Store::instancesChanged, this, [this] {
        retireSearch(SearchReset::Instances);
        if (current_.route.isEmpty())
            openStartupPage();
        else if (current_.route != "local-feed" && !current_.isSearch()) {
            if (stack_->currentWidget() != catalog_)
                browser_->clear();
            if (stack_->currentWidget() == catalog_ || current_.route == "details")
                refresh();
        }
    });
    connect(&store_, &Store::settingChanged, this, [this](const QString &key) {
        if (key == "theme" || key == "palette" || key == "blackBackground" || key == "reduceMotion")
            updateTheme(store_);
        if (key == "sidebarHidden" || key == "sidebarOrder" || key == "hiddenSidebarItems") {
            updateSidebar();
            syncLayout();
        }
        if (changesSearchScope(key))
            retireSearch(key == "incognito" && !store_.setting(key).toBool()
                             ? SearchReset::LeavePrivate : SearchReset::Scope);
        if (key == "incognito") {
            for (auto *locations : {&history_, &forward_})
                for (auto &location : *locations)
                    if (location.route == "music")
                        location.item = {};
            if (current_.route == "music" && current_.item.extra.contains("musicSection"))
                return showLocation({"music", {}});
        }
        if ((key == "musicSections" || key == "rememberHistory"
             || key == "recommendations" || key == preferences::enabledKey(true)) && musicSectionUnavailable())
            return showLocation({"music", {}});
        if ((current_.route == "home" && key == "homeSections") ||
            (current_.isMusic() && (key == "musicSections" || key == "musicPlaylistShortcuts")))
            updateDiscovery();
        if (current_.isMusic() && current_.route != "music" && (key == "incognito" ||
            key == "rememberHistory" || key == "recommendations" || key == preferences::enabledKey(true)))
            updateDiscovery();
        if (key == "incognito" && current_.route != "local-feed" && !current_.isSearch()) {
            if (stack_->currentWidget() != catalog_)
                browser_->clear();
            else
                refresh();
        } else if (key == "rememberHistory" || key == "blockedTopics" || key == "hideShorts"
                   || key == "hideLive" || key == "recommendations") {
            refreshRoute("home");
            refreshRoute("music");
        } else if (key == "discoveryTopics" || key == "discoverySubscriptions" || key == "discoveryRelated"
                   || key == "interests" || key == preferences::enabledKey(false)
                   || key == preferences::importedKey(false) || key == preferences::timelineKey(false)) {
            refreshRoute("home");
        } else if (key == "discoveryMusic" || key == "musicInterests" || key == "musicSurface" || key == "musicVariety"
                   || key == preferences::enabledKey(true) || key == preferences::importedKey(true)
                   || key == preferences::timelineKey(true) || key == preferences::starters || key == preferences::excluded) {
            refreshRoute("music");
        } else if (key == "country") {
            refreshRoute("trending");
            refreshRoute("music");
        } else if (key == "discoveryCache" && !store_.setting("incognito", false).toBool()) {
            refreshRoute("home");
            refreshRoute("music");
            refreshRoute("trending");
            refreshRoute("local-feed");
        }
    });
    continueRefresh_.setSingleShot(true);
    connect(&continueRefresh_, &QTimer::timeout, this, &MainWindow::renderDiscovery);
    connect(&store_, &Store::historyErased, this, [this](const QString &id) {
        if (current_.route == "home" || (current_.route == "music" && id.isEmpty()))
            updateDiscovery();
    });
    connect(&store_, &Store::musicHistoryErased, this, [this] {
        if (current_.route == "music")
            updateDiscovery();
    });
    connect(&store_, &Store::collectionChanged, this, [this](const QString &name) {
        if (name == preferences::ignored)
            return refreshRoute("music");
        const bool home = current_.route == "home";
        const bool music = current_.isMusic();
        if (!home && !music)
            return;
        if (name == "hidden" || name == "blockedChannels" || name == "favorites"
            || (home && (name == "subscriptions" || name == "filters"))) {
            updateDiscovery();
        } else if (home && (name == "history" || name == "watchState")
                   && store_.setting("homeSections").toStringList().contains("continueWatching")) {
            continueRefresh_.start();
        } else if (music && (name == "playlists" || name.startsWith("playlist:"))) {
            if (name != "playlists" && store_.contains("playlists", musicPage(name)))
                return;
            updateDiscovery();
        }
    });
    resize(QSize(1280, 800).boundedTo(available));
    openStartupPage();
}

void MainWindow::setUpContent() {
    auto *central = new QWidget;
    auto *layout = new QVBoxLayout(central);
    layout->setContentsMargins(0, 0, 0, 0);
    layout->setSpacing(0);
    auto *shell = new QHBoxLayout;
    shell->setSpacing(0);
    sidebar_->setCompact(true);
    shell->addWidget(sidebar_);
    auto *body = new QVBoxLayout;
    body->addWidget(header_);
    musicMoods_->setObjectName("musicMoods");
    connect(musicBar_, &MusicBar::genresRequested, this, [this] { openMusicDestination("explore"); });
    connect(musicBar_, &MusicBar::chartsRequested, this, [this] { openMusicDestination("charts"); });
    body->addWidget(musicBar_);
    auto *shortcuts = new QHBoxLayout;
    shortcuts->addWidget(discovery_, 1);
    customizeHome_->setObjectName("customizeHome");
    customizeHome_->setFlat(true);
    customizeHome_->setCursor(Qt::PointingHandCursor);
    connect(customizeHome_, &QPushButton::clicked, this, [this] { Settings::customizeHome(app_, this); });
    shortcuts->addWidget(customizeHome_, 0, Qt::AlignRight);
    body->addLayout(shortcuts);
    notice_->setObjectName("notice");
    notice_->setTextFormat(Qt::PlainText);
    notice_->setWordWrap(true);
    notice_->setAlignment(Qt::AlignCenter);
    notice_->setMargin(8);
    notice_->setBackgroundRole(QPalette::AlternateBase);
    notice_->setAutoFillBackground(true);
    noticeArea_->hide();
    dismissNotice_->setObjectName("dismissNotice");
    dismissNotice_->hide();
    noticeTimer_.setSingleShot(true);
    connect(&noticeTimer_, &QTimer::timeout, this, [this] { notify({}); });
    connect(dismissNotice_, &QToolButton::clicked, this, [this] { notify({}); });
    auto *pane = new QWidget;
    auto *pages = new QHBoxLayout(pane);
    pages->setSpacing(0);
    stack_->setObjectName("pages");
    stack_->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Ignored);
    stack_->addWidget(catalog_);
    stack_->addWidget(details_);
    pages->setContentsMargins(0, 0, 0, 0);
    watch_ = new FlowWatchLayout(stack_, details_, views_.playerMetadata);
    pages->addWidget(watch_, 1);
    pages_ = {{"library", views_.localMusic}, {"player", views_.player},
              {"downloads", views_.downloads}, {"podcasts", views_.podcasts}};
    for (auto *page : std::as_const(pages_)) {
        if (page)
            stack_->addWidget(page);
    }
    if (views_.queue) {
        pages->addWidget(views_.queue);
        views_.queue->hide();
    }
    noticeArea_->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    noticeArea_->setAttribute(Qt::WA_TransparentForMouseEvents);
    auto *messages = new QVBoxLayout(noticeArea_);
    messages->setContentsMargins(0, 0, 0, 0);
    messages->addWidget(notice_);
    auto *noticeRow = new QHBoxLayout;
    noticeRow->setContentsMargins(8, 0, 8, 8);
    noticeRow->addWidget(noticeArea_, 1);
    noticeRow->addWidget(dismissNotice_);
    auto *layers = new QGridLayout;
    layers->addWidget(pane, 0, 0);
    layers->addLayout(noticeRow, 0, 0, Qt::AlignBottom);
    body->addLayout(layers, 1);
    shell->addLayout(body, 1);
    layout->addLayout(shell, 1);
    if (views_.transport)
        layout->addWidget(views_.transport);
    setCentralWidget(central);
}

void MainWindow::manageProfiles() {
    auto *dialog = showProfiles(app_, this);
    connect(dialog, &QDialog::finished, this, [this] {
        header_->setProfile(store_.profiles().value(store_.profileId()));
    });
}

void MainWindow::setProfile() {
    watchSidebarHidden_.reset();
    header_->setProfile(store_.profiles().value(store_.profileId()));
    updateSidebar();
}

void MainWindow::updateSidebar() {
    sidebarHidden_ = store_.setting("sidebarHidden", false).toBool();
    sidebar_->setRoutes(store_.setting("sidebarOrder").toStringList(), store_.setting("hiddenSidebarItems").toStringList());
}

void MainWindow::setWatchNavigation(bool watching) {
    if (watching == watchSidebarHidden_.has_value())
        return;
    if (watching)
        watchSidebarHidden_ = true;
    else
        watchSidebarHidden_.reset();
    syncLayout();
}

void MainWindow::openSidebarRoute(const QString &route) {
    if (route == "feed" && !signedInInstances_.contains(store_.instances().value(0).id))
        go("local-feed");
    else
        go(route);
}

void MainWindow::openStartupPage() {
    const auto requested = store_.setting("startupPage", "home").toString();
    const auto &routes = sidebar_->visibleRoutes();
    const auto available = [this](const QString &id) { return !pages_.contains(id) || pages_.value(id); };
    if (routes.contains(requested) && available(requested))
        return openSidebarRoute(requested);
    const auto first = std::find_if(routes.cbegin(), routes.cend(), available);
    openSidebarRoute(first == routes.cend() ? QStringLiteral("settings") : *first);
}

void MainWindow::resetProfile() {
    signedInInstances_.clear();
    preferTheater_ = true;
    setTheater(false);
    watch_->clear();
    watch_->resetSplit();
    current_ = {};
    updateDiscovery();
    history_.clear();
    forward_.clear();
    browser_->clear();
    details_->clear();
    header_->setQuery({});
    notify({});
    queueOpen_ = false;
    if (settings_) {
        stack_->removeWidget(settings_);
        settings_->deleteLater();
        settings_ = nullptr;
    }
    if (musicCharts_) {
        stack_->removeWidget(musicCharts_);
        musicCharts_->deleteLater();
        musicCharts_ = nullptr;
    }
}

Items MainWindow::continuingVideos() const {
    if (!store_.setting("rememberHistory", true).toBool())
        return {};
    constexpr int shelfLimit = 12;
    auto history = store_.discoveryItems("history", false);
    history.removeIf([](const MediaItem &item) {
        return (item.kind != Kind::Video && item.kind != Kind::LocalVideo) || item.live || item.durationMs <= 0;
    });
    if (history.isEmpty())
        return {};
    const auto bookmarks = store_.progress(history);
    history.removeIf([&](const MediaItem &item) {
        return !partialPlayback(bookmarks.value(item.key()), item.durationMs);
    });
    if (history.isEmpty())
        return {};
    auto candidates = filterRecommendations(history, profileOptions(store_, false));
    for (auto &item : candidates)
        item.extra["positionMs"] = bookmarks.value(item.key());
    const auto watched = catalog_->watchedIds(candidates);
    const VideoFilters filters(store_.items("filters"));
    const auto &community = CommunityServices::forApp(app_);
    Items videos;
    for (const auto &item : std::as_const(candidates)) {
        if (watched.contains(item.id) || filters.visibility(item) != VideoFilters::Visibility::Show
            || (item.kind == Kind::Video && !item.url.isLocalFile() && community.view(item).hidden))
            continue;
        videos.append(item);
        if (videos.size() == shelfLimit)
            break;
    }
    return videos;
}

void MainWindow::updateDiscovery() {
    continueRefresh_.stop();
    homeTopics_.reset();
    renderDiscovery();
}

bool MainWindow::musicSectionUnavailable() const {
    if (current_.route != "music" || !current_.item.extra.contains("musicSection"))
        return false;
    const auto section = current_.item.extra.value("musicSection");
    if (section == "charts" && !views_.musicCharts)
        return true;
    if (store_.setting("incognito", false).toBool())
        return section != "genres";
    return section == "onRepeat" &&
           (!preferences::learningAllowed(store_, true) ||
            !store_.setting("musicSections", QStringList{"onRepeat"}).toStringList().contains("onRepeat"));
}

void MainWindow::openHome(bool music) {
    const auto route = music ? QStringLiteral("music") : QStringLiteral("home");
    if (current_.route != route || current_.item.extra.contains("musicSection"))
        go(route);
    else if (queueOpen_)
        toggleQueue();
}

void MainWindow::openMusicDestination(const QString &id) {
    if (!current_.isMusic())
        return;
    if (id == "home")
        return openHome(true);
    if (id == "charts") {
        if (store_.setting("incognito").toBool())
            return notify(tr("Music charts are off in incognito mode."));
        if (!views_.musicCharts)
            return notify(tr("This view is unavailable."));
    }
    if (id == "explore" || id == "onRepeat" || id == "charts")
        return go("music", Browser::musicSection(id == "explore" ? "genres" : id));
    if (id == "library" || id == "podcasts" || id == "playlists")
        return go(id);
    const auto item = musicPage(id);
    if (hasLocalPlaylist(store_, item))
        go(id, item);
}

void MainWindow::showMusicMoods() {
    auto labels = Browser::musicMoods();
    const bool podcasts = views_.podcasts != nullptr;
    if (podcasts)
        labels.prepend(tr("Podcasts"));
    const auto selected = labels.indexOf(current_.item.extra.value("mood").toString());
    musicMoods_->setChoices(labels, selected);
    musicMoods_->chosen = [this, labels, selected, podcasts](int index) {
        if (podcasts && index == 0)
            return openMusicDestination("podcasts");
        go("music", index == selected ? MediaItem{} : Browser::musicSection("mood", labels.at(index)));
    };
}

void MainWindow::renderDiscovery() {
    const bool personalized = !store_.setting("incognito", false).toBool();
    customizeHome_->setVisible(current_.route == "home" && personalized);
    const auto section = current_.item.extra.value("musicSection").toString();
    const bool music = current_.route == "music" && (personalized || section == "genres");
    if (!music || !section.isEmpty())
        catalog_->setMusicShelves({}, {}, current_.route == "music" && section.isEmpty());
    const bool browseMusic = music && section != "onRepeat";
    musicBar_->setVisible(browseMusic);
    const bool exploring = section == "genres" || section == "charts";
    musicBar_->setSection(section);
    if (browseMusic && !exploring)
        showMusicMoods();
    else {
        musicMoods_->chosen = {};
        musicMoods_->setChoices({});
    }
    QStringList musicSections;
    QStringList shortcuts;
    if (current_.isMusic()) {
        if (personalized) {
            const QStringList defaults{"onRepeat", "rediscover", "timeOfDay", "dailyMixes", "playlists"};
            musicSections = store_.setting("musicSections", defaults).toStringList();
            musicSections.removeDuplicates();
        }
        QStringList playlists;
        if (musicSections.contains("playlists")) {
            playlists = Browser::playlists(store_);
            const auto saved = store_.setting("musicPlaylistShortcuts").toStringList();
            const auto prefix = QStringLiteral("playlist:");
            for (const auto &id : saved) {
                if (!id.startsWith(prefix))
                    continue;
                const auto name = id.sliced(prefix.size());
                if (!name.isEmpty() && playlists.contains(name) && !shortcuts.contains(name))
                    shortcuts.append(name);
            }
            if (!saved.isEmpty())
                playlists = shortcuts;
        }
        auto active = current_.route;
        if (current_.route == "music")
            active = exploring ? "explore" : section == "onRepeat" ? "onRepeat" : "home";
        sidebar_->setMusic(active, playlists, musicSections.contains("onRepeat") && preferences::learningAllowed(store_, true));
    } else {
        sidebar_->setMusic({}, {}, false);
    }
    discovery_->chosen = {};
    QStringList subscriptions{"feed", "local-feed", "subscriptions"};
    QStringList labelsForSubscriptions{tr("Account feed"), tr("On-device feed"), tr("Channels")};
    if (views_.podcasts) {
        subscriptions << "podcasts";
        labelsForSubscriptions << tr("RSS feeds");
    }
    const int selected = subscriptions.indexOf(current_.route);
    if (selected >= 0 && (current_.route != "podcasts" || current_.item.extra.value("fromSubscriptions").toBool())) {
        discovery_->setChoices(labelsForSubscriptions, selected);
        discovery_->chosen = [this, subscriptions, selected](int index) {
            if (index == selected)
                return;
            MediaItem item;
            if (subscriptions.at(index) == "podcasts" || subscriptions.at(index) == "subscriptions")
                item.extra["fromSubscriptions"] = true;
            go(subscriptions.at(index), item);
        };
        return;
    }
    if (!music && (current_.route != "home" || !personalized)) {
        discovery_->setChoices({});
        return;
    }

    QStringList labels;
    QSet<int> playable;
    QList<std::function<void()>> actions;
    auto add = [&](const QString &label, std::function<void()> action) {
        labels << label;
        actions.append(std::move(action));
    };
    if (current_.route == "home") {
        auto sections = store_.setting("homeSections", Settings::defaultHomeSections()).toStringList();
        sections.removeDuplicates();
        const bool topics = sections.contains("topics") && !store_.instances().isEmpty();
        const bool showChannels = sections.contains("subscriptions");
        Items channels;
        if ((topics && !homeTopics_) || showChannels) {
            const auto options = profileOptions(store_, false);
            const auto rows = options.learningEnabled ? store_.items("subscriptions") : Items{};
            if (topics && !homeTopics_)
                homeTopics_ = videoDiscoveryQueriesFor(app_, options, rows);
            if (showChannels)
                channels = discoveryFilter(app_, false)(eligibleVideoSubscriptions(rows, options));
        }
        for (const auto &section : std::as_const(sections)) {
            if (section == "topics" && topics) {
                for (const auto &topic : std::as_const(*homeTopics_))
                    add(topic, [this, topic] { search(topic, false); });
            } else if (section == "subscriptions") {
                if (!channels.isEmpty()) {
                    add(tr("Subscriptions"), [this] { go("subscriptions"); });
                    constexpr int channelLimit = 12;
                    for (const auto &channel : channels.mid(0, channelLimit)) {
                        const auto label = channel.title.trimmed().isEmpty() ? channel.id : channel.title;
                        add(label, [this, channel] { go("channel", channel); });
                    }
                }
            } else if (section == "continueWatching") {
                for (const auto &item : continuingVideos()) {
                    const auto position = item.extra.value("positionMs").toInteger();
                    const auto percent = int(100.0 * position / item.durationMs);
                    add(tr("Continue watching · %1 (%2%)").arg(item.title, QString::number(percent)), [this, item] {
                        const auto latest = store_.progress(item);
                        if (partialPlayback(latest, item.durationMs))
                            app_.play(withoutPlaybackContext(item), latest);
                        else
                            updateDiscovery();
                    });
                }
            } else if (section == "feed") {
                add(tr("Account feed"), [this] { go("feed"); });
            } else if (section == "local-feed") {
                add(tr("On-device feed"), [this] { go("local-feed"); });
            } else if (section == "offline") {
                add(tr("Offline videos"), [this] { go("offline"); });
            }
        }
    } else {
        if (section == "onRepeat" || section == "mood" || section == "charts") {
            discovery_->setChoices({});
            return;
        }
        if (section == "genres") {
            const auto genres = Browser::musicGenres();
            const int selected = genres.indexOf(current_.item.extra.value("genre").toString());
            discovery_->setChoices(genres, selected);
            discovery_->chosen = [this, genres, selected](int index) {
                if (index != selected)
                    go("music", Browser::musicSection("genres", genres.at(index)));
            };
            return;
        }
        const bool useHistory = musicSections.contains("onRepeat") || musicSections.contains("rediscover")
            || musicSections.contains("timeOfDay") || musicSections.contains("dailyMixes");
        const auto shelves = useHistory ? musicShelvesFor(app_) : MusicShelves{};
        catalog_->setMusicShelves(musicSections.contains("onRepeat") ? shelves.onRepeat : Items{},
                                  musicSections.contains("rediscover") ? shelves.rediscover : Items{});
        auto play = [&](const QString &label, const Items &tracks) {
            if (!tracks.isEmpty()) {
                playable.insert(labels.size());
                add(label, [this, tracks] { app_.playQueue(tracks); });
            }
        };
        for (const auto &section : std::as_const(musicSections)) {
            if (section == "onRepeat")
                play(tr("On repeat"), shelves.onRepeat);
            else if (section == "rediscover")
                play(tr("Rediscover"), shelves.rediscover);
            else if (section == "timeOfDay")
                play(tr("For this time of day"), shelves.timeOfDay);
            else if (section == "dailyMixes") {
                int number = 0;
                for (const auto &mix : shelves.dailyMixes) {
                    const auto artists = mix.artists.mid(0, 2).join(", ");
                    auto name = tr("Daily mix %1").arg(++number);
                    if (!artists.isEmpty())
                        name += " · " + artists;
                    play(name, mix.tracks);
                }
            } else if (section == "playlists") {
                for (const auto &name : std::as_const(shortcuts))
                    add(tr("Playlist · %1").arg(name), [this, name] { openMusicDestination("playlist:" + name); });
            }
        }
    }
    discovery_->setChoices(labels, -1, playable);
    discovery_->chosen = [actions = std::move(actions)](int index) { actions.at(index)(); };
}

void MainWindow::showPlayingVideo() {
    if (current_.route != "player")
        return;
    const auto &item = app_.state().item;
    current_.item = item;
    if (header_->isMusic() != current_.isMusic()) {
        header_->setMusic(current_.isMusic());
        updateDiscovery();
    }
    const auto &source = app_.source();
    const bool resolving = source.url.isEmpty() && app_.state().status == PlaybackStatus::Loading;
    const bool remote = !source.url.isEmpty() && !source.url.isLocalFile() && source.item.key() == item.key()
        && source.item.instanceId == item.instanceId;
    const auto &state = app_.state();
    const bool video = !watchRetired_ && !state.casting && state.status != PlaybackStatus::Stopped
        && state.status != PlaybackStatus::Error && item.kind == Kind::Video && !item.id.isEmpty()
        && !item.url.isLocalFile() && (resolving || remote);
    if (video) {
        setWatchNavigation(true);
        if (!watch_->active())
            setTheater(preferTheater_);
        watch_->open(item);
    } else {
        watch_->clear();
        setTheater(false);
        setWatchNavigation(false);
    }
}

void MainWindow::syncTransport() {
    if (!views_.transport)
        return;
    const bool visible = (current_.route != "player" || watch_->isHidden())
        && (app_.state().status != PlaybackStatus::Stopped || !app_.queue().isEmpty());
    if (visible == views_.transport->isHidden())
        views_.transport->setVisible(visible);
}

void MainWindow::setTheater(bool enabled) {
    if (enabled == theater_)
        return;
    theater_ = enabled;
    watch_->setTheater(enabled);
    if (!enabled && !watch_->active())
        setWatchNavigation(false);
    syncLayout();
    emit app_.windowRequested(enabled ? "theater-on" : "theater-off");
}

void MainWindow::syncLayout() {
    constexpr int contentWidth = 576;
    constexpr int queueWidth = 320;
    const bool hidden = watchSidebarHidden_.value_or(sidebarHidden_);
    if (sidebar_->isHidden() != hidden) {
        if (hidden)
            header_->setSidebarHidden(true);
        sidebar_->setHidden(hidden);
        if (!hidden)
            header_->setSidebarHidden(false);
        centralWidget()->layout()->activate();
    }
    header_->setBackEnabled(queueOpen_ || !history_.isEmpty());
    if (!views_.queue) {
        syncTransport();
        return;
    }
    const int available = width() - (hidden ? 0 : sidebar_->width());
    const bool replacePage = queueOpen_ && available < contentWidth + queueWidth;
    if (auto *focus = QApplication::focusWidget(); replacePage && focus && watch_->isAncestorOf(focus))
        focus->clearFocus();
    watch_->setVisible(!replacePage);
    views_.queue->setMaximumWidth(replacePage ? QWIDGETSIZE_MAX : queueWidth);
    views_.queue->setVisible(queueOpen_);
    syncTransport();
}

void MainWindow::resizeEvent(QResizeEvent *event) {
    QMainWindow::resizeEvent(event);
    syncLayout();
}

void MainWindow::toggleQueue() {
    if (!views_.queue)
        return;
    queueOpen_ = !queueOpen_;
    syncLayout();
    if (queueOpen_)
        views_.queue->setFocus(Qt::ShortcutFocusReason);
}

void MainWindow::retireSearch(SearchReset reason) {
    for (auto *locations : {&history_, &forward_})
        for (auto &location : *locations)
            location.channelState.remove("search");
    if (current_.route == "channel") {
        auto location = currentLocation();
        const auto search = location.channelState.take("search").toString();
        if (reason != SearchReset::Scope || !search.isEmpty())
            showLocation(location);
    }
    if (reason == SearchReset::LeavePrivate) {
        header_->setQuery({});
        const auto search = [](const Location &location) { return location.isSearch(); };
        history_.removeIf(search);
        forward_.removeIf(search);
        header_->setBackEnabled(queueOpen_ || !history_.isEmpty());
        if (current_.isSearch())
            current_.item = {};
    } else {
        for (auto *locations : {&history_, &forward_})
            for (auto &location : *locations)
                location.searchDraft = location.isSearch();
    }
    if (current_.isSearch() && !current_.searchDraft) {
        current_.searchDraft = true;
        browser_->showSearchDraft();
    } else if (browser_->isSearch()) {
        browser_->clear();
    }
}

void MainWindow::search(const QString &text, bool music) {
    if (text.trimmed().isEmpty()) {
        if (current_.isMusic() != music)
            go(music ? "music-search" : "search");
        else
            header_->setQuery({});
        header_->focusSearch();
        return;
    }
    MediaItem item;
    item.title = text.trimmed();
    item.id = (music ? "music:" : "watch:") + item.title;
    item.extra["music"] = music;
    if (store_.setting("rememberSearch", true).toBool() && !store_.setting("incognito", false).toBool()) {
        if (music)
            recordMusicSearch(store_, item);
        store_.save("searchHistory", item);
    }
    go(music ? "music-search" : "search", item);
}

void MainWindow::navigate(Page page, const MediaItem &item) {
    if (page == Page::Player && !item.id.isEmpty())
        preferTheater_ = true;
    if (page == Page::Player && item.id.isEmpty() && watch_->active()) {
        if (queueOpen_)
            toggleQueue();
        return;
    }
    if (page == Page::Subscriptions && item.extra.value("openFeed").toBool()) {
        go("feed");
    } else if (page == Page::Search) {
        search(item.title, item.extra.value("music").toBool());
    } else if (page == Page::Details) {
        const auto &playing = app_.state().item;
        if (item.kind == Kind::Video && !item.id.isEmpty() && item.key() == playing.key()
            && item.instanceId == playing.instanceId && !app_.source().url.isEmpty()
            && !app_.source().url.isLocalFile()) {
            if (queueOpen_ && watch_->active()) {
                toggleQueue();
                return;
            }
            if (!watch_->active())
                go("player", playing);
            setTheater(false);
            return;
        }
        if (item.id.startsWith("playlist:")) {
            if (item.extra.value("profileId").toString() == store_.profileId() && hasLocalPlaylist(store_, item))
                go(item.id, item);
            else
                notify(tr("This playlist is unavailable in the current profile."));
            return;
        }
        switch (item.kind) {
        case Kind::Artist:
        case Kind::Channel: go("channel", item); break;
        case Kind::Playlist: go("playlist", item); break;
        case Kind::Album: go("album", item); break;
        default: go("details", item); break;
        }
    } else if (pageRoutes.contains(page)) {
        go(pageRoutes.value(page), item);
    }
}

Location MainWindow::currentLocation() const {
    auto location = current_;
    if (location.route == "channel")
        location.channelState = details_->channelState();
    return location;
}

void MainWindow::showLocation(const Location &location, bool allowResume) {
    if (location.route != "player") {
        setTheater(false);
        setWatchNavigation(false);
    }
    watch_->clear();
    if (stack_->currentWidget() == details_)
        details_->clear();
    if (stack_->currentWidget() == catalog_ && !browser_->canResume(current_.route, current_.item))
        browser_->clear();
    else
        browser_->cancel();
    current_ = location;
    if (musicSectionUnavailable())
        current_.item = {};
    if (current_.route == "player")
        current_.item = app_.state().item;
    updateDiscovery();
    const auto &route = current_.route;
    const auto &item = current_.item;
    header_->setMusic(current_.isMusic());
    header_->setQuery(current_.isSearch() ? item.title : QString());
    sidebar_->setCurrent(route.startsWith("playlist:") ? QStringLiteral("playlists")
                         : route == "local-feed" || ((route == "podcasts" || route == "subscriptions")
                                                     && item.extra.value("fromSubscriptions").toBool())
                             ? QStringLiteral("feed") : route);
    if (route == "settings") {
        if (!settings_) {
            settings_ = new Settings(app_);
            stack_->addWidget(settings_);
            auto *find = new QShortcut(QKeySequence::Find, settings_);
            connect(find, &QShortcut::activated, settings_, &Settings::focusSearch);
            connect(settings_, &Settings::profilesRequested, this, &MainWindow::manageProfiles);
            connect(settings_, &Settings::shortcutsRequested, this, &MainWindow::showShortcuts);
            connect(settings_, &Settings::collectionRequested, this, [this](const QString &id) { go(id); });
        }
        stack_->setCurrentWidget(settings_);
    } else if (route == "music" && item.extra.value("musicSection") == "charts") {
        if (!musicCharts_) {
            musicCharts_ = views_.musicCharts(app_);
            stack_->addWidget(musicCharts_);
        }
        stack_->setCurrentWidget(musicCharts_);
    } else if (auto *page = pages_.value(route)) {
        if (route == "podcasts" && page->metaObject()->indexOfMethod("setSubscriptionsView(bool)") >= 0)
            QMetaObject::invokeMethod(page, "setSubscriptionsView", Q_ARG(bool, item.extra.value("fromSubscriptions").toBool()));
        stack_->setCurrentWidget(page);
        if (route == "player")
            showPlayingVideo();
    } else if (current_.isDetail()) {
        stack_->setCurrentWidget(details_);
        if (route == "channel")
            details_->showChannel(item, current_.channelState);
        else
            details_->showVideo(item);
    } else {
        stack_->setCurrentWidget(catalog_);
        if (current_.isSearch() && item.title.isEmpty()) {
            browser_->clear();
            catalog_->setMessage(header_->isMusic() ? tr("Search music") : tr("Search videos"),
                                 tr("Enter a search above."));
        } else if (current_.searchDraft)
            browser_->showSearchDraft();
        else if (!allowResume || !browser_->canResume(route, item))
            browser_->open(route, item);
    }
    queueOpen_ = false;
    syncLayout();
}

void MainWindow::go(const QString &route, const MediaItem &item) {
    if (pages_.contains(route) && !pages_.value(route)) {
        notify(tr("This view is unavailable."));
        sidebar_->setCurrent(current_.route);
        return;
    }
    Location next{route, item};
    if (current_.isMusic() && (route == "downloads" || route == "favorites" || route == "history"
                              || route == "playlists" || route == "settings" || route == "podcasts")
        && !item.extra.value("fromSubscriptions").toBool())
        next.item.extra["music"] = true;
    if (!current_.route.isEmpty() && current_ != next && !(current_.route == "player" && route == "player")) {
        constexpr int historyLimit = 64;
        if (history_.size() == historyLimit)
            history_.removeFirst();
        history_.append(currentLocation());
        forward_.clear();
    }
    showLocation(next);
}

void MainWindow::back() {
    if (queueOpen_) {
        toggleQueue();
    } else if (!history_.isEmpty()) {
        forward_.append(currentLocation());
        showLocation(history_.takeLast(), true);
    }
}

void MainWindow::forward() {
    if (!forward_.isEmpty()) {
        history_.append(currentLocation());
        showLocation(forward_.takeLast(), true);
    }
}

void MainWindow::refresh() {
    if (stack_->currentWidget() == catalog_) {
        updateDiscovery();
        browser_->reload();
    } else if (current_.isDetail())
        showLocation(currentLocation());
    else if (current_.route == "library" && views_.localMusic)
        QMetaObject::invokeMethod(views_.localMusic, "refreshLibrary");
}

void MainWindow::refreshRoute(const QString &route) {
    if (current_.route == route)
        refresh();
    else if (stack_->currentWidget() != catalog_ && browser_->canResumeRoute(route))
        browser_->clear();
}

void MainWindow::playAll(Items items, bool shuffle) {
    if (items.isEmpty())
        return;
    if (shuffle)
        std::shuffle(items.begin(), items.end(), *QRandomGenerator::global());
    app_.playQueue(items);
}

void MainWindow::notify(const QString &text) {
    notice_->setText(text);
    noticeArea_->setVisible(!text.isEmpty());
    dismissNotice_->setVisible(!text.isEmpty());
    if (!text.isEmpty()) {
        noticeArea_->raise();
        dismissNotice_->raise();
        noticeTimer_.start(6s);
    } else {
        noticeTimer_.stop();
    }
}

void MainWindow::windowAction(const QString &action) {
    if (action == "raise") {
        if (isMinimized())
            setWindowState(windowState() & ~Qt::WindowMinimized);
        show();
        raise();
        activateWindow();
    } else if (action == "quit") {
        QApplication::quit();
    } else if (action == "back") {
        back();
    } else if (action == "music-charts") {
        openMusicDestination("charts");
    } else if (action == "queue") {
        toggleQueue();
    } else if (action == "theater") {
        const auto &state = app_.state();
        if (current_.route == "player" && !state.casting && !state.item.isAudio()
            && state.status != PlaybackStatus::Stopped && state.status != PlaybackStatus::Error) {
            queueOpen_ = false;
            setWatchNavigation(true);
            preferTheater_ = !theater_;
            setTheater(preferTheater_);
        }
    } else if (action == "fullscreen") {
        if (isFullScreen()) {
            if (wasMaximized_)
                showMaximized();
            else
                showNormal();
        } else {
            wasMaximized_ = isMaximized();
            showFullScreen();
        }
    }
}

void MainWindow::setupShortcuts() {
    auto bind = [this](QKeySequence keys, auto callback) {
        auto *shortcut = new QShortcut(keys, this, callback);
        shortcut->setAutoRepeat(false);
    };
    bind(Qt::CTRL | Qt::Key_L, [this] { header_->focusSearch(); });
    bind(Qt::CTRL | Qt::Key_O, [this] {
        const auto profile = store_.profileId();
        const auto file = QFileDialog::getOpenFileName(this, tr("Open audio or video"));
        if (!file.isEmpty() && store_.profileId() == profile)
            app_.open(QUrl::fromLocalFile(file));
    });
    bind(Qt::CTRL | Qt::Key_J, [this] { toggleQueue(); });
    bind(Qt::CTRL | Qt::Key_Comma, [this] { go("settings"); });
    bind(Qt::CTRL | Qt::Key_Slash, [this] { showShortcuts(); });
    bind(Qt::ALT | Qt::Key_Left, [this] { back(); });
    bind(Qt::ALT | Qt::Key_Right, [this] { forward(); });
    bind(Qt::Key_F5, [this] { refresh(); });
    bind(Qt::Key_F11, [this] { windowAction("fullscreen"); });
    bind(Qt::CTRL | Qt::SHIFT | Qt::Key_P, [this] { emit app_.windowRequested("pip"); });
    for (int i = 0; i < 9; ++i) {
        bind(Qt::CTRL | static_cast<Qt::Key>(Qt::Key_1 + i), [this, i] {
            sidebar_->activateShortcut(i);
        });
    }
}

void MainWindow::showShortcuts() {
    QDialog dialog(this);
    dialog.setWindowTitle(tr("Keyboard shortcuts"));
    auto *form = new QFormLayout(&dialog);
    auto add = [form](const QString &action, const QString &keys) {
        auto *text = new QLabel(keys);
        text->setObjectName("muted");
        form->addRow(action, text);
    };
    add(tr("Search"), "Ctrl+L");
    if (auto *mic = header_->findChild<QAbstractButton *>("voiceSearch"); mic && mic->isVisible())
        add(tr("Voice search"), "Ctrl+Shift+M");
    add(tr("Filter the current list"), "Ctrl+F");
    add(tr("Open audio or video"), "Ctrl+O");
    add(tr("Sidebar destinations"), "Ctrl+1 … Ctrl+9");
    add(tr("Back / Forward"), "Alt+← / Alt+→");
    add(tr("Refresh"), "F5");
    add(tr("Settings"), "Ctrl+,");
    add(tr("Queue"), "Ctrl+J");
    add(tr("Play or pause"), tr("Space"));
    add(tr("Seek backward / forward"), "← / →   J / L");
    add(tr("Volume"), "↓ / ↑");
    add(tr("Theater mode"), "T");
    add(tr("Fullscreen video"), "F");
    add(tr("Fullscreen"), "F11");
    add(tr("Picture in picture"), "Ctrl+Shift+P");
    add(tr("Context menu"), "Shift+F10");
    add(tr("Keyboard shortcuts"), "Ctrl+/");
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close);
    connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    form->addRow(buttons);
    dialog.exec();
}

void MainWindow::mousePressEvent(QMouseEvent *event) {
    if (event->button() == Qt::BackButton)
        back();
    else if (event->button() == Qt::ForwardButton)
        forward();
    else
        QMainWindow::mousePressEvent(event);
}

void MainWindow::keyPressEvent(QKeyEvent *event) {
    if (event->modifiers() != Qt::NoModifier)
        return QMainWindow::keyPressEvent(event);
    if (event->key() == Qt::Key_Escape) {
        if (isFullScreen())
            windowAction("fullscreen");
        else if (auto *line = qobject_cast<QLineEdit *>(focusWidget()))
            line->clearFocus();
        else if (theater_ && !queueOpen_) {
            preferTheater_ = false;
            setTheater(false);
        } else
            back();
        return;
    }
    const auto &state = app_.state();
    if ((state.status == PlaybackStatus::Stopped && app_.queue().isEmpty())
        || (focusWidget() && focusWidget()->testAttribute(Qt::WA_InputMethodEnabled)))
        return QMainWindow::keyPressEvent(event);
    constexpr double volumeStep = 0.05;
    switch (event->key()) {
    case Qt::Key_T:
    case Qt::Key_F:
        if (!event->isAutoRepeat() && current_.route == "player" && !state.item.isAudio() && !state.casting)
            emit app_.windowRequested(event->key() == Qt::Key_T ? "theater" : "fullscreen-video");
        break;
    case Qt::Key_Space:
        if (!event->isAutoRepeat())
            app_.toggle();
        break;
    case Qt::Key_Left:
    case Qt::Key_Right:
    case Qt::Key_J:
    case Qt::Key_L:
        seekStep(app_, event->key() == Qt::Key_Right || event->key() == Qt::Key_L);
        break;
    case Qt::Key_Up:
    case Qt::Key_Down:
        emit app_.volumeRequested(qBound(0.0, state.volume + (event->key() == Qt::Key_Up ? volumeStep : -volumeStep), 1.0));
        break;
    default:
        QMainWindow::keyPressEvent(event);
    }
}

}

QMainWindow *createWindow(App &app, const Views &views) {
    updateTheme(app.store());
    return new MainWindow(app, views);
}

}
