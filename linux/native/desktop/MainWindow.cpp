#include "Browser.h"
#include "Catalog.h"
#include "Details.h"
#include "DiscoveryBar.h"
#include "Navigation.h"
#include "PlaylistResume.h"
#include "Settings.h"
#include "Theme.h"
#include "VideoFilters.h"
#include "core/community.h"
#include "core/discovery.h"
#include "core/durable.h"
#include "core/modules.h"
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
#include <QRandomGenerator>
#include <QScreen>
#include <QShortcut>
#include <QSplitter>
#include <QStackedWidget>
#include <QStyle>
#include <QTimer>
#include <QVBoxLayout>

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

const QMap<Page, QString> pageRoutes{
    {Page::Home, "home"}, {Page::Music, "music"}, {Page::Subscriptions, "subscriptions"},
    {Page::Playlists, "playlists"}, {Page::History, "history"}, {Page::WatchLater, "later"},
    {Page::Downloads, "downloads"}, {Page::LocalMusic, "library"}, {Page::Podcasts, "podcasts"},
    {Page::Player, "player"}, {Page::Settings, "settings"}
};

void updateTheme(Store &store) {
    applyTheme(store.setting("theme", "dark").toString(), store.setting("palette", "purple").toString(),
               store.setting("blackBackground", false).toBool());
}

bool partialPlayback(qint64 positionMs, qint64 durationMs) {
    return positionMs > 0 && positionMs < durationMs - durationMs / 10;
}

class FlowWatchLayout final : public QWidget {
public:
    FlowWatchLayout(QStackedWidget *pages, Details *details, QWidget *metadata)
        : pages_(pages), details_(details), metadata_(metadata) {
        row_->setContentsMargins(0, 0, 0, 0);
        row_->setSpacing(paneGap);
        column_->setChildrenCollapsible(false);
        column_->addWidget(pages_);
        row_->addWidget(column_, 1);
    }

    bool active() const { return details_->parentWidget() == column_; }

    void open(const MediaItem &item) {
        clear();
        pages_->removeWidget(details_);
        column_->addWidget(details_);
        if (metadata_)
            metadata_->hide();
        details_->setMinimumHeight(4 * details_->fontMetrics().lineSpacing());
        details_->showVideo(item, true);
        details_->show();
        updatePane();
        column_->setSizes({height() * 2 / 3, height() / 3});
    }

    void clear() {
        if (!active())
            return;
        dock(false);
        details_->clear();
        details_->hide();
        details_->setMinimumHeight(0);
        pages_->addWidget(details_);
        pages_->setMinimumHeight(0);
        if (metadata_)
            metadata_->show();
    }

protected:
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        if (active())
            updatePane();
    }

private:
    void updatePane() {
        const int available = height() - details_->minimumHeight() - column_->handleWidth();
        const int playerHeight = pages_->currentWidget()->minimumSizeHint().height();
        pages_->setMinimumHeight(qMax(0, qMin(available, playerHeight)));
        const QSize viewport = window()->size();
        const bool wide = viewport.height() >= 480 && viewport.width() >= 840
            && viewport.width() > viewport.height() && width() >= 2 * paneWidth + paneGap;
        dock(wide && !details_->relatedPane()->isHidden());
    }

    void dock(bool enabled) {
        if (docked_ == enabled)
            return;
        docked_ = enabled;
        auto *pane = details_->relatedPane();
        if (enabled) {
            details_->setRelatedDocked(true);
            pane->setFixedWidth(paneWidth);
            row_->addWidget(pane);
            pane->show();
        } else {
            row_->removeWidget(pane);
            pane->setMinimumWidth(0);
            pane->setMaximumWidth(QWIDGETSIZE_MAX);
            details_->setRelatedDocked(false);
        }
    }

    static constexpr int paneWidth = 360;
    static constexpr int paneGap = 24;
    QStackedWidget *pages_;
    Details *details_;
    QWidget *metadata_;
    QHBoxLayout *row_ = new QHBoxLayout(this);
    QSplitter *column_ = new QSplitter(Qt::Vertical);
    bool docked_ = false;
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
    void syncTransport();
    void showPlayingVideo();
    void updateDiscovery();
    void renderDiscovery();
    void refreshRoute(const QString &route);
    Items continuingVideos() const;
    void updateSidebar();
    void openStartupPage();
    void toggleQueue();
    void windowAction(const QString &action);
    void setProfile();
    void manageProfiles();
    void resetProfile();
    void retireSearch(bool discardDrafts);
    void search(const QString &text, bool music);
    void navigate(Page page, const MediaItem &item);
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
    DiscoveryBar *discovery_ = new DiscoveryBar;
    QStackedWidget *stack_ = new QStackedWidget;
    Catalog *catalog_;
    Browser *browser_;
    Details *details_;
    FlowWatchLayout *watch_;
    bool watchRetired_ = false;
    Settings *settings_ = nullptr;
    QWidget *noticeArea_ = new QWidget;
    QLabel *notice_ = new QLabel;
    QTimer noticeTimer_;
    QTimer continueRefresh_;
    std::optional<QStringList> homeTopics_;
    static constexpr int expandedSidebarThreshold = 960;
    bool compact_ = false;
    bool narrowExpanded_ = false;
    bool queueOpen_ = false;
    bool wasMaximized_ = false;
    Location current_;
    QList<Location> history_;
    QList<Location> forward_;
    QMap<QString, QWidget *> pages_;
};

MainWindow::MainWindow(App &app, const Views &views)
    : app_(app), store_(app.store()), views_(views), catalog_(new Catalog(app)),
      browser_(new Browser(app, catalog_)), details_(new Details(app)) {
    setWindowTitle(QStringLiteral("Videre (Beta)"));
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
    connect(sidebar_, &Sidebar::activated, this, [this](const QString &route) { go(route); });
    connect(sidebar_, &Sidebar::toggleRequested, this, [this] {
        if (width() < expandedSidebarThreshold)
            narrowExpanded_ = !narrowExpanded_;
        else {
            compact_ = !sidebar_->isCompact();
            store_.setSetting("compactSidebar", compact_);
        }
        syncLayout();
    });
    connect(header_, &Header::backRequested, this, &MainWindow::back);
    connect(header_, &Header::homeRequested, this, [this](bool music) { go(music ? "music" : "home"); });
    connect(header_, &Header::searchRequested, this, [this](const QString &text, bool music) {
        const QUrl url(text, QUrl::StrictMode);
        if (url.scheme() == "http" || url.scheme() == "https")
            app_.open(url);
        else
            search(text, music);
    });
    connect(header_, &Header::shortcutsRequested, this, &MainWindow::showShortcuts);
    connect(header_, &Header::profileRequested, this, &MainWindow::manageProfiles);
    connect(browser_, &Browser::openRequested, this, &MainWindow::go);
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
        showLocation({destination, {}});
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
        if (watch_->active() && (state.item.kind != Kind::Video || state.item.id != current_.item.id
                                 || state.item.instanceId != current_.item.instanceId))
            watch_->clear();
        syncTransport();
    });
    connect(&app_, &App::queueChanged, this, &MainWindow::syncTransport);
    connect(&app_, &App::accountSessionChanged, this, [this](const QString &instanceId) {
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
        retireSearch(false);
        if (current_.route.isEmpty())
            openStartupPage();
        else if (current_.route != "local-feed" && !current_.isSearch()) {
            if (stack_->currentWidget() != catalog_)
                browser_->clear();
            if (stack_->currentWidget() == catalog_ || current_.isDetail())
                refresh();
        }
    });
    connect(&store_, &Store::settingChanged, this, [this](const QString &key) {
        if (key == "theme" || key == "palette" || key == "blackBackground")
            updateTheme(store_);
        if (key == "compactSidebar" || key == "sidebarOrder" || key == "hiddenSidebarItems") {
            updateSidebar();
            syncLayout();
        }
        if ((current_.route == "home" && key == "homeSections") ||
            (current_.route == "music" && (key == "musicSections" || key == "musicPlaylistShortcuts")))
            updateDiscovery();
        if (changesSearchScope(key))
            retireSearch(key == "incognito" && !store_.setting(key).toBool());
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
        const bool music = current_.route == "music";
        if (!home && !music)
            return;
        if (name == "hidden" || name == "blockedChannels" || name == "favorites"
            || (home && (name == "subscriptions" || name == "filters"))) {
            updateDiscovery();
        } else if (home && (name == "history" || name == "watchState")
                   && store_.setting("homeSections").toStringList().contains("continueWatching")) {
            continueRefresh_.start();
        } else if (music && (name == "playlists" || name.startsWith("playlist:"))
                   && !store_.setting("musicPlaylistShortcuts").toStringList().isEmpty()) {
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
    shell->addWidget(sidebar_);
    auto *body = new QVBoxLayout;
    body->addWidget(header_);
    body->addWidget(discovery_);
    notice_->setObjectName("notice");
    notice_->setTextFormat(Qt::PlainText);
    notice_->setWordWrap(true);
    notice_->setAlignment(Qt::AlignCenter);
    notice_->setMargin(8);
    notice_->setBackgroundRole(QPalette::AlternateBase);
    notice_->setAutoFillBackground(true);
    noticeArea_->hide();
    noticeTimer_.setSingleShot(true);
    connect(&noticeTimer_, &QTimer::timeout, noticeArea_, &QWidget::hide);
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
    messages->addWidget(notice_);
    auto *layers = new QGridLayout;
    layers->addWidget(pane, 0, 0);
    layers->addWidget(noticeArea_, 0, 0, Qt::AlignBottom);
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
    narrowExpanded_ = false;
    header_->setProfile(store_.profiles().value(store_.profileId()));
    updateSidebar();
}

void MainWindow::updateSidebar() {
    compact_ = store_.setting("compactSidebar", false).toBool();
    sidebar_->setRoutes(store_.setting("sidebarOrder").toStringList(), store_.setting("hiddenSidebarItems").toStringList());
}

void MainWindow::openStartupPage() {
    const auto requested = store_.setting("startupPage", "home").toString();
    const auto &routes = sidebar_->visibleRoutes();
    const auto available = [this](const QString &id) { return !pages_.contains(id) || pages_.value(id); };
    if (routes.contains(requested) && available(requested))
        return go(requested);
    const auto first = std::find_if(routes.cbegin(), routes.cend(), available);
    go(first == routes.cend() ? QStringLiteral("settings") : *first);
}

void MainWindow::resetProfile() {
    watch_->clear();
    current_ = {};
    updateDiscovery();
    history_.clear();
    forward_.clear();
    browser_->clear();
    details_->clear();
    header_->setQuery({});
    noticeTimer_.stop();
    notice_->clear();
    noticeArea_->hide();
    queueOpen_ = false;
    if (settings_) {
        stack_->removeWidget(settings_);
        settings_->deleteLater();
        settings_ = nullptr;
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

void MainWindow::renderDiscovery() {
    discovery_->chosen = {};
    if ((current_.route != "home" && current_.route != "music") || store_.setting("incognito", false).toBool()) {
        discovery_->setChoices({});
        return;
    }

    QStringList labels;
    QList<std::function<void()>> actions;
    auto add = [&](const QString &label, std::function<void()> action) {
        labels << label;
        actions.append(std::move(action));
    };
    if (current_.route == "home") {
        auto sections = store_.setting("homeSections", QStringList{"topics"}).toStringList();
        sections.removeDuplicates();
        for (const auto &section : std::as_const(sections)) {
            if (section == "topics" && !store_.instances().isEmpty()) {
                if (!homeTopics_)
                    homeTopics_ = videoDiscoveryQueriesFor(app_);
                for (const auto &topic : std::as_const(*homeTopics_))
                    add(topic, [this, topic] { search(topic, false); });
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
                add(tr("Feed"), [this] { go("feed"); });
            } else if (section == "local-feed") {
                add(tr("On-device feed"), [this] { go("local-feed"); });
            } else if (section == "offline") {
                add(tr("Offline videos"), [this] { go("offline"); });
            }
        }
    } else {
        const QStringList defaults{"onRepeat", "rediscover", "timeOfDay", "dailyMixes", "playlists"};
        auto sections = store_.setting("musicSections", defaults).toStringList();
        sections.removeDuplicates();
        const bool useHistory = sections.contains("onRepeat") || sections.contains("rediscover")
            || sections.contains("timeOfDay") || sections.contains("dailyMixes");
        const auto shelves = useHistory ? musicShelvesFor(app_) : MusicShelves{};
        auto play = [&](const QString &label, const Items &tracks) {
            if (!tracks.isEmpty())
                add(label, [this, tracks] { app_.playQueue(tracks); });
        };
        for (const auto &section : std::as_const(sections)) {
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
                auto shortcuts = store_.setting("musicPlaylistShortcuts").toStringList();
                if (shortcuts.isEmpty())
                    continue;
                shortcuts.removeDuplicates();
                const auto playlists = Browser::playlists(store_);
                for (const auto &id : std::as_const(shortcuts)) {
                    const auto name = id.mid(QStringLiteral("playlist:").size());
                    if (!id.startsWith("playlist:") || name.isEmpty() || !playlists.contains(name))
                        continue;
                    MediaItem playlist;
                    playlist.kind = Kind::Playlist;
                    playlist.id = id;
                    playlist.title = name;
                    playlist.extra["music"] = true;
                    add(tr("Playlist · %1").arg(name), [this, playlist] { go(playlist.id, playlist); });
                }
            }
        }
    }
    discovery_->setChoices(labels);
    discovery_->chosen = [actions = std::move(actions)](int index) { actions.at(index)(); };
}

void MainWindow::showPlayingVideo() {
    if (current_.route != "player")
        return;
    const auto &item = app_.state().item;
    current_.item = item;
    const auto &source = app_.source();
    if (!watchRetired_ && item.kind == Kind::Video && !item.id.isEmpty() && !source.url.isEmpty()
        && !source.url.isLocalFile() && !item.url.isLocalFile() && source.item.key() == item.key())
        watch_->open(item);
}

void MainWindow::syncTransport() {
    if (!views_.transport)
        return;
    const bool visible = (current_.route != "player" || watch_->isHidden())
        && (app_.state().status != PlaybackStatus::Stopped || !app_.queue().isEmpty());
    if (visible == views_.transport->isHidden())
        views_.transport->setVisible(visible);
}

void MainWindow::syncLayout() {
    constexpr int contentWidth = 576;
    constexpr int queueWidth = 320;
    if (width() >= expandedSidebarThreshold)
        narrowExpanded_ = false;
    sidebar_->setCompact(width() < expandedSidebarThreshold ? !narrowExpanded_ : compact_);
    header_->setBackEnabled(queueOpen_ || !history_.isEmpty());
    if (!views_.queue) {
        syncTransport();
        return;
    }
    const int available = width() - sidebar_->width();
    const bool replacePage = queueOpen_ && available < contentWidth + queueWidth;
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

void MainWindow::retireSearch(bool discardDrafts) {
    if (discardDrafts) {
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
        header_->setQuery({});
        header_->setMusic(music);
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
    if (page == Page::Subscriptions && item.extra.value("openFeed").toBool()) {
        go("feed");
    } else if (page == Page::Search) {
        search(item.title, item.extra.value("music").toBool());
    } else if (page == Page::Details) {
        const auto &playing = app_.state().item;
        if (item.kind == Kind::Video && !item.id.isEmpty() && item.key() == playing.key()
            && item.instanceId == playing.instanceId && !app_.source().url.isEmpty()
            && !app_.source().url.isLocalFile()) {
            if (!watch_->active())
                go("player", playing);
            return;
        }
        const auto localPrefix = QStringLiteral("playlist:");
        if (item.id.startsWith(localPrefix)) {
            if (item.kind == Kind::Playlist && item.extra.value("profileId").toString() == store_.profileId()
                && Browser::playlists(store_).contains(item.id.sliced(localPrefix.size())))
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

void MainWindow::showLocation(const Location &location, bool allowResume) {
    watch_->clear();
    if (stack_->currentWidget() == details_)
        details_->clear();
    if (stack_->currentWidget() == catalog_ && !browser_->canResume(current_.route, current_.item))
        browser_->clear();
    else
        browser_->cancel();
    current_ = location;
    if (current_.route == "player")
        current_.item = app_.state().item;
    updateDiscovery();
    const auto &route = current_.route;
    const auto &item = current_.item;
    header_->setMusic(current_.isMusic());
    header_->setQuery(current_.isSearch() ? item.title : QString());
    sidebar_->setCurrent(route.startsWith("playlist:") ? QStringLiteral("playlists")
                         : route == "local-feed" ? QStringLiteral("subscriptions") : route);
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
    } else if (auto *page = pages_.value(route)) {
        stack_->setCurrentWidget(page);
        if (route == "player")
            showPlayingVideo();
    } else if (current_.isDetail()) {
        stack_->setCurrentWidget(details_);
        if (route == "channel")
            details_->showChannel(item);
        else
            details_->showVideo(item);
    } else {
        stack_->setCurrentWidget(catalog_);
        if (current_.searchDraft)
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
    if (!current_.route.isEmpty() && current_ != next && !(current_.route == "player" && route == "player")) {
        constexpr int historyLimit = 64;
        if (history_.size() == historyLimit)
            history_.removeFirst();
        history_.append(current_);
        forward_.clear();
    }
    showLocation(next);
}

void MainWindow::back() {
    if (queueOpen_) {
        toggleQueue();
    } else if (!history_.isEmpty()) {
        forward_.append(current_);
        showLocation(history_.takeLast(), true);
    }
}

void MainWindow::forward() {
    if (!forward_.isEmpty()) {
        history_.append(current_);
        showLocation(forward_.takeLast(), true);
    }
}

void MainWindow::refresh() {
    if (stack_->currentWidget() == catalog_) {
        updateDiscovery();
        browser_->reload();
    } else if (current_.isDetail())
        showLocation(current_);
    else if (current_.route == "library" && views_.localMusic)
        QMetaObject::invokeMethod(views_.localMusic, "refreshLibrary");
}

void MainWindow::refreshRoute(const QString &route) {
    if (current_.route == route)
        refresh();
    else if (stack_->currentWidget() != catalog_ && browser_->canResume(route, {}))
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
    if (!text.isEmpty()) {
        noticeArea_->raise();
        noticeTimer_.start(6s);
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
    } else if (action == "queue") {
        toggleQueue();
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
            const auto route = sidebar_->visibleRoutes().value(i);
            if (!route.isEmpty())
                go(route);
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
    add(tr("Seek 10 seconds"), "← / →");
    add(tr("Volume"), "↓ / ↑");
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
        else
            back();
        return;
    }
    const auto &state = app_.state();
    if ((state.status == PlaybackStatus::Stopped && app_.queue().isEmpty())
        || (focusWidget() && focusWidget()->testAttribute(Qt::WA_InputMethodEnabled)))
        return QMainWindow::keyPressEvent(event);
    constexpr qint64 seekStepMs = 10000;
    constexpr double volumeStep = 0.05;
    switch (event->key()) {
    case Qt::Key_Space:
        if (!event->isAutoRepeat())
            app_.toggle();
        break;
    case Qt::Key_Left:
    case Qt::Key_Right:
        if (state.seekable) {
            const auto position = state.positionMs + (event->key() == Qt::Key_Left ? -seekStepMs : seekStepMs);
            emit app_.seekRequested(qBound<qint64>(0, position, state.durationMs));
        }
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
