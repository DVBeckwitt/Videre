#include "Browser.h"
#include "Catalog.h"
#include "Details.h"
#include "Navigation.h"
#include "Settings.h"
#include "translation.h"
#include "core/community.h"
#include "core/instance_presets.h"
#include "core/modules.h"
#include "recommendations/preferences.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDateTime>
#include <QHBoxLayout>
#include <QInputDialog>
#include <QJsonArray>
#include <QLabel>
#include <QLineEdit>
#include <QListView>
#include <QListWidget>
#include <QMainWindow>
#include <QPointer>
#include <QPushButton>
#include <QScreen>
#include <QScrollArea>
#include <QScrollBar>
#include <QSignalSpy>
#include <QSpinBox>
#include <QSplitter>
#include <QStackedWidget>
#include <QTabWidget>
#include <QTemporaryDir>
#include <QTest>
#include <QTextBrowser>
#include <QTimer>
#include <QToolButton>
#include <utility>
#if __has_include(<QtTest/qtestwheel.h>)
#include <QtTest/qtestwheel.h>
#else
#include <QWheelEvent>
#include <QtTest/qtestspontaneevent.h>
#endif

using namespace videre;

namespace {

MediaItem video(const QString &id) {
    MediaItem item;
    item.kind = Kind::Video;
    item.title = "Video " + id;
    item.id = id;
    item.author = "Channel";
    item.authorId = "channel";
    item.isPublic = true;
    return item;
}

Instance instance() {
    return {"fixture", "Fixture", QUrl("https://fixture.invalid"), {}};
}

class FakePodcasts final : public QWidget {
    Q_OBJECT
public:
    bool subscriptions = false;
    Q_INVOKABLE void setSubscriptionsView(bool enabled) { subscriptions = enabled; }
};

class FakeLibrary final : public QWidget {
    Q_OBJECT
public:
    int refreshes = 0;
    Q_INVOKABLE void refreshLibrary() { ++refreshes; }
};

struct Fixture {
    QTemporaryDir profile;
    Store store{profile.path()};
    App app{store};
    Views views{new QWidget, new QWidget, new QWidget, new FakeLibrary, new QWidget, new FakePodcasts,
                nullptr, [](App &) {
                    auto *page = new QWidget;
                    page->setObjectName("musicCharts");
                    return page;
                }};
    std::unique_ptr<QMainWindow> window{createWindow(app, views)};
    QStackedWidget *stack = window->findChild<QStackedWidget *>("pages");
    Catalog *catalog = qobject_cast<Catalog *>(stack->currentWidget());
    QLineEdit *field = window->findChild<QLineEdit *>("search");

    Fixture() {
        window->show();
        window->activateWindow();
        QApplication::processEvents();
    }

    void submit(const QString &text, bool music = false) {
        MediaItem item;
        item.title = text;
        item.extra["music"] = music;
        app.navigate(Page::Search, item);
    }

    void watch(const QString &id, const QJsonArray &recommendations = {},
               const QString &description = QString("Watch description\n").repeated(12)) {
        QSignalSpy resolves(&app, &App::resolveRequested);
        Source source;
        source.item = video(id);
        source.item.instanceId = "fixture";
        source.item.description = description;
        source.url = QUrl("https://fixture.invalid/stream");
        if (!recommendations.isEmpty())
            source.extra["recommendations"] = recommendations;
        app.play(source.item);
        QTRY_COMPARE(resolves.size(), 1);
        emit app.resolved(resolves.first().first().toULongLong(), source);
        auto state = app.state();
        state.status = PlaybackStatus::Playing;
        app.updateState(state);
        QTRY_VERIFY(window->findChild<Details *>()->isVisible());
    }
};

}

class MainWindowTest : public QObject {
    Q_OBJECT
private slots:
    void watchDividerFollowsNavigationAndNextVideo() {
        Fixture f;
        f.window->resize(1280, 800);
        f.watch("split000001");
        emit f.app.windowRequested("theater");
        auto *column = qobject_cast<QSplitter *>(f.stack->parentWidget());
        QVERIFY(column && column->count() == 2);
        auto *handle = column->handle(1);
        QTRY_VERIFY(handle->isVisible());
        const int original = f.stack->height();
        const QPoint grip = handle->rect().center();
        QTest::mousePress(handle, Qt::LeftButton, Qt::NoModifier, grip);
        QTest::mouseMove(handle, grip - QPoint(0, 110));
        QTest::mouseRelease(handle, Qt::LeftButton, Qt::NoModifier, grip);
        QTRY_VERIFY(f.stack->height() < original - 80);
        const int adjusted = f.stack->height();
        emit f.app.windowRequested("back");
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        QTest::keyClick(f.window.get(), Qt::Key_Right, Qt::AltModifier);
        QTRY_COMPARE(f.stack->currentWidget(), f.views.player);
        QTRY_VERIFY(qAbs(f.stack->height() - adjusted) <= 1);
        f.watch("split000002");
        QTRY_VERIFY(f.stack->height() > original);
        QVERIFY(!f.window->isFullScreen());
        emit f.app.windowRequested("theater");
        QTRY_VERIFY(qAbs(f.stack->height() - adjusted) <= 1);
        QTest::mouseDClick(column->handle(1), Qt::LeftButton);
        QTRY_VERIFY(qAbs(f.stack->height() - original) <= 1);
    }

    void narrowTheaterAndFullscreenAreSeparate() {
        Fixture f;
        f.window->resize(660, 550);
        QSignalSpy actions(&f.app, &App::windowRequested);
        f.watch("watch000018");
        auto *header = f.window->findChild<Header *>();
        QVERIFY(header && header->isVisible());
        QVERIFY(actions.contains({QStringLiteral("theater-on")}));
        const auto large = f.views.player->size();
        QTest::keyClick(f.window.get(), Qt::Key_F);
        QVERIFY(actions.contains({QStringLiteral("fullscreen-video")}));
        QCOMPARE(f.views.player->size(), large);
        actions.clear();
        QTest::keyClick(f.window.get(), Qt::Key_T);
        QVERIFY(actions.contains({QStringLiteral("theater-off")}));
        QVERIFY(f.views.player->height() < large.height() * 0.85);
        QTest::keyClick(f.window.get(), Qt::Key_T);
        QCOMPARE(f.views.player->size(), large);
        QVERIFY(header->isVisible() && !f.window->isFullScreen());
        QVERIFY(!actions.contains({QStringLiteral("fullscreen-video")}));
    }

    void theaterUsesTheWindowAndKeepsTheDiscussion() {
        Fixture f;
        f.window->resize(1280, 800);
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy cancellations(&f.app, &App::cancelRequested);
        auto *sidebar = f.window->findChild<Sidebar *>();
        auto *details = f.window->findChild<Details *>();
        f.watch("watch000010");
        QTRY_COMPARE(queries.size(), 1);
        auto *scroll = f.window->findChild<QScrollArea *>("watchScroll");
        auto *menu = f.window->findChild<QToolButton *>("headerToggleSidebar");
        QVERIFY(scroll && menu && menu->isVisible());
        QVERIFY(!sidebar->isVisible() && details->isVisible());
        const auto large = f.views.player->size();
        QCOMPARE(large.width(), scroll->viewport()->width());
        QVERIFY(large.height() > scroll->viewport()->height() * 3 / 4);
        QVERIFY(!f.window->isFullScreen());
        menu->click();
        QTRY_VERIFY(sidebar->isVisible() && sidebar->isCompact());
        auto *hide = sidebar->findChild<QToolButton *>("toggleSidebar");
        QVERIFY(hide);
        hide->click();
        QTRY_VERIFY(!sidebar->isVisible());
        QTest::keyClick(f.window.get(), Qt::Key_Escape);
        QTRY_VERIFY(!sidebar->isVisible() && details->isVisible());
        QTRY_VERIFY(f.views.player->height() < large.height());
        QCOMPARE(queries.size(), 1);
        QVERIFY(cancellations.isEmpty());
        QTest::keyClick(f.window.get(), Qt::Key_T);
        QTRY_COMPARE(f.views.player->size(), large);
        f.app.navigate(Page::Details, f.app.state().item);
        QVERIFY(!sidebar->isVisible() && details->isVisible());
        QTRY_VERIFY(f.views.player->height() < large.height());
        QCOMPARE(queries.size(), 1);
        QTest::keyClick(f.window.get(), Qt::Key_T);
        auto failed = f.app.state();
        failed.status = PlaybackStatus::Error;
        f.app.updateState(failed);
        QVERIFY(sidebar->isVisible());
        QTest::keyClick(f.window.get(), Qt::Key_T);
        QVERIFY(sidebar->isVisible());
        failed.status = PlaybackStatus::Playing;
        f.app.updateState(failed);
        QTest::keyClick(f.window.get(), Qt::Key_T);
        QVERIFY(!sidebar->isVisible());
        f.app.navigate(Page::Home);
        QTRY_VERIFY(sidebar->isVisible());
        QCOMPARE(f.stack->currentWidget(), f.catalog);
    }

    void aDownloadedVideoLeavesTheOnlineTheater() {
        Fixture f;
        QSignalSpy resolves(&f.app, &App::resolveRequested);
        QSignalSpy actions(&f.app, &App::windowRequested);
        Source source;
        source.item = video("watch000016");
        source.item.instanceId = "fixture";
        f.app.play(source.item);
        QTRY_COMPARE(resolves.size(), 1);
        auto *sidebar = f.window->findChild<Sidebar *>();
        QTRY_VERIFY(sidebar->isHidden());
        QVERIFY(actions.contains({QStringLiteral("theater-on")}));
        source.url = QUrl::fromLocalFile(f.profile.filePath("download.mp4"));
        emit f.app.resolved(resolves.first().first().toULongLong(), source);
        QTRY_VERIFY(sidebar->isVisible());
        QVERIFY(actions.contains({QStringLiteral("theater-off")}));
        QVERIFY(!f.window->findChild<Details *>()->isVisible());
        QTest::keyClick(f.window.get(), Qt::Key_Escape);
        QTRY_COMPARE(f.stack->currentWidget(), f.catalog);
        f.watch("watch000017");
        QTRY_VERIFY(sidebar->isHidden());
        QCOMPARE(actions.count({QStringLiteral("theater-on")}), 2);
    }

    void watchCreatorOpensChannelAndBackRestoresItsSection_data() {
        QTest::addColumn<QString>("tab");
        QTest::newRow("popular videos") << QStringLiteral("videos");
        QTest::newRow("playlists") << QStringLiteral("playlists");
    }

    void watchCreatorOpensChannelAndBackRestoresItsSection() {
        QFETCH(QString, tab);
        Fixture f;
        f.store.setInstances({instance()});
        f.watch("watch000014");
        auto *details = f.window->findChild<Details *>();
        QPushButton *creator = nullptr;
        for (auto *button : details->findChildren<QPushButton *>())
            if (button->isVisible() && button->accessibleName() == "Channel")
                creator = button;
        QVERIFY(creator);
        QSignalSpy requests(&f.app, &App::queryRequested);
        QTest::mouseClick(creator, Qt::LeftButton);
        QTRY_COMPARE(f.stack->currentWidget(), details);
        auto hasQuery = [&](const QString &section) {
            for (const auto &request : requests) {
                const auto query = request.last().value<Query>();
                if (query.type == QueryType::Channel && query.id == "channel" && query.instanceId == "fixture"
                    && query.options.value("tab").toString() == section
                    && (section != "videos" || query.options.value("sort") == "popular"))
                    return true;
            }
            return false;
        };
        QTRY_VERIFY(hasQuery({}));
        auto choose = [details](const QString &key) {
            for (auto *combo : details->findChildren<QComboBox *>()) {
                const int index = combo->findData(key);
                if (index >= 0 && combo->isVisible()) {
                    combo->setCurrentIndex(index);
                    emit combo->activated(index);
                    return true;
                }
            }
            return false;
        };
        if (tab == "videos") {
            QVERIFY(choose("videos"));
            QVERIFY(choose("popular"));
        } else {
            QVERIFY(choose("playlists"));
        }
        QTRY_VERIFY(hasQuery(tab));
        MediaItem playlist;
        playlist.kind = Kind::Playlist;
        playlist.id = "PLsample";
        playlist.title = "Channel playlist";
        playlist.instanceId = "fixture";
        emit details->activated(playlist);
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        requests.clear();
        emit f.app.windowRequested("back");
        QCOMPARE(f.stack->currentWidget(), details);
        QTRY_VERIFY(hasQuery(tab));
        QCOMPARE(f.app.state().item.id, "watch000014");
    }

    void channelDropsPrivateDraftAndRefreshesOnceOnInstanceChange() {
        Fixture f;
        f.store.setInstances({instance()});
        f.store.setSetting("incognito", true);
        emit f.catalog->actionRequested("channel", video("watch000014"));
        auto *details = f.window->findChild<Details *>();
        QTRY_COMPARE(f.stack->currentWidget(), details);
        QLineEdit *search = nullptr;
        for (auto *field : details->findChildren<QLineEdit *>())
            if (field->isVisible() && field->placeholderText() == "Search this channel")
                search = field;
        QVERIFY(search);
        search->setText("private draft");
        f.store.setSetting("incognito", false);
        QCOMPARE(search->text(), QString());
        search->setText("submitted search");
        emit search->returnPressed();
        QCOMPARE(details->channelState().value("search").toString(), search->text());
        QSignalSpy requests(&f.app, &App::queryRequested);
        emit f.store.instancesChanged();
        QTRY_VERIFY(!requests.isEmpty());
        int profiles = 0;
        for (const auto &request : requests) {
            const auto query = request.last().value<Query>();
            if (query.type == QueryType::Channel) {
                QVERIFY(query.text.isEmpty());
                ++profiles;
            }
        }
        QCOMPARE(profiles, 1);
        QVERIFY(search->text().isEmpty());
    }

    void subscriptionsPreferAnAvailableFeed() {
        Fixture f;
        f.store.setInstances({instance()});
        auto *sidebar = f.window->findChild<Sidebar *>();
        auto *route = sidebar->findChild<QToolButton *>("nav-feed");
        QVERIFY(route);
        QSignalSpy queries(&f.app, &App::queryRequested);
        route->click();
        auto *local = f.window->findChild<QPushButton *>("discoveryChoice-1");
        QVERIFY(local && local->isChecked() && route->isChecked());
        QVERIFY(queries.isEmpty());
        emit f.app.accountSessionChanged("fixture", true);
        route->click();
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.first().last().value<Query>().type, QueryType::Feed);
        emit f.app.accountSessionChanged("fixture", false);
        route->click();
        QVERIFY(local->isChecked() && route->isChecked());
    }

    void subscriptionsIncludeChannelsAndRssWithoutStartingAnotherRequest() {
        Fixture f;
        f.store.setInstances({instance()});
        QSignalSpy queries(&f.app, &App::queryRequested);
        emit f.catalog->pageActionRequested("account-feed");
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.first().last().value<Query>().type, QueryType::Feed);
        auto *bar = f.window->findChild<QWidget *>("discoveryBar");
        QVERIFY(bar && bar->isVisible());
        auto *rss = bar->findChild<QPushButton *>("discoveryChoice-3");
        QVERIFY(rss && rss->accessibleName().contains("RSS"));
        rss->click();
        QCOMPARE(f.stack->currentWidget(), f.views.podcasts);
        QVERIFY(rss->isChecked());
        auto *podcasts = qobject_cast<FakePodcasts *>(f.views.podcasts);
        QVERIFY(podcasts && podcasts->subscriptions);
        auto *channels = bar->findChild<QPushButton *>("discoveryChoice-2");
        QVERIFY(channels && channels->accessibleName() == "Channels");
        channels->click();
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        QVERIFY(channels->isChecked());
        emit f.app.windowRequested("back");
        QCOMPARE(f.stack->currentWidget(), f.views.podcasts);
        QVERIFY(bar->isVisible() && rss->isChecked());
        f.app.navigate(Page::Podcasts);
        QVERIFY(!podcasts->subscriptions && !bar->isVisible());
        QApplication::processEvents();
        QCOMPARE(queries.size(), 1);
    }

    void returnFromQueueKeepsWatchContext_data() {
        QTest::addColumn<bool>("details");
        QTest::newRow("mini player") << false;
        QTest::newRow("video details") << true;
    }

    void returnFromQueueKeepsWatchContext() {
        QFETCH(bool, details);
        Fixture f;
        f.window->resize(640, 430);
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy cancellations(&f.app, &App::cancelRequested);
        f.watch("queue000001");
        QTRY_COMPARE(queries.size(), 1);
        auto *scroll = f.window->findChild<QScrollArea *>("watchScroll");
        QVERIFY(scroll);
        auto *bar = scroll->verticalScrollBar();
        auto *flow = f.window->findChild<QScrollArea *>("flowWatch");
        QVERIFY(flow);
        QTRY_VERIFY(bar->maximum() > 0);
        QTRY_COMPARE(flow->verticalScrollBar()->maximum(), 0);
        bar->setValue(bar->maximum());
        const auto position = bar->value();
        emit f.app.windowRequested("queue");
        QTRY_VERIFY(f.views.queue->isVisible() && !scroll->isVisible());
        if (details)
            f.app.navigate(Page::Details, f.app.state().item);
        else
            f.app.navigate(Page::Player);
        QTRY_VERIFY(!f.views.queue->isVisible() && scroll->isVisible());
        QVERIFY(!cancellations.contains({queries.first().first()}));
        QCOMPARE(queries.size(), 1);
        QCOMPARE(bar->value(), position);
    }

    void videoSelectionPlaysOnceAndKeepsWatchContext_data() {
        QTest::addColumn<bool>("late");
        QTest::addColumn<bool>("rtl");
        QTest::newRow("with playback") << false << false;
        QTest::newRow("after playback starts") << true << false;
        QTest::newRow("RTL with playback") << false << true;
        QTest::newRow("RTL after playback starts") << true << true;
    }

    void videoSelectionPlaysOnceAndKeepsWatchContext() {
        QFETCH(bool, late);
        QFETCH(bool, rtl);
        Fixture f;
        f.window->setLayoutDirection(rtl ? Qt::RightToLeft : Qt::LeftToRight);
        f.window->resize(1280, 800);
        QSignalSpy resolves(&f.app, &App::resolveRequested);
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy cancelled(&f.app, &App::cancelRequested);
        auto item = video("watch000001");
        item.instanceId = "fixture";
        auto *details = f.window->findChild<Details *>();
        QVERIFY(details);
        emit f.catalog->activated(item);
        QCOMPARE(f.app.state().status, PlaybackStatus::Loading);
        QCOMPARE(f.stack->currentWidget(), f.views.player);
        QVERIFY(details->isVisible() && f.views.player->isVisible());
        QVERIFY(details->findChild<QScrollArea *>("flowWatch")->isVisible());
        QVERIFY(details->relatedPane()->isHidden());
        QTRY_COMPARE(resolves.size(), 1);
        QCOMPARE(resolves.first().at(1).value<MediaItem>().id, item.id);
        QVERIFY(!resolves.first().at(2).toBool());
        QVERIFY(queries.isEmpty());

        auto related = video("watch000002");
        related.instanceId = item.instanceId;
        Source source;
        source.item = item;
        source.item.description = "Flow watch description";
        source.instanceId = item.instanceId;
        source.url = QUrl("https://fixture.invalid/stream");
        source.lease = std::make_shared<int>(0);
        if (!late)
            source.extra["recommendations"] = QJsonArray{related.toJson()};
        emit f.app.resolved(resolves.first().first().toULongLong(), source);
        auto state = f.app.state();
        state.hasVideo = state.seekable = true;
        state.status = PlaybackStatus::Playing;
        state.durationMs = 90'000;
        f.app.updateState(state);
        QTRY_VERIFY(details->isVisible() && f.views.player->isVisible());
        QTRY_COMPARE(queries.size(), 1);
        const auto query = queries.first().last().value<Query>();
        QCOMPARE(query.type, QueryType::Comments);
        QCOMPARE(query.id, item.id);
        QCOMPARE(query.instanceId, item.instanceId);
        if (late) {
            QVERIFY(details->relatedPane()->isHidden());
            f.app.supplyRelated(f.app.source(), {related});
            QCOMPARE(f.app.source().extra.value("recommendations").toArray().size(), 1);
            QVERIFY(!cancelled.contains({queries.first().first()}));
        }
        auto *recommendations = details->relatedPane();
        QTRY_VERIFY(recommendations->isVisible() && !details->isAncestorOf(recommendations));
        QTRY_VERIFY(recommendations->mapTo(f.window.get(), QPoint()).y() >=
                    f.views.player->mapTo(f.window.get(), QPoint()).y() + f.views.player->height());
        QCOMPARE(f.views.player->width(), f.window->width());
        f.app.navigate(Page::Details, item);
        QVERIFY(f.views.player->isVisible() && details->isVisible());
        const auto playerOrigin = f.views.player->mapTo(f.window.get(), QPoint());
        QVERIFY(details->mapTo(f.window.get(), QPoint()).y() >= playerOrigin.y() + f.views.player->height());
        for (auto *tab : details->findChildren<QTabWidget *>())
            QVERIFY(!tab->isVisible());
        auto *pane = details->relatedPane();
        QTRY_VERIFY(pane->isVisible() && !details->isAncestorOf(pane));
        QTRY_VERIFY(qAbs(pane->width() - f.window->width() * 0.29) < 2);
        const int paneX = pane->mapTo(f.window.get(), QPoint()).x();
        QVERIFY(rtl ? paneX + pane->width() <= playerOrigin.x() : paneX >= playerOrigin.x() + f.views.player->width());
        auto *results = pane->findChild<QListView *>("catalogResults");
        QVERIFY(results);
        QCOMPARE(results->model()->rowCount(), 1);
        QCOMPARE(results->model()->index(0, 0).data().toString(), related.title);
        auto *split = f.window->findChild<QSplitter *>("watchColumns");
        auto *collapse = f.window->findChild<QToolButton *>("toggleRelated");
        QVERIFY(split && collapse);
        QTRY_VERIFY(collapse->isVisible());
        auto *grip = split->handle(1);
        const QPoint dragStart(grip->width() / 2, grip->height() / 3);
        const auto origin = grip->mapToGlobal(dragStart);
        const int initialWidth = pane->width();
        QTest::mousePress(grip, Qt::LeftButton, Qt::NoModifier, dragStart);
        for (const int distance : {2, 80}) {
            const auto target = origin + QPoint(rtl ? distance : -distance, 0);
            QTest::mouseMove(grip, grip->mapFromGlobal(target));
            QCOMPARE(pane->width(), initialWidth + distance);
        }
        QTest::mouseRelease(grip, Qt::LeftButton, Qt::NoModifier, dragStart);
        QTRY_VERIFY(pane->width() > 360);
        const auto dragged = pane->width();
        collapse->click();
        QTRY_COMPARE(split->sizes().last(), 0);
        QVERIFY(collapse->isVisible() && f.views.player->isVisible());
        collapse->click();
        QTRY_COMPARE(pane->width(), dragged);
        f.window->resize(640, 430);
        QTRY_VERIFY(details->isAncestorOf(pane) && pane->isVisible());
        QCOMPARE(f.window->size(), QSize(640, 430));
        QVERIFY(f.views.player->height() > 0);
        QVERIFY(details->height() >= 4 * details->fontMetrics().lineSpacing());
        f.window->resize(1280, 800);
        QTRY_VERIFY(pane->isVisible() && !details->isAncestorOf(pane));
        QTRY_COMPARE(pane->width(), dragged);
        QCOMPARE(resolves.size(), 1);
        QCOMPARE(queries.size(), 1);
        emit f.app.windowRequested("back");
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        QVERIFY(!details->isVisible());
        QVERIFY(f.views.transport->isVisible());
        QVERIFY(cancelled.contains({queries.first().first()}));
        f.app.navigate(Page::Player);
        QTRY_VERIFY(details->isVisible());
        QCOMPARE(f.app.state().item.id, item.id);
        QCOMPARE(resolves.size(), 1);
        QTRY_COMPARE(queries.size(), 2);
        QCOMPARE(queries.last().last().value<Query>().id, item.id);

        emit details->activated(related);
        QTRY_COMPARE(resolves.size(), 2);
        QCOMPARE(f.app.state().item.id, related.id);
        QVERIFY(details->isVisible() && pane->isHidden());
        QCOMPARE(queries.size(), 2);
        emit f.app.windowRequested("back");
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        source.item = related;
        emit f.app.resolved(resolves.last().first().toULongLong(), source);
        QApplication::processEvents();
        QVERIFY(!details->isVisible());
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        QCOMPARE(resolves.size(), 2);
    }

    void queueTransitionToMusicRetiresVideoDetails() {
        Fixture f;
        const auto first = video("watch000003");
        auto song = video("music000001");
        song.kind = Kind::Song;
        QSignalSpy resolves(&f.app, &App::resolveRequested);
        f.app.playQueue({first, song});
        QTRY_COMPARE(resolves.size(), 1);
        Source source;
        source.item = first;
        source.url = QUrl("https://fixture.invalid/stream");
        emit f.app.resolved(resolves.first().first().toULongLong(), source);
        auto *details = f.window->findChild<Details *>();
        QTRY_VERIFY(details && details->isVisible());
        f.app.next();
        QTRY_COMPARE(resolves.size(), 2);
        QCOMPARE(f.app.state().item.id, song.id);
        QVERIFY(!details->isVisible());
        QVERIFY(f.views.player->isVisible());
        emit f.app.windowRequested("back");
        QCOMPARE(f.stack->currentWidget(), f.catalog);
    }

    void retiredAccountDoesNotReopenWatchComments() {
        Fixture f;
        f.store.setInstances({instance()});
        f.app.navigate(Page::Downloads);
        QSignalSpy resolves(&f.app, &App::resolveRequested);
        QSignalSpy queries(&f.app, &App::queryRequested);
        Source source;
        source.item = video("watch000004");
        source.item.isPublic = false;
        source.item.extra["authenticated"] = true;
        source.item.instanceId = "fixture";
        source.url = QUrl("https://fixture.invalid/stream");
        f.app.play(source.item);
        QTRY_COMPARE(resolves.size(), 1);
        emit f.app.resolved(resolves.first().first().toULongLong(), source);
        auto state = f.app.state();
        state.status = PlaybackStatus::Playing;
        f.app.updateState(state);
        auto *details = f.window->findChild<Details *>();
        QTRY_VERIFY(details && details->isVisible());
        QTRY_COMPARE(queries.size(), 1);
        emit f.app.windowRequested("back");
        emit f.app.accountSessionChanged("fixture", false);
        f.app.navigate(Page::Player);
        QApplication::processEvents();
        QVERIFY(f.views.player->isVisible());
        QVERIFY(!details->isVisible());
        QCOMPARE(queries.size(), 1);

        QSignalSpy plays(&f.app, &App::playRequested);
        f.app.play(source.item);
        QTRY_COMPARE(resolves.size(), 2);
        emit f.app.accountSessionChanged("fixture", true);
        emit f.app.resolved(resolves.last().first().toULongLong(), source);
        f.app.navigate(Page::Player);
        QApplication::processEvents();
        QVERIFY(plays.isEmpty());
        QVERIFY(!details->isVisible());
        QCOMPARE(queries.size(), 1);
    }

    void statusMessagesDoNotMovePageControls() {
        Fixture f;
        f.window->resize(640, 480);
        f.app.navigate(Page::Playlists);
        auto *notice = f.window->findChild<QLabel *>("notice");
        QVERIFY(notice && !notice->isVisible());
        QVERIFY(!notice->parentWidget()->isVisible());
        QApplication::processEvents();
        const auto before = f.stack->geometry();
        f.app.notice("Saved to a playlist with a name that wraps on a narrow desktop window.");
        QTRY_VERIFY(notice->isVisible());
        QApplication::processEvents();
        QCOMPARE(f.stack->geometry(), before);
        QVERIFY(notice->size().isValid() && !notice->size().isEmpty());
        QVERIFY(notice->parentWidget()->testAttribute(Qt::WA_TransparentForMouseEvents));
        auto *dismiss = f.window->findChild<QToolButton *>("dismissNotice");
        QVERIFY(dismiss && dismiss->isVisible());
        QCOMPARE(f.window->childAt(dismiss->mapTo(f.window.get(), dismiss->rect().center())), dismiss);
        QTest::mouseClick(dismiss, Qt::LeftButton);
        QVERIFY(!notice->isVisible() && !dismiss->isVisible());
        QCOMPARE(f.stack->geometry(), before);
        f.app.notice("Generated confirmation message");
        QApplication::processEvents();
        QVERIFY(notice->height() >= notice->heightForWidth(notice->width()));
        QVERIFY(notice->parentWidget()->height() < f.stack->height());
        QCOMPARE(f.stack->geometry(), before);
        f.app.notice({});
        QTRY_VERIFY(!notice->isVisible());
        QVERIFY(!dismiss->isVisible());
        QVERIFY(!notice->parentWidget()->isVisible());
        QCOMPARE(f.stack->geometry(), before);
    }

    void startupPresetsOpenDraftsOnlyOnEmptyHome() {
        QTemporaryDir directory;
        Store store(directory.path());
        App app(store);
        QSignalSpy requests(&app, &App::windowRequested);
        QSignalSpy custom(&app, &App::accountsRequested);
        QSignalSpy queries(&app, &App::queryRequested);
        QSignalSpy images(&app, &App::imageRequested);
        QSignalSpy resolves(&app, &App::resolveRequested);
        QSignalSpy saved(&store, &Store::instancesChanged);
        Views views{new QWidget, new QWidget, new QWidget, new FakeLibrary, new QWidget, new FakePodcasts};
        std::unique_ptr<QMainWindow> window(createWindow(app, views));
        window->resize(700, 430);
        window->show();
        QApplication::processEvents();
        QCOMPARE(window->size(), QSize(700, 430));
        auto *stack = window->findChild<QStackedWidget *>("pages");
        QVERIFY(stack);
        auto *catalog = qobject_cast<Catalog *>(stack->currentWidget());
        QVERIFY(catalog);
        auto visiblePresets = [catalog] {
            QStringList names;
            for (auto *button : catalog->findChildren<QPushButton *>())
                if (button->isVisible() && button->objectName().startsWith("instancePreset-"))
                    names << button->text();
            names.sort();
            return names;
        };
        QCOMPARE(visiblePresets(), QStringList({"Choco", "NerdVPN"}));
        QCOMPARE(instancePresets().size(), 2);
        QVERIFY(requests.isEmpty() && custom.isEmpty());
        for (const auto &preset : instancePresets()) {
            auto *button = catalog->findChild<QPushButton *>("instancePreset-" + preset.key);
            QVERIFY(button && button->isVisible() && button->isEnabled());
            QCOMPARE(button->text(), preset.name);
            QVERIFY(button->visibleRegion().contains(button->rect()));
            QTest::mouseClick(button, Qt::LeftButton);
            QCOMPARE(requests.size(), 1);
            QCOMPARE(requests.takeFirst().first().toString(), "add-instance:" + preset.key);
            QVERIFY(custom.isEmpty());
        }
        emit catalog->pageActionRequested("add-instance:unknown");
        QVERIFY(requests.isEmpty());
        for (const auto &label : {"Connect an instance", "Browse local music"}) {
            QPushButton *choice = nullptr;
            for (auto *button : catalog->findChildren<QPushButton *>())
                if (button->isVisible() && button->text() == label)
                    choice = button;
            QVERIFY(choice && choice->isEnabled());
            QVERIFY(choice->visibleRegion().contains(choice->rect()));
            QTest::mouseClick(choice, Qt::LeftButton);
        }
        QCOMPARE(custom.size(), 1);
        QCOMPARE(stack->currentWidget(), views.localMusic);
        app.navigate(Page::Music);
        QVERIFY(visiblePresets().isEmpty());
        emit catalog->pageActionRequested("add-instance:" + instancePresets().first().key);
        QVERIFY(requests.isEmpty());
        app.navigate(Page::Home);
        QCOMPARE(visiblePresets(), QStringList({"Choco", "NerdVPN"}));
        QApplication::processEvents();
        QVERIFY(requests.isEmpty() && saved.isEmpty() && store.instances().isEmpty());
        QVERIFY(queries.isEmpty() && images.isEmpty() && resolves.isEmpty());

        store.setInstances({instance()});
        QTRY_COMPARE(queries.size(), 1);
        QVERIFY(visiblePresets().isEmpty());
        Result failure;
        failure.error = "Fixture unavailable";
        emit app.queryFinished(queries.first().first().toULongLong(), failure);
        QVERIFY(visiblePresets().isEmpty());
        emit catalog->pageActionRequested("add-instance:" + instancePresets().first().key);
        QVERIFY(requests.isEmpty());
    }

    void initialFrameFitsDesktop() {
        Fixture f;
        const QSize available = f.window->screen()->availableGeometry().size();
        const auto frame = f.window->frameGeometry().size();
        const auto margins = frame - f.window->size();
        const auto required = f.window->minimumSize() + margins;
        QVERIFY(frame.width() <= qMax(available.width(), required.width()));
        QVERIFY(frame.height() <= qMax(available.height(), required.height()));
    }

    void profileEvidenceTracksOnlyExplicitActions() {
        Fixture f;
        const auto records = [&](const QString &key) { return f.store.setting("ranking/" + key).toMap(); };
        f.submit("nature");
        QVERIFY(records("musicSearches").isEmpty());
        f.submit("piano", true);
        QCOMPARE(records("musicSearches").size(), 1);
        auto song = video("music-track");
        song.kind = Kind::Song;
        emit f.catalog->actionRequested("favorite", song);
        QVERIFY(records("musicSaves").contains(song.id));
        const auto saved = records("musicSaves");
        emit f.catalog->actionRequested("favorite", song);
        QCOMPARE(records("musicSaves"), saved);
        auto saveToPlaylist = [&f](const MediaItem &track) {
            QTimer::singleShot(0, f.window.get(), [] {
                if (auto *dialog = qobject_cast<QInputDialog *>(QApplication::activeModalWidget())) {
                    dialog->setTextValue("Road trip");
                    dialog->accept();
                }
            });
            emit f.catalog->actionRequested("playlist", track);
        };
        saveToPlaylist(song);
        QVERIFY(records("musicPlaylists").contains(song.id));
        const auto target = f.store.items("playlists").value(0);
        QCOMPARE(target.id, "playlist:Road trip");
        f.store.setSetting(preferences::excluded, QStringList{preferences::playlistKey(recommendationPlaylistId(target))});
        auto excluded = song;
        excluded.id = "excluded001";
        saveToPlaylist(excluded);
        QVERIFY(f.store.contains(target.id, excluded));
        QVERIFY(!records("musicPlaylists").contains(excluded.id));
        emit f.catalog->actionRequested("hide", song);
        QVERIFY(records("musicFeedback").contains(song.id));
        f.store.setSetting("incognito", true);
        const auto initial = records("musicSearches");
        f.submit("private", true);
        QCOMPARE(records("musicSearches"), initial);
        song.id = "new-track";
        emit f.catalog->actionRequested("later", song);
        QVERIFY(!records("musicSaves").contains(song.id));
    }

    void stableTitleAndMenuSurviveSidebarChanges() {
        Fixture f;
        auto *sidebar = f.window->findChild<Sidebar *>();
        auto *brand = f.window->findChild<QWidget *>("headerBrand");
        auto *hide = f.window->findChild<QToolButton *>("toggleSidebar");
        auto *show = f.window->findChild<QToolButton *>("headerToggleSidebar");
        QVERIFY(sidebar && brand && hide && show);
        QCOMPARE(f.window->windowTitle(), QStringLiteral("Videre"));
        QVERIFY(!f.window->findChild<QLabel *>("betaBadge"));
        for (int width : {1280, 640, 1280}) {
            f.window->resize(width, 480);
            for (const bool hidden : {false, true}) {
                QCOMPARE(sidebar->isVisible(), !hidden);
                QCOMPARE(brand->isVisible(), hidden);
                auto *toggle = hidden ? show : hide;
                QTRY_VERIFY(toggle->isVisible() && toggle->width() >= toggle->minimumSizeHint().width());
                QTRY_COMPARE(toggle->visibleRegion().boundingRect(), toggle->rect());
                QVERIFY(toggle->mapTo(f.window.get(), toggle->rect().bottomLeft()).y()
                        < f.stack->mapTo(f.window.get(), QPoint()).y());
                QTest::mouseClick(toggle, Qt::LeftButton);
            }
        }
    }

    void brandReturnsToTheActiveHome_data() {
        QTest::addColumn<bool>("music");
        QTest::newRow("video") << false;
        QTest::newRow("music over video playback") << true;
    }

    void brandReturnsToTheActiveHome() {
        QFETCH(bool, music);
        Fixture f;
        f.window->resize(1280, 800);
        f.store.setSetting("sidebarHidden", true);
        f.watch("brand000001");
        if (music)
            f.submit("quartet", true);

        auto *brand = f.window->findChild<QWidget *>("headerBrand");
        auto *home = f.window->findChild<QAbstractButton *>(music ? "musicNav-home" : "nav-home");
        QVERIFY(brand && brand->isVisible() && home && !home->isChecked());
        QTest::mouseClick(brand, Qt::LeftButton);
        QVERIFY(home->isChecked());
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        QVERIFY(f.field->text().isEmpty());
        QCOMPARE(f.app.state().status, PlaybackStatus::Playing);
        QCOMPARE(f.app.state().item.id, "brand000001");
        emit f.app.windowRequested("back");
        if (music)
            QCOMPARE(f.field->text(), "quartet");
        else
            QCOMPARE(f.stack->currentWidget(), f.views.player);
    }

    void adaptiveShellAndModuleOwnership() {
        Fixture f;
        QPointer<QWidget> player(f.views.player);
        QPointer<QWidget> queue(f.views.queue);
        QPointer<QWidget> transport(f.views.transport);
        auto *sidebar = f.window->findChild<Sidebar *>();
        QVERIFY(sidebar && f.stack && f.catalog && f.field);
        QVERIFY(!f.views.transport->isVisible());
        QVERIFY(!f.views.queue->isVisible());
        for (const QSize size : {QSize(1366, 768), QSize(640, 480), QSize(1920, 1080)}) {
            f.window->resize(size);
            QTRY_COMPARE(f.window->size(), size);
            QVERIFY(sidebar->isVisible() && sidebar->isCompact());
            QVERIFY(f.field->width() > 100);
            auto *home = sidebar->findChild<QToolButton *>("nav-home");
            QVERIFY(home && home->text().isEmpty() && !home->accessibleName().isEmpty());
            auto *hide = sidebar->findChild<QToolButton *>("toggleSidebar");
            auto *show = f.window->findChild<QToolButton *>("headerToggleSidebar");
            QVERIFY(hide && show && hide->isVisible() && !show->isVisible());
            hide->click();
            QVERIFY(sidebar->isHidden() && show->isVisible());
            QCOMPARE(f.window->size(), size);
            show->click();
            QVERIFY(sidebar->isVisible() && sidebar->isCompact());
            QCOMPARE(f.window->size(), size);
            f.app.navigate(Page::LocalMusic);
            QCOMPARE(f.stack->currentWidget(), f.views.localMusic);
            auto *library = static_cast<FakeLibrary *>(f.views.localMusic);
            const auto previous = library->refreshes;
            QTest::keyClick(f.window.get(), Qt::Key_F5);
            QCOMPARE(library->refreshes, previous + 1);
            f.app.navigate(Page::Downloads);
            QCOMPARE(f.stack->currentWidget(), f.views.downloads);
            f.app.navigate(Page::Podcasts);
            QCOMPARE(f.stack->currentWidget(), f.views.podcasts);
            emit f.app.windowRequested("queue");
            QVERIFY(f.views.queue->isVisible());
            QCOMPARE(f.stack->isVisible(), size.width() > 640);
            emit f.app.windowRequested("back");
            QVERIFY(!f.views.queue->isVisible());
            QVERIFY(f.stack->isVisible());
            f.app.navigate(Page::Home);
        }
        f.window.reset();
        QVERIFY(!player && !queue && !transport);
    }

    void queueFocusBackAndCompactPlayer() {
        Fixture f;
        auto *back = f.window->findChild<QToolButton *>("back");
        QVERIFY(back && !back->isEnabled());
        auto *list = new QLineEdit(f.views.queue);
        f.views.queue->setFocusProxy(list);
        emit f.app.windowRequested("queue");
        QVERIFY(back->isEnabled());
        QTRY_VERIFY(list->hasFocus());
        back->click();
        QVERIFY(!f.views.queue->isVisible());
        QVERIFY(!back->isEnabled());

        PlayerState state;
        state.item = video("playing");
        state.status = PlaybackStatus::Playing;
        f.app.updateState(state);
        f.app.navigate(Page::Player);
        f.window->resize(640, 480);
        emit f.app.windowRequested("queue");
        QVERIFY(!f.views.player->isVisible());
        QVERIFY(f.views.transport->isVisible());
        f.window->resize(1366, 768);
        QTRY_VERIFY(f.views.player->isVisible());
        QVERIFY(!f.views.transport->isVisible());
        f.window->resize(640, 480);
        QTRY_VERIFY(f.views.transport->isVisible());
        emit f.app.windowRequested("queue");
        QVERIFY(f.views.player->isVisible());
        QVERIFY(!f.views.transport->isVisible());
    }

    void suggestedTopicSearchRequiresExplicitAction() {
        Fixture f;
        f.store.setSetting("interests", QStringList{"Algebra"});
        QSignalSpy queries(&f.app, &App::queryRequested);
        f.store.setInstances({instance()});
        QTRY_COMPARE(queries.size(), 1);
        QVERIFY(qvariant_cast<Query>(queries.takeFirst().last()).type != QueryType::Search);
        auto *topic = f.window->findChild<QPushButton *>("discoveryChoice-0");
        QVERIFY(topic && topic->isVisible());
        const auto title = topic->text();
        topic->click();
        QTRY_COMPARE(queries.size(), 1);
        const auto query = qvariant_cast<Query>(queries.takeFirst().last());
        QCOMPARE(query.type, QueryType::Search);
        QCOMPARE(query.text, title);
        emit f.app.windowRequested("back");
        auto *bar = f.window->findChild<QWidget *>("discoveryBar");
        QVERIFY(bar && bar->isVisible());
        f.store.setSetting("incognito", true);
        QVERIFY(!bar->isVisible());
        QVERIFY(!bar->findChild<QPushButton *>("discoveryChoice-0"));
    }

    void reselectingLibraryKeepsOneHistoryEntry() {
        Fixture f;
        QVERIFY(QTest::qWaitForWindowActive(f.window.get()));
        auto *header = f.window->findChild<Header *>();
        auto *back = f.window->findChild<QToolButton *>("back");
        QVERIFY(header && back && !header->isMusic() && !back->isEnabled());
        QTest::keyClick(f.window.get(), Qt::Key_5, Qt::ControlModifier);
        QCOMPARE(f.stack->currentWidget(), f.views.localMusic);
        QVERIFY(header->isMusic());
        QTest::keyClick(f.window.get(), Qt::Key_3, Qt::ControlModifier);
        QCOMPARE(f.stack->currentWidget(), f.views.localMusic);
        QTest::keyClick(f.window.get(), Qt::Key_Left, Qt::AltModifier);
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        QVERIFY(!header->isMusic() && !back->isEnabled());
        QTest::keyClick(f.window.get(), Qt::Key_Right, Qt::AltModifier);
        QCOMPARE(f.stack->currentWidget(), f.views.localMusic);
        QVERIFY(header->isMusic());
    }

    void startupSidebarAndShortcutsFollowEachProfile() {
        QTemporaryDir profile;
        Store store(profile.path());
        store.setInstances({instance()});
        store.setSetting("startupPage", "library");
        store.setSetting("sidebarOrder", QStringList{"downloads", "library"});
        store.setSetting("hiddenSidebarItems", QStringList{"home"});
        store.setSetting("compactSidebar", true);
        App app(store);
        QSignalSpy queries(&app, &App::queryRequested);
        Views views;
        views.localMusic = new FakeLibrary;
        views.downloads = new QWidget;
        std::unique_ptr<QMainWindow> window{createWindow(app, views)};
        auto *stack = window->findChild<QStackedWidget *>("pages");
        auto *sidebar = window->findChild<Sidebar *>();
        auto *home = window->findChild<QToolButton *>("nav-home");
        QVERIFY(stack && sidebar && home);
        window->resize(1200, 700);
        window->show();
        window->activateWindow();
        QTRY_VERIFY(window->isActiveWindow());
        QVERIFY(sidebar->isCompact());
        QVERIFY(!home->isVisible());
        QCOMPARE(stack->currentWidget(), views.localMusic);
        QTest::keyClick(window.get(), Qt::Key_1, Qt::ControlModifier);
        QCOMPARE(stack->currentWidget(), views.downloads);
        QTest::keyClick(window.get(), Qt::Key_2, Qt::ControlModifier);
        QCOMPARE(stack->currentWidget(), views.localMusic);
        store.setSetting("compactSidebar", false);
        QVERIFY(sidebar->isCompact());
        auto *hide = sidebar->findChild<QToolButton *>("toggleSidebar");
        auto *show = window->findChild<QToolButton *>("headerToggleSidebar");
        QVERIFY(hide && show);
        hide->click();
        QVERIFY(sidebar->isHidden() && show->isVisible());
        QVERIFY(store.setting("sidebarHidden").toBool());
        QVERIFY(!store.setting("compactSidebar").toBool());
        QTest::keyClick(window.get(), Qt::Key_1, Qt::ControlModifier);
        QCOMPARE(stack->currentWidget(), views.downloads);
        QVERIFY(sidebar->isHidden());
        const auto original = store.profileId();
        QVERIFY(store.switchProfile(store.addProfile("Another profile")));
        QVERIFY(home->isVisible() && home->isChecked());
        QVERIFY(store.switchProfile(original));
        QCOMPARE(stack->currentWidget(), views.localMusic);
        QVERIFY(sidebar->isHidden() && show->isVisible());
        show->click();
        QVERIFY(sidebar->isVisible() && sidebar->isCompact());
        QVERIFY(!home->isVisible());
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
    }

    void responsiveSidebarSettlesBeforeFirstPaint() {
        Fixture f;
        auto *sidebar = f.window->findChild<Sidebar *>();
        auto *header = f.window->findChild<Header *>();
        auto *toggle = f.window->findChild<QAbstractButton *>("toggleSidebar");
        auto *show = f.window->findChild<QAbstractButton *>("headerToggleSidebar");
        QVERIFY(sidebar && header && toggle && show);
        auto *routes = sidebar->findChild<QScrollArea *>("sidebarScroll");
        QVERIFY(routes);
        f.window->resize(906, 620);
        QApplication::processEvents();
        const auto compactTop = routes->y();
        const auto compactToggle = toggle->geometry();
        for (const auto &size : {QSize(1280, 800), QSize(906, 620)}) {
            f.window->resize(size);
            QCOMPARE(header->x(), header->isRightToLeft() ? 0 : sidebar->width());
            QCOMPARE(header->width() + sidebar->width(), f.window->width());
            QVERIFY(sidebar->isCompact());
            QCOMPARE(routes->y(), compactTop);
            QCOMPARE(toggle->geometry(), compactToggle);
            toggle->click();
            QCOMPARE(header->width(), f.window->width());
            QVERIFY(show->isVisible());
            show->click();
            QCOMPARE(header->width() + sidebar->width(), f.window->width());
            QCOMPARE(toggle->geometry(), compactToggle);
            QApplication::processEvents();
        }
        emit f.app.windowRequested("queue");
        QVERIFY(f.views.queue->isVisible() && !f.stack->isVisible());
        toggle->click();
        QVERIFY(f.views.queue->isVisible() && f.stack->isVisible());
        show->click();
        QVERIFY(f.views.queue->isVisible() && !f.stack->isVisible());
    }

    void genreResultsFollowRegionAndPrivacyOnBack() {
        Fixture f;
        f.store.setInstances({instance()});
        f.app.navigate(Page::Music);
        auto *bar = f.window->findChild<QWidget *>("musicBar");
        QVERIFY(bar && bar->isVisible());
        auto *explore = f.window->findChild<QAbstractButton *>("musicNav-explore");
        QVERIFY(explore);
        QSignalSpy queries(&f.app, &App::queryRequested);
        explore->click();
        QTRY_COMPARE(queries.size(), 1);
        const auto request = queries.takeFirst();
        const auto genre = request.last().value<Query>().text;
        Result page;
        auto song = video("popular0001");
        song.kind = Kind::Song;
        page.items = {song};
        emit f.app.queryFinished(request.first().toULongLong(), page);
        f.app.navigate(Page::Settings);
        f.store.setSetting("country", "CA");
        emit f.app.windowRequested("back");
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.first().last().value<Query>().text, genre);
        emit f.app.queryFinished(queries.takeFirst().first().toULongLong(), page);
        f.app.navigate(Page::Settings);
        f.store.setSetting("incognito", true);
        emit f.app.windowRequested("back");
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.first().last().value<Query>().type, QueryType::MusicHome);
        QVERIFY(queries.first().last().value<Query>().text.isEmpty());
        QVERIFY(!bar->isVisible());
    }

    void customizeHomeSubscriptionsWithoutAutomaticQueries() {
        Fixture f;
        f.store.setInstances({instance()});
        auto channel = video("UC" + QString(22, 'B'));
        channel.kind = Kind::Channel;
        channel.title = "Space & science";
        channel.author.clear();
        channel.authorId.clear();
        f.store.save("subscriptions", channel);
        auto *customize = f.window->findChild<QPushButton *>("customizeHome");
        QVERIFY(customize && customize->isVisible());
        auto *bar = f.window->findChild<QWidget *>("discoveryBar");
        QVERIFY(bar);
        const auto choice = [bar](const QString &title) -> QPushButton * {
            for (auto *button : bar->findChildren<QPushButton *>())
                if (!button->objectName().isEmpty() && button->accessibleName() == title)
                    return button;
            return nullptr;
        };
        QVERIFY(choice(channel.title) && choice("Subscriptions"));
        auto untitled = channel;
        untitled.id = "UC" + QString(22, 'C');
        untitled.title.clear();
        f.store.save("subscriptions", untitled);
        QVERIFY(choice(untitled.id));
        f.store.remove("subscriptions", untitled);
        QSignalSpy queries(&f.app, &App::queryRequested);
        customize->click();
        auto *list = f.window->findChild<QListWidget *>("layoutChoices");
        QVERIFY(list && list->isVisible());
        const auto rows = list->findItems("Subscriptions", Qt::MatchExactly);
        QCOMPARE(rows.size(), 1);
        QCOMPARE(rows.first()->checkState(), Qt::Checked);
        rows.first()->setCheckState(Qt::Unchecked);
        qobject_cast<QDialog *>(list->window())->accept();
        QVERIFY(!choice(channel.title) && !choice("Subscriptions"));
        f.store.setSetting("homeSections", QStringList{"subscriptions", "offline"});
        QCOMPARE(bar->findChild<QPushButton *>("discoveryChoice-0")->text(), "Subscriptions");
        f.store.save("blockedChannels", channel);
        QVERIFY(!choice(channel.title));
        f.store.clear("blockedChannels");
        QVERIFY(choice(channel.title));
        QVERIFY(queries.isEmpty());
        choice(channel.title)->click();
        QVERIFY(!customize->isVisible());
        QTRY_VERIFY(!queries.isEmpty());
        QCOMPARE(queries.first().last().value<Query>().id, channel.id);
        emit f.app.windowRequested("back");
        f.store.setSetting("incognito", true);
        QVERIFY(!customize->isVisible() && !bar->isVisible());
        QVERIFY(!choice(channel.title));
    }

    void modeSwitchPreservesPlaybackSearchAndHistory() {
        Fixture f;
        f.store.setInstances({instance()});
        f.watch("mode0000001");
        auto *header = f.window->findChild<Header *>();
        auto *videoMode = f.window->findChild<QAbstractButton *>("modeVideo");
        auto *musicMode = f.window->findChild<QAbstractButton *>("modeMusic");
        QVERIFY(header && musicMode && videoMode && videoMode->isChecked());
        QApplication::processEvents();
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy resolves(&f.app, &App::resolveRequested);
        musicMode->click();
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.takeFirst().last().value<Query>().type, QueryType::MusicHome);
        auto *home = f.window->findChild<QAbstractButton *>("musicNav-home");
        QVERIFY(home && home->isVisible() && home->isChecked());
        QVERIFY(header->isMusic() && musicMode->isChecked() && !videoMode->isChecked());
        QVERIFY(f.views.transport->isVisible());
        QSignalSpy cancelled(&f.app, &App::cancelRequested);
        musicMode->click();
        emit f.app.windowRequested("queue");
        QVERIFY(f.views.queue->isVisible());
        home->click();
        QApplication::processEvents();
        QVERIFY(home->isChecked() && !f.views.queue->isVisible());
        QVERIFY(queries.isEmpty() && cancelled.isEmpty());
        f.field->setText("quartet");
        QTest::keyClick(f.field, Qt::Key_Return);
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.takeFirst().last().value<Query>().type, QueryType::MusicSearch);
        QVERIFY(musicMode->isChecked() && home->isVisible());
        videoMode->click();
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.takeFirst().last().value<Query>().type, QueryType::Popular);
        QVERIFY(videoMode->isChecked() && !header->isMusic() && !home->isVisible());
        QVERIFY(f.field->text().isEmpty());
        emit f.app.windowRequested("back");
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.takeFirst().last().value<Query>().type, QueryType::MusicSearch);
        QVERIFY(musicMode->isChecked() && home->isVisible());
        QCOMPARE(f.field->text(), "quartet");
        auto artist = video("artist");
        artist.kind = Kind::Artist;
        emit f.catalog->activated(artist);
        QVERIFY(musicMode->isChecked() && home->isVisible());
        QCOMPARE(f.app.state().item.id, "mode0000001");
        QCOMPARE(f.app.state().status, PlaybackStatus::Playing);
        QVERIFY(resolves.isEmpty());
    }

    void musicSearchLauncherScopesSuggestionsWithoutSubmitting() {
        Fixture f;
        f.store.setInstances({instance()});
        f.app.navigate(Page::Downloads);
        f.store.setSetting("searchSuggestions", true);
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy cancelled(&f.app, &App::cancelRequested);
        f.submit({}, true);
        auto *home = f.window->findChild<QAbstractButton *>("musicNav-home");
        auto *videoMode = f.window->findChild<QAbstractButton *>("modeVideo");
        QVERIFY(home && home->isVisible() && videoMode && !videoMode->isChecked());
        QTRY_VERIFY(f.field->hasFocus());
        QVERIFY(queries.isEmpty());
        QTest::keyClicks(f.field, "quartet");
        QTRY_COMPARE(queries.size(), 1);
        const auto request = queries.takeFirst();
        const auto query = request.last().value<Query>();
        QCOMPARE(query.type, QueryType::Suggestions);
        QVERIFY(query.options.value("music").toBool());
        videoMode->click();
        QVERIFY(cancelled.contains({request.first()}));
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.first().last().value<Query>().type, QueryType::Popular);
        QVERIFY(videoMode->isChecked() && !home->isVisible());
        QCOMPARE(f.store.count("searchHistory"), 0);
    }

    void privateMusicMenuClearsPersonalShortcuts() {
        Fixture f;
        f.store.save("playlist:Saved", video("privateSong"));
        f.app.navigate(Page::Music);
        auto *home = f.window->findChild<QAbstractButton *>("musicNav-home");
        auto *saved = f.window->findChild<QAbstractButton *>("musicNav-playlist-0");
        auto *repeat = f.window->findChild<QAbstractButton *>("musicNav-onRepeat");
        auto *explore = f.window->findChild<QAbstractButton *>("musicNav-explore");
        QVERIFY(home && saved && repeat && explore && saved->isVisible());
        f.store.setSetting("incognito", true);
        QVERIFY(home->isVisible() && home->isChecked());
        QVERIFY(!saved->isVisible() && saved->accessibleName().isEmpty());
        QVERIFY(!repeat->isVisible());
        QVERIFY(explore->isVisible());
        explore->click();
        QVERIFY(explore->isChecked() && f.window->findChild<QWidget *>("musicBar")->isVisible());
        auto *downloads = f.window->findChild<QAbstractButton *>("nav-downloads");
        QVERIFY(downloads && downloads->isVisible());
        downloads->click();
        QCOMPARE(f.stack->currentWidget(), f.views.downloads);
        QVERIFY(home->isVisible() && f.window->findChild<Header *>()->isMusic());
        f.store.setSetting("incognito", false);
        emit f.app.windowRequested("back");
        QVERIFY(home->isChecked() && saved->isVisible());
        QCOMPARE(f.store.count("searchHistory"), 0);
    }

    void musicChartsStayBesideGenresWhenMoodsOverflow() {
        Fixture f;
        f.window->resize(640, 540);
        f.store.setInstances({instance()});
        f.app.navigate(Page::Music);
        auto *genres = f.window->findChild<QAbstractButton *>("musicGenres");
        auto *charts = f.window->findChild<QAbstractButton *>("musicChartsButton");
        auto *more = f.window->findChild<QPushButton *>("musicMore");
        QVERIFY(genres && charts && more);
        QTRY_VERIFY(more->isVisible());
        QCOMPARE(genres->text(), "Genres");
        QCOMPARE(charts->text(), "Top charts");
        for (auto direction : {Qt::LeftToRight, Qt::RightToLeft}) {
            f.window->setLayoutDirection(direction);
            QApplication::processEvents();
            for (auto *button : {genres, charts}) {
                QVERIFY(button->isVisible());
                QVERIFY(button->width() >= button->sizeHint().width());
                QVERIFY(f.window->rect().contains(button->mapTo(f.window.get(), button->rect().center())));
            }
            QCOMPARE(genres->y(), charts->y());
            QVERIFY(!genres->geometry().intersects(charts->geometry()));
            QCOMPARE(genres->x() < charts->x(), direction == Qt::LeftToRight);
        }
        QSignalSpy commands(&f.app, &App::windowRequested);
        QSignalSpy queries(&f.app, &App::queryRequested);
        QTest::mouseClick(charts, Qt::LeftButton);
        QVERIFY(commands.isEmpty());
        QVERIFY(charts->isChecked() && !genres->isChecked());
        auto *page = f.stack->currentWidget();
        QCOMPARE(page->objectName(), "musicCharts");
        QVERIFY(page->isVisible() && !page->isWindow());
        QVERIFY(!f.window->findChild<QDialog *>("musicCharts"));
        QVERIFY(!more->isVisible());
        QVERIFY(!f.window->findChild<QWidget *>("discoveryBar")->isVisible());
        QTest::mouseClick(charts, Qt::LeftButton);
        QCOMPARE(f.stack->currentWidget(), page);
        QVERIFY(queries.isEmpty());
        QTest::keyClick(f.window.get(), Qt::Key_Left, Qt::AltModifier);
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        QVERIFY(!charts->isChecked() && !genres->isChecked());
        auto *sleep = f.window->findChild<QPushButton *>("musicChoice-1");
        QVERIFY(sleep && sleep->isVisible());
        sleep->click();
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.takeFirst().last().value<Query>().text, "sleep music");
        QTest::keyClick(charts, Qt::Key_Return);
        QVERIFY(commands.isEmpty());
        QVERIFY(charts->isChecked() && !genres->isChecked());
        QCOMPARE(f.stack->currentWidget()->objectName(), "musicCharts");
        QVERIFY(queries.isEmpty());
        genres->click();
        QTRY_COMPARE(queries.size(), 1);
        QVERIFY(genres->isChecked() && !charts->isChecked() && charts->isVisible());
        QVERIFY(!more->isVisible());
        emit f.app.windowRequested("back");
        QVERIFY(!genres->isChecked() && charts->isChecked());
        QCOMPARE(f.stack->currentWidget()->objectName(), "musicCharts");
        emit f.app.windowRequested("back");
        QVERIFY(!genres->isChecked() && !charts->isChecked() && charts->isVisible());
        auto *restored = f.window->findChild<QPushButton *>("musicChoice-1");
        QVERIFY(restored && restored->isChecked());
        QTest::keyClick(f.window.get(), Qt::Key_Right, Qt::AltModifier);
        QVERIFY(charts->isChecked());
        QCOMPARE(f.stack->currentWidget()->objectName(), "musicCharts");
        f.app.navigate(Page::Home);
        QVERIFY(!genres->isVisible() && !charts->isVisible());
        QVERIFY(f.app.queue().isEmpty());
    }

    void musicNavigationBrowsesWithoutStartingPlayback() {
        Fixture f;
        auto song = video("repeat00001");
        song.kind = Kind::Song;
        song.durationMs = 100'000;
        song.extra["playedMs"] = 90'000;
        song.extra["watchedAt"] = QDateTime::currentDateTimeUtc().addSecs(-300).toString(Qt::ISODateWithMs);
        f.store.save("history", song);
        f.store.setInstances({instance()});
        f.app.navigate(Page::Music);
        auto *bar = f.window->findChild<QWidget *>("musicBar");
        QVERIFY(bar && bar->isVisible());
        const auto section = [bar](const QString &title) -> QAbstractButton * {
            for (auto *button : bar->findChildren<QAbstractButton *>())
                if (!button->objectName().isEmpty() && button->accessibleName() == title)
                    return button;
            return nullptr;
        };
        const auto destination = [&](const QString &id) {
            return f.window->findChild<QAbstractButton *>("musicNav-" + id);
        };
        QVERIFY(destination("home") && destination("home")->isChecked());
        QVERIFY(destination("onRepeat") && destination("explore") && destination("library"));
        QVERIFY(section("Genres") && section("Top charts"));
        QVERIFY(!section("Genres")->isChecked() && !section("Top charts")->isChecked());
        QSignalSpy queries(&f.app, &App::queryRequested);
        destination("onRepeat")->click();
        QVERIFY(destination("onRepeat")->isChecked());
        QVERIFY(!bar->isVisible());
        auto *list = f.catalog->findChild<QListView *>("catalogResults");
        QVERIFY(list && list->isVisible());
        QCOMPARE(list->model()->rowCount(), 1);
        QCOMPARE(list->model()->index(0, 0).data().toString(), song.title);
        QVERIFY(f.app.queue().isEmpty() && queries.isEmpty());
        destination("explore")->click();
        QVERIFY(destination("explore")->isChecked());
        QVERIFY(section("Genres") && section("Top charts"));
        QSignalSpy commands(&f.app, &App::windowRequested);
        section("Top charts")->click();
        QVERIFY(commands.isEmpty());
        QVERIFY(section("Top charts")->isChecked() && !section("Genres")->isChecked());
        QVERIFY(destination("explore")->isChecked());
        section("Genres")->click();
        QVERIFY(section("Genres")->isChecked());
        auto *genres = f.window->findChild<QWidget *>("discoveryBar");
        QVERIFY(genres && genres->isVisible());
        auto *second = genres->findChild<QPushButton *>("discoveryChoice-1");
        QVERIFY(second);
        QTRY_COMPARE(queries.size(), 1);
        const auto firstGenre = queries.first().last().value<Query>().text;
        second->click();
        QTRY_COMPARE(queries.size(), 2);
        QVERIFY(queries.last().last().value<Query>().text != firstGenre);
        QVERIFY(second->isChecked());
        emit f.app.windowRequested("back");
        QVERIFY(genres->findChild<QPushButton *>("discoveryChoice-0")->isChecked());
        f.store.setSetting("incognito", true);
        QVERIFY(!bar->isVisible() && (!destination("onRepeat") || !destination("onRepeat")->isVisible()));
        QVERIFY(f.app.queue().isEmpty());
    }

    void musicMoodsBrowseSongsWithoutSavingSearchOrStartingPlayback() {
        Fixture f;
        f.store.setInstances({instance()});
        f.store.setSetting("country", "GB");
        f.app.navigate(Page::Music);
        auto *bar = f.window->findChild<QWidget *>("musicBar");
        QVERIFY(bar && bar->isVisible());
        const auto choice = [bar](int id) {
            return bar->findChild<QPushButton *>("musicChoice-" + QString::number(id));
        };
        QVERIFY(choice(0) && choice(0)->accessibleName() == "Podcasts");
        QVERIFY(choice(1) && choice(1)->accessibleName() == "Sleep");
        QVERIFY(choice(10) && choice(10)->accessibleName() == "Focus");
        QSignalSpy queries(&f.app, &App::queryRequested);
        choice(1)->click();
        QTRY_COMPARE(queries.size(), 1);
        const auto query = queries.takeFirst().last().value<Query>();
        QCOMPARE(query.type, QueryType::MusicSearch);
        QCOMPARE(query.options.value("type").toString(), "songs");
        QCOMPARE(query.options.value("region").toString(), "GB");
        QCOMPARE(query.text, "sleep music");
        QVERIFY(choice(1)->isChecked());
        choice(0)->click();
        QCOMPARE(f.stack->currentWidget(), f.views.podcasts);
        emit f.app.windowRequested("back");
        QVERIFY(choice(1)->isChecked());
        choice(1)->click();
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.first().last().value<Query>().type, QueryType::MusicHome);
        QVERIFY(!choice(1)->isChecked());
        auto *library = f.window->findChild<QAbstractButton *>("musicNav-library");
        QVERIFY(library);
        library->click();
        QCOMPARE(f.stack->currentWidget(), f.views.localMusic);
        QCOMPARE(f.store.count("searchHistory"), 0);
        QVERIFY(f.app.queue().isEmpty());
    }

    void customHomeSectionsWaitForExplicitActivation() {
        Fixture f;
        f.store.setSetting("interests", QStringList{"Algebra"});
        QSignalSpy queries(&f.app, &App::queryRequested);
        f.store.setInstances({instance()});
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.takeFirst().last().value<Query>().type, QueryType::Popular);
        auto *bar = f.window->findChild<QWidget *>("discoveryBar");
        QVERIFY(bar);
        f.store.setSetting("homeSections", QStringList{});
        QVERIFY(!bar->isVisible());
        f.store.setSetting("homeSections", QStringList{"feed", "offline", "feed", "local-feed", "unknown"});
        auto *feed = bar->findChild<QPushButton *>("discoveryChoice-0");
        auto *offline = bar->findChild<QPushButton *>("discoveryChoice-1");
        auto *local = bar->findChild<QPushButton *>("discoveryChoice-2");
        QVERIFY(feed && offline && local);
        QCOMPARE(feed->text(), "Account feed");
        QCOMPARE(offline->text(), "Offline videos");
        QCOMPARE(local->text(), "On-device feed");
        QVERIFY(!bar->findChild<QPushButton *>("discoveryChoice-3"));
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
        feed->click();
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.first().last().value<Query>().type, QueryType::Feed);
    }

    void localFeedRequiresRefreshAfterInstanceOrPrivacyChanges() {
        Fixture f;
        f.app.navigate(Page::Subscriptions);
        f.store.setInstances({instance()});
        auto channel = video("fixtureChannel");
        channel.kind = Kind::Channel;
        f.store.save("subscriptions", channel);
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy cancellations(&f.app, &App::cancelRequested);
        emit f.catalog->pageActionRequested("local-feed:");
        QTRY_COMPARE(queries.size(), 1);
        const auto first = queries.takeFirst();
        QCOMPARE(first.last().value<Query>().instanceId, "fixture");
        f.store.setInstances({{"other", "Other", QUrl("https://second.invalid"), {}}});
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
        QCOMPARE(cancellations.size(), 1);
        QCOMPARE(cancellations.takeFirst().first(), first.first());
        QTest::keyClick(f.window.get(), Qt::Key_F5);
        QTRY_COMPARE(queries.size(), 1);
        const auto next = queries.takeFirst();
        QCOMPARE(next.last().value<Query>().instanceId, "other");
        f.store.setSetting("incognito", true);
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
        QCOMPARE(cancellations.size(), 1);
        QCOMPARE(cancellations.takeFirst().first(), next.first());
    }

    void discoveryCacheChangesReachOnlyEligiblePages() {
        Fixture f;
        f.app.navigate(Page::Subscriptions);
        f.store.setInstances({instance()});
        auto channel = video("fixtureChannel");
        channel.kind = Kind::Channel;
        f.store.save("subscriptions", channel);
        QSignalSpy queries(&f.app, &App::queryRequested);
        emit f.catalog->pageActionRequested("local-feed:");
        QTRY_COMPARE(queries.size(), 1);
        QVERIFY(!queries.takeFirst().last().value<Query>().options.contains("discoveryCache"));
        for (bool enabled : {true, false}) {
            f.store.setSetting("discoveryCache", enabled);
            QApplication::processEvents();
            QCOMPARE(queries.size(), 1);
            const auto query = queries.takeFirst().last().value<Query>();
            QCOMPARE(query.type, QueryType::Channel);
            QCOMPARE(query.options.value("discoveryCache").toBool(), enabled);
        }
        f.app.navigate(Page::Home);
        QTRY_COMPARE(queries.size(), 1);
        queries.clear();
        f.store.setSetting("discoveryCache", true);
        QApplication::processEvents();
        int live = 0;
        for (const auto &request : std::as_const(queries)) {
            const auto query = request.last().value<Query>();
            QCOMPARE(query.type, QueryType::Popular);
            QVERIFY(query.options.value("discoveryCache").toBool());
            if (!query.options.value("cacheOnly").toBool())
                ++live;
        }
        QCOMPARE(live, 1);
        queries.clear();
        f.submit("explicit search");
        QTRY_COMPARE(queries.size(), 1);
        QVERIFY(!queries.takeFirst().last().value<Query>().options.contains("discoveryCache"));
        f.store.setSetting("discoveryCache", false);
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
    }

    void recommendationChangesRefreshOnlyTheMatchingPage() {
        Fixture f;
        QSignalSpy queries(&f.app, &App::queryRequested);
        quint64 requestId = 0;
        auto expectRequest = [&](QueryType type) {
            QApplication::processEvents();
            QCOMPARE(queries.size(), 1);
            requestId = queries.first().first().toULongLong();
            QCOMPARE(queries.takeFirst().last().value<Query>().type, type);
        };
        f.store.setInstances({instance()});
        expectRequest(QueryType::Popular);
        auto ignored = video("recording01");
        ignored.kind = Kind::Song;
        f.store.save("ignoredMusic", ignored);
        f.store.setSetting("musicLearningEnabled", false);
        f.store.setSetting("musicSubscriptionInterests", QStringList{"Folk"});
        f.store.setSetting("music-starter-artists-v1", QStringList{"A singer"});
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
        f.store.setSetting("watchLearningEnabled", false);
        expectRequest(QueryType::Popular);
        f.store.setSetting("watchSubscriptionInterests", QStringList{"Science"});
        expectRequest(QueryType::Popular);
        f.store.setSetting("ranking/watchTimeline", QVariantMap{{"reset", 1}});
        expectRequest(QueryType::Popular);

        f.app.navigate(Page::Music);
        expectRequest(QueryType::MusicHome);
        f.store.setSetting("watchLearningEnabled", true);
        f.store.setSetting("interests", QStringList{"Classical"});
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
        f.store.setSetting("musicLearningEnabled", true);
        expectRequest(QueryType::MusicHome);
        f.store.setSetting("musicSubscriptionInterests", QStringList{"Choral"});
        expectRequest(QueryType::MusicHome);
        f.store.setSetting("music-starter-artists-v1", QStringList{"Other singer"});
        expectRequest(QueryType::MusicHome);
        f.store.setSetting("ranking/excludedPlaylists", QStringList{"fixture"});
        expectRequest(QueryType::MusicHome);
        f.store.setSetting("ranking/musicTimeline", QVariantMap{{"reset", 1}});
        expectRequest(QueryType::MusicHome);
        f.store.remove("ignoredMusic", ignored);
        expectRequest(QueryType::MusicHome);
        Result result;
        result.items = {ignored};
        emit f.app.queryFinished(requestId, result);
        auto *browser = f.catalog->findChild<Browser *>();
        QVERIFY(browser && browser->canResume("music", {}));
        f.app.navigate(Page::Settings);
        f.store.save("ignoredMusic", ignored);
        QVERIFY(!browser->canResume("music", {}));
        f.store.setSetting("musicLearningEnabled", false);
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
        QVERIFY(!browser->canResume("music", {}));
        emit f.app.windowRequested("back");
        expectRequest(QueryType::MusicHome);
        f.submit("explicit search");
        expectRequest(QueryType::Search);
        f.store.setSetting("watchLearningEnabled", false);
        f.store.setSetting("musicLearningEnabled", true);
        f.store.remove("ignoredMusic", ignored);
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
    }

    void homeTopicsRespectSubscriptionChangesAndBlockedChannels() {
        Fixture f;
        f.store.setInstances({instance()});
        auto channel = video("UC" + QString(22, 'A'));
        channel.kind = Kind::Channel;
        channel.title = "Astronomy";
        channel.author.clear();
        channel.authorId.clear();
        auto *bar = f.window->findChild<QWidget *>("discoveryBar");
        QVERIFY(bar && !bar->isVisible());
        f.store.save("subscriptions", channel);
        auto *topic = bar->findChild<QPushButton *>("discoveryChoice-0");
        QVERIFY(topic && topic->accessibleName() == "astronomy");
        f.store.save("blockedChannels", channel);
        QVERIFY(!bar->isVisible());
        f.store.remove("blockedChannels", channel);
        QVERIFY(bar->isVisible());
        f.store.clear("subscriptions");
        QVERIFY(!bar->isVisible());

        auto favorite = video("favorite001");
        favorite.title = "Astronomy";
        f.store.save("favorites", favorite);
        QVERIFY(bar->isVisible());
        f.store.clear("favorites");
        QVERIFY(!bar->isVisible());
    }

    void musicSuppressionsRetirePlayableChoicesImmediately() {
        Fixture f;
        auto song = video("repeat00001");
        song.kind = Kind::Song;
        song.durationMs = 100'000;
        song.extra["playedMs"] = 90'000;
        song.extra["watchedAt"] = QDateTime::currentDateTimeUtc().addSecs(-300).toString(Qt::ISODateWithMs);
        f.store.save("history", song);
        f.store.setSetting("musicSections", QStringList{"onRepeat"});
        f.app.navigate(Page::Music);
        auto *bar = f.window->findChild<QWidget *>("discoveryBar");
        QVERIFY(bar && bar->isVisible());
        QPointer<QPushButton> choice = bar->findChild<QPushButton *>("discoveryChoice-0");
        QVERIFY(choice);
        f.store.save("hidden", song);
        QVERIFY(!bar->isVisible());
        if (choice)
            choice->click();
        QVERIFY(f.app.queue().isEmpty());
        f.store.clear("hidden");
        QVERIFY(bar->isVisible());
        auto artist = video(song.authorId);
        artist.kind = Kind::Artist;
        f.store.save("blockedChannels", artist);
        QVERIFY(!bar->isVisible());
        f.store.clear("blockedChannels");
        QVERIFY(bar->isVisible());
        f.store.save("history", video("watch000001"));
        f.store.removeMusicHistory();
        QVERIFY(!bar->isVisible());
        QCOMPARE(f.store.count("history"), 1);
        f.store.save("history", song);
        f.app.navigate(Page::Home);
        f.app.navigate(Page::Music);
        QVERIFY(bar->isVisible());
        f.store.clear("history");
        QVERIFY(!bar->isVisible());
        QVERIFY(f.app.queue().isEmpty());
    }

    void playbackCheckpointsRefreshContinueOnceWithoutRelearningTopics() {
        int favoriteChecks = 0;
        int videoChecks = 0;
        Fixture f;
        auto &community = CommunityServices::forApp(f.app);
        community.lookup = [&](const MediaItem &item, bool) {
            if (item.id == "favorite001")
                ++favoriteChecks;
            if (item.id == "partial0001")
                ++videoChecks;
            return CommunityView{};
        };
        f.store.setInstances({instance()});
        f.store.setSetting("homeSections", QStringList{"continueWatching", "topics"});
        auto favorite = video("favorite001");
        favorite.title = "Astronomy";
        f.store.save("favorites", favorite);
        QApplication::processEvents();
        QVERIFY(favoriteChecks > 0);
        favoriteChecks = 0;
        auto partial = video("partial0001");
        partial.durationMs = 100'000;
        for (const auto position : {10'000, 25'000}) {
            f.store.setProgress(partial, position);
            f.store.save("history", partial);
        }
        QTRY_COMPARE(videoChecks, 1);
        QCOMPARE(favoriteChecks, 0);
        auto *choice = f.window->findChild<QPushButton *>("discoveryChoice-0");
        QVERIFY(choice && choice->accessibleName().contains("25%"));
        f.store.save("history", partial);
        f.app.navigate(Page::Settings);
        QApplication::processEvents();
        QCOMPARE(videoChecks, 1);
    }

    void recentSongsDoNotDisplaceContinueWatching() {
        Fixture f;
        auto partial = video("partial0001");
        partial.durationMs = 100'000;
        f.store.setProgress(partial, 45'000);
        Items history;
        for (int n = 0; n < 501; ++n) {
            auto song = video(QString::number(n).rightJustified(11, '0'));
            song.kind = Kind::Song;
            history.append(song);
        }
        history.append(partial);
        f.store.replace("history", history);
        const auto recent = f.store.items("history", 500);
        QCOMPARE(recent.size(), 500);
        QCOMPARE(recent.last().kind, Kind::Song);

        f.store.setSetting("homeSections", QStringList{"continueWatching"});
        auto *choice = f.window->findChild<QPushButton *>("discoveryChoice-0");
        QVERIFY(choice && choice->isVisible());
        QVERIFY(choice->accessibleName().contains(partial.title));
        choice->click();
        QCOMPARE(f.app.state().item.id, partial.id);
        QCOMPARE(f.app.state().positionMs, 45'000);
    }

    void continueWatchingOnlyOffersVisiblePartialVideos() {
        Fixture f;
        auto add = [&](const QString &id, qint64 position, Kind kind = Kind::Video) {
            auto item = video(id);
            item.kind = kind;
            item.durationMs = 100'000;
            item.extra["playlistId"] = "PLold";
            item.extra["playlistTitle"] = "Old playlist";
            item.extra["source"] = "autoplay";
            f.store.setProgress(item, position);
            f.store.save("history", item);
            return item;
        };
        const auto partial = add("resume00001", 45'000);
        add("done0000001", 90'000);
        add("song0000001", 35'000, Kind::Song);
        add("never000001", 0);
        const auto hidden = add("hidden00001", 20'000);
        f.store.save("hidden", hidden);
        auto watched = add("watched0001", 40'000);
        watched.extra["text"] = R"({"videoId":"watched0001","manualWatched":true})";
        f.store.save("watchState", watched);
        auto finished = add("finished001", 15'000);
        finished.extra["text"] = R"({"videoId":"finished001","completed":true})";
        f.store.save("watchState", finished);
        add("filtered001", 10'000);
        MediaItem rule;
        rule.id = "filter";
        rule.extra["text"] = R"({"type":"title","operation":"contain","value":"filtered","daysOfWeek":[],"startTime":"","endTime":""})";
        f.store.save("filters", rule);
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy resolves(&f.app, &App::resolveRequested);
        auto *bar = f.window->findChild<QWidget *>("discoveryBar");
        QVERIFY(bar && !bar->isVisible());
        f.store.setSetting("homeSections", QStringList{"continueWatching"});
        QVERIFY(bar->isVisible());
        auto resume = [&] { return bar->findChild<QPushButton *>("discoveryChoice-0"); };
        QVERIFY(resume());
        QVERIFY(resume()->accessibleName().contains(partial.title));
        QVERIFY(resume()->accessibleName().contains("45%"));
        QVERIFY(!bar->findChild<QPushButton *>("discoveryChoice-1"));
        f.store.setSetting("incognito", true);
        QVERIFY(!bar->isVisible() && !resume());
        f.store.setSetting("incognito", false);
        f.store.setSetting("rememberHistory", false);
        QVERIFY(!bar->isVisible());
        f.store.setSetting("rememberHistory", true);
        QVERIFY(resume());
        f.store.save("hidden", partial);
        QVERIFY(!bar->isVisible());
        f.store.remove("hidden", partial);
        QVERIFY(resume());
        QApplication::processEvents();
        QVERIFY(queries.isEmpty() && resolves.isEmpty());
        f.store.setSetting("resumePlayback", false);
        f.store.setProgress(partial, 48'000);
        resume()->click();
        QCOMPARE(f.app.state().item.id, partial.id);
        QCOMPARE(f.app.state().positionMs, 48'000);
        for (const auto field : {"playlistId", "playlistTitle", "positionMs", "source"})
            QVERIFY(!f.app.state().item.extra.contains(field));
        QCOMPARE(f.stack->currentWidget(), f.views.player);
    }

    void communityChangesUpdateDiscoveryWithoutNetworkOrLibraryEdits() {
        Fixture f;
        auto &community = CommunityServices::forApp(f.app);
        auto partial = video("partial");
        partial.durationMs = 100'000;
        f.store.setProgress(partial, 40'000);
        f.store.save("history", partial);
        f.store.setSetting("homeSections", QStringList{"continueWatching"});
        auto *bar = f.window->findChild<QWidget *>("discoveryBar");
        QVERIFY(bar && bar->isVisible());
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy resolves(&f.app, &App::resolveRequested);
        f.store.setInstances({instance()});
        QTRY_COMPARE(queries.size(), 1);
        queries.clear();
        community.lookup = [](const MediaItem &item, bool music) {
            return CommunityView{!music && item.authorId == "channel", {}};
        };
        emit community.changed();
        QVERIFY(!bar->isVisible());
        QCOMPARE(f.store.progress(partial), 40'000);
        community.lookup = {};
        emit community.changed();
        QVERIFY(bar->isVisible());
        QApplication::processEvents();
        QVERIFY(queries.isEmpty() && resolves.isEmpty());

        const auto now = QDateTime::currentDateTimeUtc();
        auto addSong = [&](const QString &artist, int secondsAgo) {
            auto song = video(artist);
            song.kind = Kind::Song;
            song.author = artist;
            song.authorId = artist;
            song.durationMs = 100'000;
            song.extra["playedMs"] = 90'000;
            song.extra["watchedAt"] = now.addSecs(-secondsAgo).toString(Qt::ISODateWithMs);
            f.store.save("history", song);
            return song;
        };
        const auto hidden = addSong("Hidden", 420);
        const auto visible = addSong("Visible", 60);
        f.store.save("playlist:Saved", hidden);
        f.store.setSetting("musicPlaylistShortcuts", QStringList{"playlist:Saved"});
        f.store.setSetting("musicSections", QStringList{"onRepeat", "dailyMixes", "playlists"});
        f.app.navigate(Page::Music);
        QTRY_COMPARE(queries.size(), 1);
        queries.clear();
        auto choice = [bar](int index) {
            return bar->findChild<QPushButton *>("discoveryChoice-" + QString::number(index));
        };
        QVERIFY(choice(1) && choice(1)->accessibleName().contains(hidden.author));
        community.lookup = [](const MediaItem &item, bool music) {
            return CommunityView{music && item.authorId == "Hidden", {}};
        };
        emit community.changed();
        QVERIFY(choice(0) && choice(1) && !choice(2));
        QCOMPARE(choice(0)->text(), "On repeat");
        QCOMPARE(choice(1)->text(), "Playlist · Saved");
        QCOMPARE(f.store.count("playlist:Saved"), 1);
        QCOMPARE(f.store.count("history"), 3);
        QApplication::processEvents();
        QVERIFY(queries.isEmpty() && resolves.isEmpty());
        choice(0)->click();
        QCOMPARE(f.app.queue().size(), 1);
        QCOMPARE(f.app.queue().first().id, visible.id);
    }

    void statisticsPlaylistNavigationIsProfileScopedAndNeverFallsBackToRemote() {
        Fixture f;
        f.app.navigate(Page::LocalMusic);
        f.store.setInstances({instance()});
        auto track = video("fixture");
        f.store.save("playlist:Mix", track);
        QSignalSpy queries(&f.app, &App::queryRequested);
        MediaItem playlist;
        playlist.kind = Kind::Playlist;
        playlist.id = "playlist:Mix";
        playlist.title = "Mix";
        const auto rejected = [&] {
            f.app.navigate(Page::Details, playlist);
            QCoreApplication::processEvents();
            QCOMPARE(f.stack->currentWidget(), f.views.localMusic);
            QVERIFY(queries.isEmpty());
        };
        rejected();
        playlist.extra["profileId"] = "different";
        rejected();
        playlist.extra["profileId"] = f.store.profileId();
        playlist.id = "playlist:Deleted";
        rejected();
        playlist.id = "playlist:Mix";
        playlist.kind = Kind::Album;
        rejected();
        playlist.kind = Kind::Playlist;
        f.app.navigate(Page::Details, playlist);
        QCoreApplication::processEvents();
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        auto *list = f.catalog->findChild<QListView *>("catalogResults");
        QVERIFY(list);
        QCOMPARE(list->model()->rowCount(), 1);
        QCOMPARE(list->model()->index(0, 0).data().toString(), track.title);
        QVERIFY(queries.isEmpty());

        playlist.id = "playlist:Empty";
        f.store.save("playlists", playlist);
        f.app.navigate(Page::Details, playlist);
        QCOMPARE(list->model()->rowCount(), 0);
        QVERIFY(queries.isEmpty());

        playlist.id = "PLremote";
        playlist.extra = {};
        f.app.navigate(Page::Details, playlist);
        QTRY_COMPARE(queries.size(), 1);
        const auto query = queries.first().last().value<Query>();
        QCOMPARE(query.type, QueryType::Playlist);
        QCOMPARE(query.id, playlist.id);
    }

    void musicSidebarUsesLocalPlaylistsFromTheActiveProfile() {
        Fixture f;
        f.store.save("playlist:Mix", video("acoustic"));
        QSignalSpy queries(&f.app, &App::queryRequested);
        f.app.navigate(Page::Music);
        auto *button = f.window->findChild<QAbstractButton *>("musicNav-playlist-0");
        QVERIFY(button && button->isVisible());
        QCOMPARE(button->accessibleName(), "Mix");
        button->click();
        QVERIFY(button->isChecked());
        auto *list = f.catalog->findChild<QListView *>("catalogResults");
        QVERIFY(list);
        QCOMPARE(list->model()->index(0, 0).data().toString(), "Video acoustic");
        emit f.app.windowRequested("back");
        auto *playlists = f.window->findChild<QAbstractButton *>("musicNav-playlists");
        auto *header = f.window->findChild<Header *>();
        QVERIFY(playlists && header);
        playlists->click();
        QVERIFY(playlists->isChecked() && header->isMusic());
        list->setCurrentIndex(list->model()->index(0, 0));
        QTest::keyClick(list, Qt::Key_Return);
        QCOMPARE(list->model()->index(0, 0).data().toString(), "Video acoustic");
        QVERIFY(button->isVisible() && button->isChecked() && header->isMusic());
        emit f.app.windowRequested("back");
        QVERIFY(playlists->isChecked());
        emit f.app.windowRequested("back");
        f.store.clear("playlist:Mix");
        QVERIFY(!button->isVisible() && button->accessibleName().isEmpty());
        f.store.save("playlist:Other", video("another"));
        QCOMPARE(button->accessibleName(), "Other");
        const auto second = f.store.addProfile("Second");
        QVERIFY(f.store.switchProfile(second));
        f.app.navigate(Page::Music);
        QVERIFY(!button->isVisible() && button->accessibleName().isEmpty());
        QApplication::processEvents();
        QVERIFY(queries.isEmpty() && f.app.queue().isEmpty());
    }

    void musicShortcutsOpenOnlySelectedLocalPlaylists() {
        Fixture f;
        f.store.save("playlist:Mix", video("mixed"));
        f.store.save("playlist:Folk", video("acoustic"));
        f.store.setSetting("musicPlaylistShortcuts",
                           QStringList{"playlist:Folk", "account-playlists", "playlist:Missing", "playlist:Mix", "playlist:Mix"});
        f.store.setSetting("musicSections", QStringList{});
        QSignalSpy queries(&f.app, &App::queryRequested);
        f.app.navigate(Page::Music);
        auto *bar = f.window->findChild<QWidget *>("discoveryBar");
        QVERIFY(bar && !bar->isVisible());
        auto *shortcut = f.window->findChild<QAbstractButton *>("musicNav-playlist-0");
        QVERIFY(shortcut && !shortcut->isVisible());
        f.store.setSetting("musicSections", QStringList{"playlists"});
        QCOMPARE(shortcut->accessibleName(), "Folk");
        auto *folk = bar->findChild<QPushButton *>("discoveryChoice-0");
        auto *mix = bar->findChild<QPushButton *>("discoveryChoice-1");
        QVERIFY(folk && mix);
        QCOMPARE(folk->text(), "Playlist · Folk");
        QCOMPARE(mix->text(), "Playlist · Mix");
        QVERIFY(!bar->findChild<QPushButton *>("discoveryChoice-2"));
        folk->click();
        auto *header = f.window->findChild<Header *>();
        QVERIFY(header && header->isMusic());
        auto *list = f.catalog->findChild<QListView *>("catalogResults");
        QVERIFY(list);
        QCOMPARE(list->model()->rowCount(), 1);
        QCOMPARE(list->model()->index(0, 0).data().toString(), "Video acoustic");
        emit f.app.windowRequested("back");
        QVERIFY(bar->isVisible());
        f.store.setSetting("incognito", true);
        QVERIFY(!bar->isVisible());
        QVERIFY(!shortcut->isVisible() && shortcut->accessibleName().isEmpty());
        QApplication::processEvents();
        QVERIFY(queries.isEmpty() && f.app.queue().isEmpty());
    }

    void musicHistoryCreatesAnOptInPlayableShelf() {
        Fixture f;
        auto song = video("song");
        song.kind = Kind::Song;
        song.durationMs = 100'000;
        song.extra["playedMs"] = 90'000;
        const auto recent = QDateTime::currentDateTimeUtc().addSecs(-300);
        song.extra["watchedAt"] = recent.addDays(-7).toString(Qt::ISODateWithMs);
        f.store.save("history", song);
        song.extra["watchedAt"] = recent.toString(Qt::ISODateWithMs);
        f.store.save("history", song);
        f.app.navigate(Page::Music);
        auto *bar = f.window->findChild<QWidget *>("discoveryBar");
        QVERIFY(bar && bar->isVisible());
        auto *repeat = bar->findChild<QPushButton *>("discoveryChoice-0");
        QVERIFY(repeat && repeat->isVisible());
        QCOMPARE(repeat->text(), "On repeat");
        QVERIFY(f.app.queue().isEmpty());
        repeat->click();
        QCOMPARE(f.app.queue().size(), 1);
        QCOMPARE(f.app.queue().first().id, song.id);
        QVERIFY(!f.app.queue().first().extra.contains("musicPlays"));
        f.app.navigate(Page::Music);
        f.store.setSetting("rememberHistory", false);
        QVERIFY(!bar->isVisible());
    }

    void shortcutsPreserveTextEditingAndFocus() {
        Fixture f;
        PlayerState state;
        state.item = video("current");
        state.status = PlaybackStatus::Playing;
        state.positionMs = 15000;
        state.durationMs = 90000;
        state.seekable = true;
        f.app.updateState(state);
        QVERIFY(f.views.transport->isVisible());
        QSignalSpy seek(&f.app, &App::seekRequested);
        QSignalSpy pause(&f.app, &App::pauseRequested);
        QSignalSpy volume(&f.app, &App::volumeRequested);
        QTest::keyClick(f.window.get(), Qt::Key_L, Qt::ControlModifier);
        QTRY_VERIFY(f.field->hasFocus());
        QTest::keyClicks(f.field, "two words");
        QTest::keyClick(f.field, Qt::Key_Left);
        QTest::keyClick(f.field, Qt::Key_Up);
        QCOMPARE(f.field->text(), "two words");
        QCOMPARE(f.field->cursorPosition(), 8);
        QCOMPARE(pause.size(), 0);
        QCOMPARE(seek.size(), 0);
        QCOMPARE(volume.size(), 0);
        QTest::keyClick(f.field, Qt::Key_Escape);
        QVERIFY(!f.field->hasFocus());
        QTest::keyClick(f.window.get(), Qt::Key_Space);
        QTest::keyClick(f.window.get(), Qt::Key_Right);
        QCOMPARE(pause.size(), 1);
        QCOMPARE(seek.size(), 1);
        QCOMPARE(seek.first().first().toLongLong(), 25000);
        f.store.setSetting("skipStep", 5);
        f.store.setSetting("skipExponentially", false);
        QTest::keyClick(f.window.get(), Qt::Key_J);
        QCOMPARE(seek.last().first().toLongLong(), 10000);
        state.positionMs = seek.last().first().toLongLong();
        f.app.updateState(state);
        QTest::keyClick(f.window.get(), Qt::Key_L);
        QCOMPARE(seek.last().first().toLongLong(), 15000);
        QCOMPARE(seek.size(), 3);
        f.app.navigate(Page::Player);
        QVERIFY(!f.views.transport->isVisible());
        QVERIFY(f.views.player->isVisible());
        QTest::keyClick(f.window.get(), Qt::Key_Left, Qt::AltModifier);
        QVERIFY(f.views.transport->isVisible());
        QTest::keyClick(f.window.get(), Qt::Key_Right, Qt::AltModifier);
        QVERIFY(f.views.player->isVisible());
        QTest::keyClick(f.window.get(), Qt::Key_J, Qt::ControlModifier);
        QVERIFY(f.views.queue->isVisible());
        QTest::keyClick(f.window.get(), Qt::Key_Escape);
        QVERIFY(!f.views.queue->isVisible());
    }

    void searchRetiresStaleResultsAndResumesLoadedPages() {
        Fixture f;
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy cancelled(&f.app, &App::cancelRequested);
        auto *list = f.catalog->findChild<QListView *>("catalogResults");
        QVERIFY(list);
        f.store.setInstances({instance()});
        QTRY_COMPARE(queries.size(), 1);
        const auto home = queries.takeFirst().first().toULongLong();
        f.submit("  piano  ", true);
        QTRY_COMPARE(queries.size(), 1);
        QVERIFY(!cancelled.isEmpty());
        QCOMPARE(cancelled.takeFirst().first().toULongLong(), home);
        auto call = queries.takeFirst();
        const auto search = call.first().toULongLong();
        const auto query = qvariant_cast<Query>(call.last());
        QCOMPARE(query.type, QueryType::MusicSearch);
        QCOMPARE(query.text, "piano");
        Result first;
        first.items = {video("one")};
        first.continuation = "next";
        emit f.app.queryFinished(home, first);
        QCOMPARE(list->model()->rowCount(), 0);
        emit f.app.queryFinished(search, first);
        QCOMPARE(list->model()->rowCount(), 1);
        emit f.catalog->moreRequested();
        QTRY_COMPARE(queries.size(), 1);
        call = queries.takeFirst();
        const auto next = qvariant_cast<Query>(call.last());
        QCOMPARE(next.page, 2);
        QCOMPARE(next.continuation, "next");
        Result error;
        error.error = "offline";
        emit f.app.queryFinished(call.first().toULongLong(), error);
        QCOMPARE(list->model()->rowCount(), 1);
        emit f.catalog->moreRequested();
        QTRY_COMPARE(queries.size(), 1);
        call = queries.takeFirst();
        QCOMPARE(qvariant_cast<Query>(call.last()).page, 2);
        Result last;
        last.items = {video("two")};
        emit f.app.queryFinished(call.first().toULongLong(), last);
        QCOMPARE(list->model()->rowCount(), 2);
        f.app.navigate(Page::Player);
        emit f.app.windowRequested("back");
        QApplication::processEvents();
        QCOMPARE(list->model()->rowCount(), 2);
        QCOMPARE(queries.size(), 0);
        QCOMPARE(f.field->text(), "piano");
    }

    void searchDestinationChangesRequireExplicitSubmission_data() {
        QTest::addColumn<bool>("music");
        QTest::newRow("watch") << false;
        QTest::newRow("music") << true;
    }

    void searchDestinationChangesRequireExplicitSubmission() {
        QFETCH(bool, music);
        Fixture f;
        f.store.setInstances({instance()});
        QSignalSpy queries(&f.app, &App::queryRequested);
        auto *list = f.catalog->findChild<QListView *>("catalogResults");
        QVERIFY(list);
        f.submit("original", music);
        QTRY_COMPARE(queries.size(), 1);
        Result page;
        page.instanceId = instance().id;
        page.items = {video("first")};
        page.continuation = "second";
        emit f.app.queryFinished(queries.takeFirst().first().toULongLong(), page);
        QCOMPARE(list->model()->rowCount(), 1);
        emit f.catalog->moreRequested();
        QTRY_COMPARE(queries.size(), 1);
        const auto pending = queries.takeFirst().first().toULongLong();
        QSignalSpy cancelled(&f.app, &App::cancelRequested);
        f.field->setText("unfinished");
        f.store.setInstances({{"new", "New", QUrl("https://second.invalid"), {}}});
        QVERIFY(cancelled.contains({QVariant::fromValue(pending)}));
        emit f.app.queryFinished(pending, page);
        emit f.catalog->moreRequested();
        f.store.setSetting("network/proxyHost", "proxy.invalid");
        f.store.setSetting("network/proxyPort", 9080);
        f.store.setSetting("network/proxyEnabled", true);
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
        QCOMPARE(list->model()->rowCount(), 0);
        QCOMPARE(f.field->text(), "unfinished");
        QTest::keyClick(f.field, Qt::Key_Return);
        QTRY_COMPARE(queries.size(), 1);
        const auto request = queries.takeFirst();
        const auto next = request.last().value<Query>();
        QCOMPARE(next.type, music ? QueryType::MusicSearch : QueryType::Search);
        QCOMPARE(next.text, "unfinished");
        QCOMPARE(next.page, 1);
        QVERIFY(next.continuation.isEmpty() && next.instanceId.isEmpty());
        page.instanceId = "new";
        emit f.app.queryFinished(request.first().toULongLong(), page);
        QCOMPARE(list->model()->rowCount(), 1);
        f.app.navigate(Page::Player);
        f.store.setSetting("country", "CA");
        emit f.app.windowRequested("back");
        QCOMPARE(f.field->text(), "unfinished");
        QCOMPARE(list->model()->rowCount(), 0);
        emit f.catalog->moreRequested();
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
    }

    void privateSearchDraftsDoNotSurviveLeavingIncognito() {
        Fixture f;
        f.store.setInstances({instance()});
        f.app.navigate(Page::Downloads);
        f.store.setSetting("incognito", true);
        QSignalSpy queries(&f.app, &App::queryRequested);
        f.submit("private", true);
        QTRY_COMPARE(queries.size(), 1);
        queries.clear();
        f.submit("other private");
        QTRY_COMPARE(queries.size(), 1);
        queries.clear();
        f.field->setText("unsubmitted private text");
        f.store.setSetting("incognito", false);
        QVERIFY(f.field->text().isEmpty());
        emit f.app.windowRequested("back");
        QCOMPARE(f.stack->currentWidget(), f.views.downloads);
        QTest::keyClick(f.window.get(), Qt::Key_Right, Qt::AltModifier);
        QApplication::processEvents();
        QVERIFY(f.field->text().isEmpty());
        QVERIFY(queries.isEmpty());
        QCOMPARE(f.store.count("searchHistory"), 0);
    }

    void musicArtworkShelves() {
        Fixture f;
        f.app.navigate(Page::LocalMusic);
        f.store.setInstances({instance()});
        f.store.setSetting("musicSections", QStringList{"onRepeat", "rediscover"});
        const auto now = QDateTime::currentDateTimeUtc();
        auto song = [](const QString &id, const QString &author) {
            auto item = video(id);
            item.kind = Kind::Song;
            item.authorId = item.author = author;
            item.durationMs = 100'000;
            return item;
        };
        for (int i = 0; i < 10; ++i) {
            auto track = song(QString::number(i), i < 3 ? "Old artist" : "Recent artist");
            track.extra["playedMs"] = 90'000;
            const auto played = i < 3 ? now.addDays(-23 - i) : now.addSecs(-i * 60);
            track.extra["watchedAt"] = played.toString(Qt::ISODateWithMs);
            f.store.save("history", track);
        }
        QSignalSpy requests(&f.app, &App::queryRequested);
        f.app.navigate(Page::Music);
        QTRY_COMPARE(requests.size(), 1);
        const auto request = requests.takeFirst();
        QCOMPARE(request.last().value<Query>().type, QueryType::MusicHome);
        Result result;
        result.items = {song("fresh", "New artist")};
        result.continuation = "more";
        emit f.app.queryFinished(request.first().toULongLong(), result);
        auto *shelves = f.catalog->findChild<QScrollArea *>("musicShelves");
        auto *again = f.catalog->findChild<QListView *>("musicListenAgain");
        auto *forgotten = f.catalog->findChild<QListView *>("musicForgotten");
        auto *provider = f.catalog->findChild<QListView *>("catalogResults");
        QVERIFY(shelves && again && forgotten && provider);
        QTRY_VERIFY(again->isVisible() && forgotten->isVisible() && provider->isVisible());
        QVERIFY(shelves->isAncestorOf(provider));
        QCOMPARE(forgotten->model()->rowCount(), 1);
        QCOMPARE(provider->model()->rowCount(), 1);
        QCOMPARE(provider->model()->index(0, 0).data().toString(), result.items.first().title);
        auto *next = f.catalog->findChild<QToolButton *>("musicListenAgainNext");
        QVERIFY(next);
        QTRY_VERIFY(next->isVisible() && next->isEnabled());
        next->click();
        QVERIFY(again->horizontalScrollBar()->value() > 0);
        const int position = again->horizontalScrollBar()->value();
        QSignalSpy resets(again->model(), &QAbstractItemModel::modelReset);
        f.store.save("playlist:Mix", result.items.first());
        QCOMPARE(again->horizontalScrollBar()->value(), position);
        QVERIFY(resets.isEmpty());
        const auto first = again->model()->index(0, 0);
        again->setCurrentIndex(first);
        QTest::keyClick(again, Qt::Key_Return);
        QVERIFY(!f.app.queue().isEmpty());
        QCOMPARE(f.app.queue().first().title, first.data().toString());
        QApplication::processEvents();
        QVERIFY(requests.isEmpty());
        f.store.setSetting("musicSections", QStringList{"rediscover"});
        QVERIFY(!again->isVisible() && forgotten->isVisible());
        f.store.setSetting("showThumbnails", false);
        QVERIFY(!shelves->isVisible());
        QVERIFY(provider->isVisible() && provider->isWrapping());
        f.store.setSetting("showThumbnails", true);
        QVERIFY(shelves->isVisible());
        f.store.setSetting("incognito", true);
        QCOMPARE(again->model()->rowCount(), 0);
        QCOMPARE(forgotten->model()->rowCount(), 0);
        f.app.navigate(Page::Home);
        QVERIFY(!shelves->isVisible());
        QVERIFY(!shelves->isAncestorOf(provider));
    }

    void filteredPagesAndMixedMusicHome() {
        Fixture f;
        f.store.setInstances({instance()});
        QSignalSpy queries(&f.app, &App::queryRequested);
        f.app.navigate(Page::Music);
        QTRY_COMPARE(queries.size(), 1);
        auto song = video("music");
        song.kind = Kind::Song;
        auto album = song;
        album.kind = Kind::Album;
        album.id = "album";
        auto artist = album;
        artist.kind = Kind::Artist;
        artist.id = "artist";
        Result result;
        result.items = {album, song, artist};
        emit f.app.queryFinished(queries.takeFirst().first().toULongLong(), result);
        auto *list = f.catalog->findChild<QListView *>("catalogResults");
        QCOMPARE(list->model()->rowCount(), 3);
        f.submit("demo");
        emit f.catalog->filterRequested("sort", "views");
        emit f.catalog->filterRequested("duration", "short");
        QTRY_COMPARE(queries.size(), 1);
        auto page = queries.takeFirst();
        result.items = {video("first")};
        result.continuation = "next";
        emit f.app.queryFinished(page.first().toULongLong(), result);
        emit f.catalog->moreRequested();
        QTRY_COMPARE(queries.size(), 1);
        const auto query = qvariant_cast<Query>(queries.takeFirst().last());
        QCOMPARE(query.options.value("sort").toString(), "views");
        QCOMPARE(query.options.value("duration").toString(), "short");
        QCOMPARE(query.page, 2);
    }

    void musicBrowsingKeepsAudioAndOrigin() {
        Fixture f;
        f.store.setInstances({instance()});
        QSignalSpy queries(&f.app, &App::queryRequested);
        auto song = video("ABCDEFGHIJK");
        song.instanceId = "fixture";
        song.kind = Kind::Song;
        emit f.catalog->actionRequested("mix", song);
        QTRY_COMPARE(queries.size(), 1);
        const auto mix = qvariant_cast<Query>(queries.takeFirst().last());
        QCOMPARE(mix.type, QueryType::Playlist);
        QCOMPARE(mix.id, "RDABCDEFGHIJK");
        QCOMPARE(mix.instanceId, "fixture");
        QVERIFY(mix.options.value("mix").toBool());
        QVERIFY(mix.options.value("music").toBool());
        emit f.catalog->actionRequested("radio", song);
        QTRY_COMPARE(queries.size(), 1);
        const auto relatedCall = queries.takeFirst();
        const auto related = qvariant_cast<Query>(relatedCall.last());
        QCOMPARE(related.type, QueryType::Video);
        QCOMPARE(related.id, song.id);
        QVERIFY(related.options.value("music").toBool());
        Result response;
        auto next = song;
        next.id = "LMNOPQRSTUV";
        next.title = "Related recording";
        response.items = {song, next};
        emit f.app.queryFinished(relatedCall.first().toULongLong(), response);
        auto *results = f.catalog->findChild<QListView *>("catalogResults");
        QCOMPARE(results->model()->rowCount(), 1);
        QCOMPARE(results->model()->index(0, 0).data().toString(), next.title);
        auto list = video("list");
        list.kind = Kind::Playlist;
        list.extra["music"] = true;
        emit f.catalog->activated(list);
        QTRY_COMPARE(queries.size(), 1);
        const auto playlist = qvariant_cast<Query>(queries.takeFirst().last());
        QCOMPARE(playlist.type, QueryType::Playlist);
        QVERIFY(playlist.options.value("music").toBool());
        QVERIFY(!playlist.options.value("mix").toBool());
        auto *header = f.window->findChild<Header *>();
        QVERIFY(header && header->isMusic());
        list.extra["music"] = false;
        emit f.catalog->activated(list);
        QTRY_COMPARE(queries.size(), 1);
        QVERIFY(!qvariant_cast<Query>(queries.takeFirst().last()).options.value("music").toBool());
        QVERIFY(!header->isMusic());
        emit f.app.windowRequested("back");
        QTRY_COMPARE(queries.size(), 1);
        QVERIFY(qvariant_cast<Query>(queries.takeFirst().last()).options.value("music").toBool());
        QVERIFY(header->isMusic());
        song.isPublic = false;
        emit f.catalog->actionRequested("mix", song);
        song.kind = Kind::LocalAudio;
        emit f.catalog->actionRequested("radio", song);
        QApplication::processEvents();
        QCOMPARE(queries.size(), 0);
    }

    void settingsAndPrivateProfiles() {
        Fixture f;
        const auto original = f.store.profileId();
        f.app.navigate(Page::Settings);
        auto *settings = qobject_cast<Settings *>(f.stack->currentWidget());
        QVERIFY(settings);
        auto *settingsSearch = settings->findChild<QLineEdit *>("settingsSearch");
        QVERIFY(settingsSearch);
        QTest::keyClick(f.window.get(), Qt::Key_F, Qt::ControlModifier);
        QTRY_VERIFY(settingsSearch->hasFocus());
        QSignalSpy requests(&f.app, &App::windowRequested);
        for (const auto id : {"updates", "feedback", "playback-sync"}) {
            auto *button = settings->findChild<QPushButton *>(id);
            QVERIFY(button);
            button->click();
            QCOMPARE(requests.size(), 1);
            QCOMPARE(requests.takeFirst().first().toString(), QString(id));
        }
        auto *limit = settings->findChild<QSpinBox *>("searchHistoryLimit");
        auto *interval = settings->findChild<QSpinBox *>("feedNotificationHours");
        QVERIFY(limit && interval);
        QCOMPARE(limit->minimum(), 1);
        QCOMPARE(limit->maximum(), 30);
        QCOMPARE(limit->value(), 12);
        QCOMPARE(interval->minimum(), 1);
        QCOMPARE(interval->maximum(), 24);
        QCOMPARE(interval->value(), 1);
        limit->setValue(8);
        interval->setValue(6);
        QCOMPARE(f.store.setting("searchHistoryLimit").toInt(), 8);
        QCOMPARE(f.store.setting("feedNotificationHours").toInt(), 6);
        auto *theme = settings->findChild<QComboBox *>("theme");
        auto *palette = settings->findChild<QComboBox *>("palette");
        auto *privateMode = settings->findChild<QCheckBox *>("incognito");
        QVERIFY(theme && palette && privateMode);
        QCOMPARE(theme->currentData().toString(), "dark");
        QCOMPARE(palette->currentData().toString(), "purple");
        auto *variety = settings->findChild<QComboBox *>("musicVariety");
        auto *surface = settings->findChild<QComboBox *>("musicSurface");
        QVERIFY(variety && surface);
        QCOMPARE(variety->currentData().toString(), "balanced");
        QCOMPARE(surface->currentData().toString(), "balanced");
        variety->setCurrentIndex(variety->findData("newArtists"));
        surface->setCurrentIndex(surface->findData("dailyDiscover"));
        QCOMPARE(f.store.setting("musicVariety").toString(), "newArtists");
        QCOMPARE(f.store.setting("musicSurface").toString(), "dailyDiscover");
        theme->setCurrentIndex(theme->findData("light"));
        QCOMPARE(f.store.setting("theme").toString(), "light");
        QVERIFY(f.window->palette().window().color().lightness() > 128);
        privateMode->click();
        f.submit("private");
        QCOMPARE(f.store.count("searchHistory"), 0);
        f.store.setSetting("incognito", false);
        f.submit("normal");
        QCOMPARE(f.store.count("searchHistory"), 1);
        const auto other = f.store.addProfile("Other");
        QVERIFY(f.store.switchProfile(other));
        QCOMPARE(f.store.count("searchHistory"), 0);
        QVERIFY(f.field->text().isEmpty());
        QVERIFY(!f.window->findChild<QToolButton *>("back")->isEnabled());
        QVERIFY(f.window->palette().window().color().lightness() < 128);
        QVERIFY(f.store.switchProfile(original));
        QCOMPARE(f.store.count("searchHistory"), 1);
        QCOMPARE(f.store.items("searchHistory").first().title, "normal");
    }

    void localCollectionActionsAndPlaylistIdentity() {
        Fixture f;
        const auto first = video("one");
        const auto second = video("two");
        emit f.catalog->actionRequested("favorite", first);
        emit f.catalog->actionRequested("later", second);
        QVERIFY(f.store.contains("favorites", first));
        QVERIFY(f.store.contains("watchLater", second));
        f.app.navigate(Page::WatchLater);
        emit f.catalog->actionRequested("remove", second);
        QCOMPARE(f.store.count("watchLater"), 0);
        f.store.save("playlist:Mix", first);
        QTimer::singleShot(0, f.window.get(), [&f] {
            auto *dialog = f.window->findChild<QInputDialog *>();
            if (dialog) {
                dialog->setTextValue("mix");
                dialog->accept();
            }
        });
        emit f.catalog->actionRequested("playlist", second);
        QCOMPARE(f.store.count("playlist:mix"), 0);
        QCOMPARE(f.store.count("playlist:Mix"), 2);
        f.app.navigate(Page::Playlists);
        MediaItem playlist;
        playlist.kind = Kind::Playlist;
        playlist.id = "playlist:Mix";
        playlist.title = "Mix";
        playlist.extra["portablePlaylistId"] = "local:original";
        f.store.save("playlists", playlist);
        f.store.setSetting("musicPlaylistShortcuts", QStringList{"playlist:Mix", "playlist:Mixtape"});
        emit f.catalog->activated(playlist);
        emit f.catalog->actionRequested("move-up", first);
        QCOMPARE(f.store.items("playlist:Mix").first().id, first.id);
        emit f.catalog->actionRequested("remove", second);
        QCOMPARE(f.store.count("playlist:Mix"), 1);
        QTimer::singleShot(0, f.window.get(), [] {
            if (auto *dialog = qobject_cast<QInputDialog *>(QApplication::activeModalWidget())) {
                dialog->setTextValue("New name");
                dialog->accept();
            }
        });
        emit f.catalog->pageActionRequested("rename-playlist");
        QCOMPARE(f.store.count("playlist:Mix"), 0);
        QCOMPARE(f.store.count("playlist:New name"), 1);
        QCOMPARE(f.store.setting("musicPlaylistShortcuts").toStringList(),
                 QStringList({"playlist:New name", "playlist:Mixtape"}));
        const auto index = f.store.items("playlists");
        QCOMPARE(index.size(), 1);
        QCOMPARE(index.first().extra.value("portablePlaylistId").toString(), "local:original");
        emit f.app.windowRequested("back");
        auto *list = f.catalog->findChild<QListView *>("catalogResults");
        QVERIFY(list);
        QCOMPARE(list->model()->rowCount(), 1);
        QCOMPARE(list->model()->index(0, 0).data().toString(), "New name");
    }

    void accountSessionChangesRetirePrivateNavigation() {
        Fixture f;
        f.store.setInstances({instance()});
        auto item = video("private");
        item.instanceId = "fixture";
        item.isPublic = false;
        item.extra["authenticated"] = true;
        auto playlist = item;
        playlist.kind = Kind::Playlist;
        playlist.id = "private-list";

        f.app.navigate(Page::Downloads);
        f.app.navigate(Page::Details, playlist);
        f.app.navigate(Page::Player);
        f.app.navigate(Page::Details, item);
        f.app.navigate(Page::LocalMusic);
        emit f.app.windowRequested("back");
        QVERIFY(qobject_cast<Details *>(f.stack->currentWidget()));
        emit f.app.accountSessionChanged("other", false);
        QVERIFY(qobject_cast<Details *>(f.stack->currentWidget()));
        emit f.app.windowRequested("back");
        QCOMPARE(f.stack->currentWidget(), f.views.player);

        emit f.app.accountSessionChanged("fixture", false);
        emit f.app.windowRequested("back");
        QCOMPARE(f.stack->currentWidget(), f.views.downloads);
        QTest::keyClick(f.window.get(), Qt::Key_Right, Qt::AltModifier);
        QCOMPARE(f.stack->currentWidget(), f.views.player);
        QTest::keyClick(f.window.get(), Qt::Key_Right, Qt::AltModifier);
        QCOMPARE(f.stack->currentWidget(), f.views.localMusic);

        f.app.navigate(Page::Details, item);
        QVERIFY(qobject_cast<Details *>(f.stack->currentWidget()));
        emit f.app.accountSessionChanged("fixture", true);
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        emit f.app.windowRequested("back");
        QCOMPARE(f.stack->currentWidget(), f.views.localMusic);
    }

    void accountSessionChangesRetirePrivateResults() {
        Fixture f;
        auto *list = f.catalog->findChild<QListView *>("catalogResults");
        QVERIFY(list);
        f.store.setInstances({instance()});
        f.app.navigate(Page::Playlists);
        QSignalSpy queries(&f.app, &App::queryRequested);
        emit f.catalog->pageActionRequested("account-playlists");
        QTRY_COMPARE(queries.size(), 1);
        Result result;
        result.items = {video("private")};
        result.continuation = "next";
        emit f.app.queryFinished(queries.takeFirst().first().toULongLong(), result);
        QCOMPARE(list->model()->rowCount(), 1);
        emit f.app.accountSessionChanged("other", false);
        QCOMPARE(list->model()->rowCount(), 1);
        emit f.catalog->moreRequested();
        QTRY_COMPARE(queries.size(), 1);
        const auto stale = queries.takeFirst().first().toULongLong();
        emit f.app.accountSessionChanged("fixture", false);
        QCOMPARE(list->model()->rowCount(), 0);
        emit f.app.queryFinished(stale, result);
        QCOMPARE(list->model()->rowCount(), 0);
        emit f.app.accountSessionChanged("fixture", true);
        QTRY_COMPARE(queries.size(), 1);
        const auto first = qvariant_cast<Query>(queries.takeFirst().last());
        QCOMPARE(first.page, 1);
        QVERIFY(first.options.value("authenticated").toBool());
    }

    void musicChartsMenuSharesTheInlineViewAndHonorsIncognito() {
        Fixture f;
        f.app.navigate(Page::Music);
        QSignalSpy windows(&f.app, &App::windowRequested);
        emit f.catalog->pageActionRequested("music-charts");
        QCOMPARE(windows.size(), 1);
        QCOMPARE(windows.first().first().toString(), "music-charts");
        auto *page = f.stack->currentWidget();
        QCOMPARE(page->objectName(), "musicCharts");
        auto *charts = f.window->findChild<QAbstractButton *>("musicChartsButton");
        QVERIFY(charts && charts->isChecked());
        f.store.setSetting("incognito", true);
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        emit f.catalog->pageActionRequested("music-charts");
        QCOMPARE(f.stack->currentWidget(), f.catalog);
        QVERIFY(!page->isVisible());
        QVERIFY(!f.window->findChild<QDialog *>("musicCharts"));
    }

    void musicToolsRetainTheirPlaylistAndRecording() {
        Fixture f;
        QSignalSpy windows(&f.app, &App::windowRequested);
        QSignalSpy lists(&f.app, &App::playlistToolsRequested);
        QSignalSpy ratings(&f.app, &App::musicRatingRequested);
        f.app.navigate(Page::Music);
        for (const QString id : {"music-stats", "saved-queues", "shared-queue"}) {
            emit f.catalog->pageActionRequested(id);
            QCOMPARE(windows.size(), 1);
            QCOMPARE(windows.takeFirst().first().toString(), id);
        }
        auto item = video("ABCDEFGHIJK");
        emit f.catalog->actionRequested("rate-recording", item);
        QVERIFY(ratings.isEmpty());
        item.kind = Kind::Song;
        emit f.catalog->actionRequested("rate-recording", item);
        QCOMPARE(ratings.size(), 1);
        QCOMPARE(ratings.first().first().value<MediaItem>().id, item.id);
        f.store.setSetting("incognito", true);
        emit f.catalog->actionRequested("rate-recording", item);
        QCOMPARE(ratings.size(), 1);
        f.store.save("playlist:Example", item);
        f.app.navigate(Page::Playlists);
        emit f.catalog->pageActionRequested("playlist-tools");
        QCOMPARE(lists.size(), 1);
        QVERIFY(lists.first().first().toString().isEmpty());
        MediaItem list;
        list.kind = Kind::Playlist;
        list.id = "playlist:Example";
        emit f.catalog->activated(list);
        emit f.catalog->pageActionRequested("playlist-tools");
        QCOMPARE(lists.size(), 2);
        QCOMPARE(lists.last().first().toString(), list.id);
    }

    void notificationOpensFeedWhileSubscriptionsStayLocal() {
        Fixture f;
        f.store.setInstances({instance()});
        QSignalSpy queries(&f.app, &App::queryRequested);
        f.app.navigate(Page::Subscriptions);
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
        MediaItem notification;
        notification.extra["openFeed"] = true;
        f.app.navigate(Page::Subscriptions, notification);
        QTRY_COMPARE(queries.size(), 1);
        const auto query = qvariant_cast<Query>(queries.takeFirst().last());
        QCOMPARE(query.type, QueryType::Feed);
        QCOMPARE(query.instanceId, "fixture");
    }

    void removingSearchRetiresItsRankingEvidence() {
        Fixture f;
        f.submit("piano", true);
        const auto recent = f.store.items("searchHistory");
        QCOMPARE(recent.size(), 1);
        QCOMPARE(f.store.setting("ranking/musicSearches").toMap().size(), 1);
        f.app.navigate(Page::Settings);
        auto *settings = qobject_cast<Settings *>(f.stack->currentWidget());
        QVERIFY(settings);
        emit settings->collectionRequested("search-history");
        emit f.catalog->actionRequested("remove", recent.first());
        QVERIFY(f.store.items("searchHistory").isEmpty());
        QVERIFY(f.store.setting("ranking/musicSearches").toMap().isEmpty());
    }

    void applicationLanguageIsSeparateFromContentAndProfiles() {
        Fixture f;
        f.store.setSetting("network/language", "fr");
        f.app.navigate(Page::Settings);
        auto *language = f.window->findChild<QComboBox *>("uiLanguage");
        QVERIFY(language);
        QCOMPARE(language->currentData().toString(), "system");
        QSet<QString> codes;
        for (int i = 0; i < language->count(); ++i) {
            const auto code = language->itemData(i).toString();
            QVERIFY(!code.isEmpty() && !language->itemText(i).trimmed().isEmpty());
            QVERIFY(!codes.contains(code));
            codes.insert(code);
        }
        for (const auto code : {"system", "en", "ar", "de", "zh", "zh_Hant"})
            QVERIFY(codes.contains(code));
        language->setCurrentIndex(language->findData("de"));
        QCOMPARE(uiLanguage(f.store), "de");
        QCOMPARE(f.store.setting("network/language").toString(), "fr");
        QVERIFY(!setUiLanguage(f.store, "../invalid"));
        QCOMPARE(uiLanguage(f.store), "de");
        QVERIFY(f.store.switchProfile(f.store.addProfile("Another profile")));
        QCOMPARE(uiLanguage(f.store), "de");
    }

    void accountCollectionsAndLinkDispatch() {
        Fixture f;
        f.store.setInstances({instance()});
        QSignalSpy queries(&f.app, &App::queryRequested);
        QSignalSpy opened(&f.app, &App::openRequested);
        f.app.navigate(Page::Playlists);
        emit f.catalog->pageActionRequested("account-playlists");
        QTRY_COMPARE(queries.size(), 1);
        const auto query = qvariant_cast<Query>(queries.takeFirst().last());
        QCOMPARE(query.type, QueryType::Playlist);
        QCOMPARE(query.instanceId, "fixture");
        QVERIFY(query.options.value("authenticated").toBool());
        const QString url = "https://fixture.invalid/watch?v=01234567890";
        f.field->setText(url);
        QTest::keyClick(f.field, Qt::Key_Return);
        QCOMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().toUrl().toString(), url);
        QCOMPARE(f.store.count("searchHistory"), 0);
    }

    void discoveryFiltersEveryPage_data() {
        QTest::addColumn<bool>("music");
        QTest::addColumn<QString>("disabledBy");
        QTest::newRow("home") << false << QString();
        QTest::newRow("private home") << false << QString("incognito");
        QTest::newRow("home without history") << false << QString("rememberHistory");
        QTest::newRow("music") << true << QString();
        QTest::newRow("private music") << true << QString("incognito");
        QTest::newRow("music without personalization") << true << QString("recommendations");
    }

    void discoveryFiltersEveryPage() {
        QFETCH(bool, music);
        QFETCH(QString, disabledBy);
        Fixture f;
        if (!disabledBy.isEmpty())
            f.store.setSetting(disabledBy, disabledBy == "incognito");
        f.store.setSetting("hideShorts", true);
        f.store.setSetting("hideLive", true);
        f.store.setSetting("blockedTopics", QStringList{"Blocked topic"});
        f.store.setSetting(music ? "musicInterests" : "interests", QStringList{"Preferred"});
        auto blocked = video("blocked");
        blocked.kind = Kind::Channel;
        f.store.save("blockedChannels", blocked);
        f.store.save("hidden", video("hidden"));
        auto *list = f.catalog->findChild<QListView *>("catalogResults");
        QVERIFY(list);
        QSignalSpy queries(&f.app, &App::queryRequested);
        f.store.setInstances({instance()});
        if (music)
            f.app.navigate(Page::Music);
        for (int page = 1; page <= 2; ++page) {
            QTRY_COMPARE(queries.size(), 1);
            const auto request = queries.takeFirst();
            const auto query = qvariant_cast<Query>(request.last());
            QCOMPARE(query.page, page);
            QCOMPARE(query.type, music ? QueryType::MusicHome : QueryType::Popular);
            const auto entry = [music, page](QString id) {
                auto item = video(id + QString::number(page));
                if (music)
                    item.kind = Kind::Song;
                return item;
            };
            auto hidden = entry("hidden");
            hidden.id = "hidden";
            auto byBlocked = entry("creator");
            byBlocked.authorId = blocked.id;
            auto shortClip = entry("short");
            shortClip.extra["isShort"] = true;
            auto live = entry("live");
            live.live = true;
            auto section = entry("middle");
            if (page == 2)
                section.kind = music ? Kind::Album : Kind::Playlist;
            auto first = entry("first");
            if (page == 1)
                first.id = "HIDDEN";
            const auto last = entry("Preferred");
            Result result;
            result.items = {hidden, first, byBlocked, section, entry("Blocked topic "), shortClip, live, last};
            if (page == 1)
                result.continuation = "next";
            emit f.app.queryFinished(request.first().toULongLong(), result);
            QCOMPARE(list->model()->rowCount(), page * 3);
            QStringList titles;
            for (int i = (page - 1) * 3; i < page * 3; ++i)
                titles.append(list->model()->index(i, 0).data().toString());
            QVERIFY(titles.contains(first.title));
            QVERIFY(titles.contains(section.title));
            QVERIFY(titles.contains(last.title));
            if (!disabledBy.isEmpty())
                QCOMPARE(titles, QStringList({first.title, section.title, last.title}));
            if (page == 1)
                emit f.catalog->moreRequested();
        }
        QSignalSpy opened(f.catalog, &Catalog::activated);
        list->setCurrentIndex(list->model()->index(5, 0));
        QTest::keyClick(list, Qt::Key_Return);
        QCOMPARE(opened.size(), 1);
        const auto item = qvariant_cast<MediaItem>(opened.first().first());
        QCOMPARE(item.extra.contains("recommendationReason"), disabledBy.isEmpty());
        if (!disabledBy.isEmpty())
            QVERIFY(f.store.setting(music ? "ranking/musicViews" : "ranking/watchViews").toMap().isEmpty());
    }

    void suggestionsScrollWithAShortDiscussion() {
        Fixture f;
        f.window->resize(1280, 800);
        QJsonArray suggestions;
        for (int i = 0; i < 24; ++i) {
            auto item = video(QString("related%1").arg(i, 4, 10, QLatin1Char('0')));
            item.instanceId = "fixture";
            if (i % 2)
                item.authorId = "other";
            suggestions.append(item.toJson());
        }
        f.watch("watch000015", suggestions);
        auto *scroll = f.window->findChild<QScrollArea *>("watchScroll");
        auto *pane = f.window->findChild<Details *>()->relatedPane();
        auto *list = pane->findChild<QListView *>("catalogResults");
        QVERIFY(scroll && list);
        QTRY_COMPARE(list->model()->rowCount(), suggestions.size());
        const auto last = list->model()->index(suggestions.size() - 1, 0);
        const auto lastVisible = [&] {
            auto *bar = scroll->verticalScrollBar();
            bar->setValue(bar->maximum());
            return scroll->viewport()->rect().contains(list->viewport()->mapTo(
                scroll->viewport(), list->visualRect(last).center()));
        };
        for (const auto size : {QSize(1280, 800), QSize(1366, 768), QSize(640, 600)}) {
            f.window->resize(size);
            QApplication::processEvents();
            QTRY_COMPARE(list->verticalScrollBar()->maximum(), 0);
            QTRY_VERIFY(scroll->verticalScrollBar()->maximum() > scroll->viewport()->height());
            QTRY_VERIFY(lastVisible());
            emit f.app.windowRequested("theater");
        }
    }

    void expandedCommentsScrollWithTheWatchPage() {
        Fixture f;
        f.window->resize(1440, 900);
        QSignalSpy queries(&f.app, &App::queryRequested);
        f.watch("watch000014");
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.first().last().value<Query>().type, QueryType::Comments);
        Result page;
        for (int i = 1; i <= 20; ++i) {
            MediaItem comment;
            comment.kind = Kind::Comment;
            comment.title = QString("Viewer %1").arg(i);
            comment.description = QString("This is comment number %1.").arg(i);
            page.items.append(comment);
        }
        emit f.app.queryFinished(queries.first().first().toULongLong(), page);
        auto *flow = f.window->findChild<QScrollArea *>("flowWatch");
        QVERIFY(flow);
        QTextBrowser *comments = nullptr;
        for (auto *panel : flow->findChildren<QTextBrowser *>()) {
            if (panel->toPlainText().contains(page.items.last().description))
                comments = panel;
        }
        QVERIFY(comments && comments->isVisible());
        auto *pageScroll = f.window->findChild<QScrollArea *>("watchScroll");
        QVERIFY(pageScroll);
        QTRY_COMPARE(comments->height(), qCeil(comments->document()->size().height()));
        QTRY_COMPARE(comments->verticalScrollBar()->maximum(), 0);
        QTRY_COMPARE(flow->verticalScrollBar()->maximum(), 0);
        QCOMPARE(pageScroll->verticalScrollBar()->value(), 0);
        QTRY_VERIFY(pageScroll->verticalScrollBar()->maximum() > f.views.player->height());
        pageScroll->verticalScrollBar()->setValue(f.views.player->height());
        const auto visible = [&](int count) {
            const auto cursor = comments->document()->find(page.items.at(count - 1).description);
            return !cursor.isNull() && pageScroll->viewport()->rect().contains(
                comments->viewport()->mapTo(pageScroll->viewport(), comments->cursorRect(cursor).bottomLeft()));
        };
        QVERIFY(visible(3));
        QCOMPARE(flow->verticalScrollBar()->value(), 0);
        f.window->resize(1920, 1080);
        QTRY_VERIFY(visible(4));
        pageScroll->verticalScrollBar()->setValue(pageScroll->verticalScrollBar()->maximum());
        QTRY_VERIFY(visible(20));
        QCOMPARE(flow->verticalScrollBar()->value(), 0);
        QCOMPARE(queries.size(), 1);
    }

    void watchWheelMovesAllSections_data() {
        QTest::addColumn<bool>("theater");
        QTest::newRow("standard") << false;
        QTest::newRow("theater") << true;
    }

    void watchWheelMovesAllSections() {
        QFETCH(bool, theater);
        Fixture f;
        f.window->resize(1280, 800);
        QSignalSpy queries(&f.app, &App::queryRequested);
        QString description;
        for (int i = 1; i <= 32; ++i)
            description += QString("Day %1 of the coastal ride. Route notes, places to stop and highlights from the trail.\n").arg(i);
        f.watch("watch000016", {}, description);
        if (!theater)
            emit f.app.windowRequested("theater");
        QTRY_COMPARE(queries.size(), 1);
        QCOMPARE(queries.first().last().value<Query>().type, QueryType::Comments);
        Result page;
        for (int i = 1; i <= 32; ++i) {
            MediaItem comment;
            comment.kind = Kind::Comment;
            comment.title = QString("Viewer %1").arg(i);
            comment.description = QString("I cycled this route on day %1. Thanks for sharing the map.").arg(i);
            page.items.append(comment);
        }
        emit f.app.queryFinished(queries.first().first().toULongLong(), page);
        auto *scroll = f.window->findChild<QScrollArea *>("watchScroll");
        auto *flow = f.window->findChild<QScrollArea *>("flowWatch");
        QVERIFY(scroll && flow);
        for (auto *button : flow->findChildren<QToolButton *>())
            if (button->accessibleName() == "Description" && button->isVisible())
                button->click();
        auto *bar = scroll->verticalScrollBar();
        int tested = 0;
        for (auto *panel : flow->findChildren<QTextBrowser *>()) {
            if (panel->accessibleName() != "Description" && panel->accessibleName() != "Comments")
                continue;
            auto *target = panel->viewport();
            QTRY_VERIFY(target->height() >= qCeil(panel->document()->size().height()));
            QTRY_COMPARE(panel->verticalScrollBar()->maximum(), 0);
            QTRY_COMPARE(flow->verticalScrollBar()->maximum(), 0);
            QTRY_VERIFY(bar->maximum() > target->mapTo(scroll->widget(), QPoint()).y());
            bar->setValue(target->mapTo(scroll->widget(), QPoint()).y());
            const auto point = QPoint(target->width() / 2, qMin(target->height(), scroll->viewport()->height()) / 2);
            QCOMPARE(f.window->childAt(target->mapTo(f.window.get(), point)), target);
            const auto before = bar->value();
            const auto playerY = f.views.player->mapTo(scroll->viewport(), QPoint()).y();
            const auto textY = target->mapTo(scroll->viewport(), point).y();
            auto wheel = [&](QPoint pixels, QPoint angle) {
#if __has_include(<QtTest/qtestwheel.h>)
                QTest::wheelEvent(f.window->windowHandle(), target->mapTo(f.window.get(), point), angle, pixels);
#else
                QWheelEvent event(point, target->mapToGlobal(point), pixels, angle,
                                  Qt::NoButton, Qt::NoModifier, Qt::NoScrollPhase, false);
                QSpontaneKeyEvent::setSpontaneous(&event);
                qApp->notify(target, &event);
#endif
            };
            wheel({}, {0, -120});
            QTRY_VERIFY(bar->value() > before);
            const int moved = bar->value() - before;
            QCOMPARE(f.views.player->mapTo(scroll->viewport(), QPoint()).y(), playerY - moved);
            QCOMPARE(target->mapTo(scroll->viewport(), point).y(), textY - moved);
            wheel({0, 17}, {});
            QCOMPARE(bar->value(), before + moved - 17);
            QCOMPARE(flow->verticalScrollBar()->value(), 0);
            QCOMPARE(panel->verticalScrollBar()->value(), 0);
            ++tested;
        }
        QCOMPARE(tested, 2);
        QCOMPARE(queries.size(), 1);
    }

    void watchReservesSpaceForDiscussionWithoutShrinkingOnResolution() {
        Fixture f;
        f.window->resize(1366, 768);
        QSignalSpy resolves(&f.app, &App::resolveRequested);
        auto item = video("watch000011");
        item.instanceId = "fixture";
        f.app.play(item);
        QTRY_COMPARE(resolves.size(), 1);
        auto *details = f.window->findChild<Details *>();
        QTRY_VERIFY(details->isVisible());
        QApplication::processEvents();
        const auto loading = f.views.player->height();
        Source source;
        source.item = item;
        source.item.description = QString("Watch description\n").repeated(12);
        source.url = QUrl("https://fixture.invalid/stream");
        emit f.app.resolved(resolves.first().first().toULongLong(), source);
        QApplication::processEvents();
        QCOMPARE(f.views.player->height(), loading);
        for (const auto &size : {QSize(1366, 768), QSize(1280, 800), QSize(1920, 1080)}) {
            f.window->resize(size);
            QApplication::processEvents();
            auto *scroll = f.window->findChild<QScrollArea *>("watchScroll");
            QVERIFY(scroll);
            QCOMPARE(f.views.player->width(), scroll->viewport()->width());
            QVERIFY(f.views.player->height() >= scroll->viewport()->height() * 3 / 4);
            QVERIFY(f.views.player->height() < scroll->viewport()->height());
            QVERIFY(details->height() >= details->watchBody()->minimumSizeHint().height());
        }
    }

    void watchCornersResizeBothPanes_data() {
        QTest::addColumn<bool>("rtl");
        QTest::newRow("left to right") << false;
        QTest::newRow("right to left") << true;
    }

    void watchCornersResizeBothPanes() {
        QFETCH(bool, rtl);
        Fixture f;
        f.window->setLayoutDirection(rtl ? Qt::RightToLeft : Qt::LeftToRight);
        f.window->resize(1280, 800);
        auto *timeline = new QHBoxLayout(f.views.player);
        timeline->setObjectName("watchTimeline");
        timeline->addStretch();
        QSignalSpy resolves(&f.app, &App::resolveRequested);
        Source source;
        source.item = video("watch000012");
        source.item.instanceId = "fixture";
        source.url = QUrl("https://fixture.invalid/stream");
        source.extra["recommendations"] = QJsonArray{video("watch000013").toJson()};
        f.app.play(source.item);
        QTRY_COMPARE(resolves.size(), 1);
        emit f.app.windowRequested("theater");
        auto *left = f.views.player->findChild<QWidget *>("watchResizeLeft");
        auto *right = f.views.player->findChild<QWidget *>("watchResizeRight");
        QVERIFY(left && right);
        QTRY_VERIFY(left->isVisible() && right->isVisible());
        QTRY_VERIFY(left->x() < right->x());
        const int height = f.views.player->height();
        emit f.app.resolved(resolves.first().first().toULongLong(), source);
        auto *toggle = f.window->findChild<QToolButton *>("toggleRelated");
        auto *row = f.window->findChild<QSplitter *>("watchColumns");
        QTRY_VERIFY(toggle && toggle->isVisible() && row);
        QCOMPARE(f.views.player->height(), height);
        const auto original = f.views.player->size();
        QTest::keyClick(right, Qt::Key_Up);
        QVERIFY(f.views.player->height() < original.height());
        QTest::keyClick(right, Qt::Key_Home);
        QTRY_COMPARE(f.views.player->size(), original);
        const auto drag = [](QWidget *grip, QPoint delta) {
            const auto start = grip->rect().center();
            const auto end = grip->mapToGlobal(start) + delta;
            QTest::mousePress(grip, Qt::LeftButton, {}, start);
            QTest::mouseMove(grip, start + delta);
            QTest::mouseRelease(grip, Qt::LeftButton, {}, grip->mapFromGlobal(end));
        };
        drag(right, {-72, -94});
        QTRY_COMPARE(f.views.player->size(), original - QSize(72, 94));
        drag(left, {-36, 44});
        QTRY_COMPARE(f.views.player->size(), original - QSize(36, 50));
        const auto adjusted = f.views.player->size();
        emit f.app.windowRequested("theater");
        QTRY_VERIFY(!left->isVisible() && !right->isVisible());
        emit f.app.windowRequested("theater");
        QTRY_VERIFY(left->isVisible() && right->isVisible());
        QTRY_COMPARE(f.views.player->size(), adjusted);
        QTest::mouseDClick(left, Qt::LeftButton);
        QTRY_COMPARE(f.views.player->size(), original);
        toggle->click();
        QTRY_COMPARE(row->sizes().last(), 0);
        drag(right, {0, 32});
        QCOMPARE(row->sizes().last(), 0);
        QCOMPARE(f.views.player->height(), height + 32);
        toggle->click();
        QTRY_COMPARE(f.views.player->width(), original.width());
        drag(left, {1500, 1000});
        QVERIFY(f.views.player->width() >= 464);
        auto *details = f.window->findChild<Details *>();
        QVERIFY(details->height() >= 4 * details->fontMetrics().lineSpacing());
        drag(right, {0, -1000});
        QVERIFY(f.views.player->height() > 0 && f.views.player->height() < height);
        QTest::mouseDClick(right, Qt::LeftButton);
        QTRY_COMPARE(f.views.player->size(), original);
        emit f.app.windowRequested("back");
        QVERIFY(left->isHidden() && right->isHidden());
    }

    void watchCornerTouchUsesWindowCoordinates() {
        Fixture f;
        f.window->resize(800, 600);
        auto *timeline = new QHBoxLayout(f.views.player);
        timeline->setObjectName("watchTimeline");
        timeline->addStretch();
        f.watch("watch000014");
        emit f.app.windowRequested("theater");
        auto *grip = f.views.player->findChild<QWidget *>("watchResizeRight");
        QTRY_VERIFY(grip && grip->isVisible());
        const auto original = f.views.player->size();
        const auto start = grip->mapTo(f.window.get(), grip->rect().center());
        const auto end = start - QPoint(48, 60);
        auto touch = QTest::touchEvent(f.window.get(), QTest::createTouchDevice(), false);
        touch.press(0, start, f.window.get()).commit();
        touch.move(0, end, f.window.get()).commit();
        touch.release(0, end, f.window.get()).commit();
        QTRY_COMPARE(f.views.player->size(), original - QSize(0, 60));
        f.window->resize(640, 430);
        QTRY_COMPARE(f.window->size(), QSize(640, 430));
        auto *details = f.window->findChild<Details *>();
        QVERIFY(details->height() >= 4 * details->fontMetrics().lineSpacing());
        f.window->resize(800, 600);
        QTRY_COMPARE(f.views.player->size(), original - QSize(0, 60));
    }
};

QTEST_MAIN(MainWindowTest)
#include "MainWindowTest.moc"
