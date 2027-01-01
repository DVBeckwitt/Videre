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
#include <QInputDialog>
#include <QJsonArray>
#include <QLabel>
#include <QLineEdit>
#include <QListView>
#include <QMainWindow>
#include <QPointer>
#include <QPushButton>
#include <QScreen>
#include <QSignalSpy>
#include <QSpinBox>
#include <QStackedWidget>
#include <QTabWidget>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>
#include <QToolButton>
#include <utility>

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
    Views views{new QWidget, new QWidget, new QWidget, new FakeLibrary, new QWidget, new QWidget};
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
};

}

class MainWindowTest : public QObject {
    Q_OBJECT
private slots:
    void videoSelectionPlaysOnceAndKeepsWatchContext() {
        Fixture f;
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
        f.app.navigate(Page::Details, item);
        QVERIFY(f.views.player->isVisible() && details->isVisible());
        const auto playerOrigin = f.views.player->mapTo(f.window.get(), QPoint());
        QVERIFY(details->mapTo(f.window.get(), QPoint()).y() >= playerOrigin.y() + f.views.player->height());
        for (auto *tab : details->findChildren<QTabWidget *>())
            QVERIFY(!tab->isVisible());
        auto *pane = details->relatedPane();
        QTRY_VERIFY(pane->isVisible() && !details->isAncestorOf(pane));
        QCOMPARE(pane->width(), 360);
        QVERIFY(pane->mapTo(f.window.get(), QPoint()).x() >= playerOrigin.x() + f.views.player->width());
        auto *results = pane->findChild<QListView *>("catalogResults");
        QVERIFY(results);
        QCOMPARE(results->model()->rowCount(), 1);
        QCOMPARE(results->model()->index(0, 0).data().toString(), related.title);
        f.window->resize(640, 430);
        QTRY_VERIFY(details->isAncestorOf(pane) && pane->isVisible());
        QCOMPARE(f.window->size(), QSize(640, 430));
        QVERIFY(f.views.player->height() > 0);
        QVERIFY(details->height() >= 4 * details->fontMetrics().lineSpacing());
        f.window->resize(1280, 800);
        QTRY_VERIFY(pane->isVisible() && !details->isAncestorOf(pane));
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

        emit details->activated(related);
        QTRY_COMPARE(resolves.size(), 2);
        QCOMPARE(f.app.state().item.id, related.id);
        QVERIFY(!details->isVisible());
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
        f.app.notice("Generated confirmation message");
        QApplication::processEvents();
        QVERIFY(notice->height() >= notice->heightForWidth(notice->width()));
        QVERIFY(notice->parentWidget()->height() < f.stack->height());
        QCOMPARE(f.stack->geometry(), before);
        f.app.notice({});
        QTRY_VERIFY(!notice->isVisible());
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
        Views views{new QWidget, new QWidget, new QWidget, new FakeLibrary, new QWidget, new QWidget};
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

    void betaBadgeStaysVisibleWhenSidebarCollapses() {
        Fixture f;
        auto *sidebar = f.window->findChild<Sidebar *>();
        auto *badge = f.window->findChild<QLabel *>("betaBadge");
        QVERIFY(sidebar && badge);
        QCOMPARE(badge->text(), QStringLiteral("BETA"));
        QVERIFY(f.window->windowTitle().contains("Beta", Qt::CaseInsensitive));
        for (int width : {1280, 640, 1280}) {
            f.window->resize(width, 480);
            QTRY_COMPARE(sidebar->isCompact(), width == 640);
            QTRY_VERIFY(badge->isVisible() && badge->width() >= badge->sizeHint().width());
            QTRY_COMPARE(badge->visibleRegion().boundingRect(), badge->rect());
            QVERIFY(badge->mapTo(f.window.get(), badge->rect().bottomLeft()).y()
                    < f.stack->mapTo(f.window.get(), QPoint()).y());
        }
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
            QCOMPARE(sidebar->isCompact(), size.width() == 640);
            QVERIFY(f.field->width() > 100);
            if (size.width() == 640) {
                auto *toggle = sidebar->findChild<QToolButton *>("toggleSidebar");
                QVERIFY(toggle);
                toggle->click();
                QVERIFY(!sidebar->isCompact());
                QCOMPARE(f.window->size(), size);
                toggle->click();
                QVERIFY(sidebar->isCompact());
            }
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
        QVERIFY(!sidebar->isCompact());
        const auto original = store.profileId();
        QVERIFY(store.switchProfile(store.addProfile("Another profile")));
        QVERIFY(home->isVisible() && home->isChecked());
        QVERIFY(store.switchProfile(original));
        QCOMPARE(stack->currentWidget(), views.localMusic);
        QVERIFY(!home->isVisible());
        QApplication::processEvents();
        QVERIFY(queries.isEmpty());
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
        QCOMPARE(feed->text(), "Feed");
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

        playlist.id = "PLremote";
        playlist.extra = {};
        f.app.navigate(Page::Details, playlist);
        QTRY_COMPARE(queries.size(), 1);
        const auto query = queries.first().last().value<Query>();
        QCOMPARE(query.type, QueryType::Playlist);
        QCOMPARE(query.id, playlist.id);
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
        f.store.setSetting("musicSections", QStringList{"playlists"});
        auto *folk = bar->findChild<QPushButton *>("discoveryChoice-0");
        auto *mix = bar->findChild<QPushButton *>("discoveryChoice-1");
        QVERIFY(folk && mix);
        QCOMPARE(folk->text(), "Playlist · Folk");
        QCOMPARE(mix->text(), "Playlist · Mix");
        QVERIFY(!bar->findChild<QPushButton *>("discoveryChoice-2"));
        folk->click();
        auto *music = f.window->findChild<QToolButton *>("musicScope");
        QVERIFY(music && music->isChecked());
        auto *list = f.catalog->findChild<QListView *>("catalogResults");
        QVERIFY(list);
        QCOMPARE(list->model()->rowCount(), 1);
        QCOMPARE(list->model()->index(0, 0).data().toString(), "Video acoustic");
        emit f.app.windowRequested("back");
        QVERIFY(bar->isVisible());
        f.store.setSetting("incognito", true);
        QVERIFY(!bar->isVisible());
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
        auto *music = f.window->findChild<QToolButton *>("musicScope");
        QVERIFY(music && music->isChecked());
        list.extra["music"] = false;
        emit f.catalog->activated(list);
        QTRY_COMPARE(queries.size(), 1);
        QVERIFY(!qvariant_cast<Query>(queries.takeFirst().last()).options.value("music").toBool());
        QVERIFY(!music->isChecked());
        emit f.app.windowRequested("back");
        QTRY_COMPARE(queries.size(), 1);
        QVERIFY(qvariant_cast<Query>(queries.takeFirst().last()).options.value("music").toBool());
        QVERIFY(music->isChecked());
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

    void musicToolsRetainTheirPlaylistAndRecording() {
        Fixture f;
        QSignalSpy windows(&f.app, &App::windowRequested);
        QSignalSpy lists(&f.app, &App::playlistToolsRequested);
        QSignalSpy ratings(&f.app, &App::musicRatingRequested);
        f.app.navigate(Page::Music);
        for (const QString id : {"music-stats", "music-charts", "saved-queues", "shared-queue"}) {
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
};

QTEST_MAIN(MainWindowTest)
#include "MainWindowTest.moc"
