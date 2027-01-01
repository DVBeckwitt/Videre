#include "Navigation.h"
#include "Theme.h"
#include "core/app.h"

#include <QAbstractItemView>
#include <QAction>
#include <QApplication>
#include <QJsonArray>
#include <QTemporaryDir>
#include <QTimer>
#include <QHBoxLayout>
#include <QLineEdit>
#include <QLabel>
#include <QScrollArea>
#include <QScrollBar>
#include <QScroller>
#include <QSignalSpy>
#include <QTest>
#include <QToolButton>
#include <QToolTip>
#include <QVariantAnimation>

using namespace videre;

class NavigationTest : public QObject {
    Q_OBJECT

private slots:
    void compactSidebarShowsRouteNamesOnHoverAndFocus() {
        applyTheme("dark");
        Sidebar side;
        side.resize(side.width(), 760);
        side.show();
        QVERIFY(QTest::qWaitForWindowActive(&side));
        auto *home = side.findChild<QToolButton *>("nav-home");
        auto *music = side.findChild<QToolButton *>("nav-music");
        QVERIFY(home && music);
        QVERIFY(side.isCompact());
        QCOMPARE(side.width(), 64);
        const auto bounds = home->geometry();
        QVERIFY(home->text().isEmpty() && music->text().isEmpty());
        QTest::mouseMove(home);
        QCOMPARE(QToolTip::text(), home->toolTip());
        QVERIFY(QToolTip::text().contains(home->accessibleName()));
        music->setFocus(Qt::TabFocusReason);
        QCOMPARE(QToolTip::text(), music->toolTip());
        QVERIFY(QToolTip::text().contains(music->accessibleName()));
        QCOMPARE(home->geometry(), bounds);
        QCOMPARE(side.width(), 64);
        side.hide();
        QTRY_VERIFY(!QToolTip::isVisible());
    }

    void musicShortcutsRespectSavedOrderAndNavigation() {
        applyTheme("dark");
        Sidebar side;
        side.resize(side.width(), 650);
        side.show();
        QVERIFY(QTest::qWaitForWindowActive(&side));
        QSignalSpy opened(&side, &Sidebar::musicActivated);
        QSignalSpy routed(&side, &Sidebar::activated);
        const QStringList names{"Quiet & loud", "Night: rain", "C", "D", "E", "F", "G"};
        const auto routes = side.visibleRoutes();
        const auto button = [&](const QString &id) {
            return side.findChild<QToolButton *>("musicNav-" + id);
        };
        const auto checked = [&] {
            int count = 0;
            for (auto *entry : side.findChildren<QToolButton *>())
                count += entry->isVisible() && entry->isChecked();
            return count;
        };
        side.setMusic("home", names, true);
        side.setCurrent("music");
        QCOMPARE(checked(), 1);
        auto *home = button("home");
        auto *library = button("library");
        auto *playlists = button("playlists");
        auto *repeat = button("onRepeat");
        auto *first = button("playlist-0");
        auto *second = button("playlist-1");
        QVERIFY(home && library && playlists && repeat && first && second);
        QTRY_VERIFY(first->isVisible() && first->y() > library->y());
        QCOMPARE(side.visibleRoutes(), routes);
        QCOMPARE(side.findChildren<QToolButton *>(QRegularExpression("^musicNav-playlist-[0-9]+$")).size(),
                 Sidebar::maxPlaylistShortcuts);
        QCOMPARE(first->accessibleName(), names.first());
        QVERIFY(first->text().isEmpty() && home->isChecked() && repeat->isVisible());
        library->setFocus(Qt::TabFocusReason);
        QTest::keyClick(library, Qt::Key_Tab);
        QCOMPARE(QApplication::focusWidget(), playlists);
        QTest::keyClick(playlists, Qt::Key_Return);
        QCOMPARE(opened.takeFirst().first().toString(), "playlists");
        QCOMPARE(checked(), 1);
        QVERIFY(home->isChecked());
        QTest::mouseClick(second, Qt::LeftButton);
        QCOMPARE(opened.takeFirst().first().toString(), "playlist:Night: rain");
        side.setMusic("playlist:Night: rain", names, false);
        side.setCurrent("playlists");
        QCOMPARE(checked(), 1);
        QVERIFY(second->isChecked() && !home->isChecked() && repeat->isHidden());
        side.setRoutes({"favorites", "home"}, {"feed"});
        auto *favorites = side.findChild<QToolButton *>("nav-favorites");
        QVERIFY(favorites);
        QTRY_VERIFY(favorites->y() > first->y());
        side.setCompact(false);
        QCOMPARE(first->text(), names.first());
        QVERIFY(first->shortcut().isEmpty());
        side.setCompact(true);
        QTest::mousePress(first, Qt::LeftButton);
        side.setMusic("library", {"Renamed"}, false);
        QTest::mouseRelease(first, Qt::LeftButton);
        QVERIFY(opened.isEmpty());
        QTest::mousePress(first, Qt::LeftButton);
        QTest::mouseMove(first, QPoint(first->width() + 1, first->height() / 2));
        side.setMusic("library", {"Replacement"}, false);
        QTest::mouseMove(first, first->rect().center());
        QTest::mouseRelease(first, Qt::LeftButton);
        QVERIFY(opened.isEmpty());
        QVERIFY(library->isChecked() && second->isHidden() && second->accessibleName().isEmpty());
        QCOMPARE(first->accessibleName(), "Replacement");
        QTest::keyClick(first, Qt::Key_Space);
        QCOMPARE(opened.takeFirst().first().toString(), "playlist:Replacement");
        first->setFocus(Qt::TabFocusReason);
        QCOMPARE(QToolTip::text(), first->toolTip());
        QVERIFY(first->toolTip().startsWith("Replacement"));
        side.setMusic({}, {}, false);
        side.setCurrent("favorites");
        QCOMPARE(checked(), 1);
        QVERIFY(favorites->isChecked());
        QTRY_VERIFY(!QToolTip::text().startsWith("Replacement"));
        QVERIFY(home->isHidden() && first->isHidden() && first->accessibleName().isEmpty());
        QVERIFY(routed.isEmpty());
        QTest::mouseClick(favorites, Qt::LeftButton);
        QCOMPARE(routed.takeFirst().first().toString(), "favorites");
    }

    void musicRefreshPreservesSidebarScrollAndSelection() {
        Sidebar side;
        side.resize(side.width(), 310);
        const QStringList playlists{"A", "B", "C", "D", "E", "F"};
        side.setMusic("home", playlists, true);
        side.show();
        auto *scroll = side.findChild<QScrollArea *>("sidebarScroll");
        auto *explore = side.findChild<QToolButton *>("musicNav-explore");
        QVERIFY(scroll && explore);
        auto *bar = scroll->verticalScrollBar();
        QTRY_VERIFY(bar->maximum() > 0);
        bar->setValue(bar->maximum());
        const auto position = bar->value();
        QSignalSpy moved(bar, &QScrollBar::valueChanged);
        side.setMusic("home", playlists, true);
        QCOMPARE(bar->value(), position);
        QVERIFY(moved.isEmpty());
        side.setMusic("explore", playlists, true);
        QVERIFY(explore->isChecked());
        QVERIFY(bar->value() < position);
        auto *viewport = scroll->viewport();
        QVERIFY(viewport->rect().contains(explore->mapTo(viewport, explore->rect().center())));
    }

    void musicRailFiltersVideoAndRestoresCustomShortcuts() {
        Sidebar side;
        side.setRoutes({"downloads", "library"}, {"home", "history"});
        const auto saved = side.visibleRoutes();
        side.show();
        auto *toggle = side.findChild<QToolButton *>("toggleSidebar");
        auto *downloads = side.findChild<QToolButton *>("nav-downloads");
        auto *trending = side.findChild<QToolButton *>("nav-trending");
        QVERIFY(toggle && downloads && trending);
        const auto videoMenu = toggle->accessibleName();
        side.setMusic("library", {"Evening"}, true);
        QSignalSpy routes(&side, &Sidebar::activated);
        QSignalSpy music(&side, &Sidebar::musicActivated);
        QCOMPARE(side.visibleRoutes(), saved);
        for (const auto &route : saved) {
            auto *button = side.findChild<QToolButton *>("nav-" + route);
            QVERIFY(button);
            const QStringList shared{"downloads", "favorites", "podcasts"};
            QCOMPARE(button->isVisible(), shared.contains(route));
        }
        QVERIFY(toggle->accessibleName() != videoMenu);
        QVERIFY(downloads->toolTip().contains("Ctrl+1"));
        auto *library = side.findChild<QToolButton *>("musicNav-library");
        QVERIFY(library && library->isVisible() && library->toolTip().contains("Ctrl+2"));
        side.hide();
        side.activateShortcut(0);
        QCOMPARE(routes.takeFirst().first().toString(), "downloads");
        side.activateShortcut(1);
        QCOMPARE(music.takeFirst().first().toString(), "library");
        side.show();
        QStringList defaults;
        for (const auto &[id, label] : Sidebar::routeChoices())
            defaults.append(id);
        side.setRoutes(defaults, {});
        side.activateShortcut(1);
        QCOMPARE(music.takeFirst().first().toString(), "explore");
        side.setRoutes({"home", "downloads", "music"}, {"home"});
        side.activateShortcut(0);
        QCOMPARE(routes.takeFirst().first().toString(), "downloads");
        side.activateShortcut(1);
        QCOMPARE(music.takeFirst().first().toString(), "home");
        side.setRoutes({}, {"library", "playlists"});
        QVERIFY(library->isHidden());
        QVERIFY(side.findChild<QToolButton *>("musicNav-playlists")->isHidden());
        QVERIFY(side.findChild<QToolButton *>("musicNav-playlist-0")->isHidden());
        side.activateShortcut(0);
        QCOMPARE(music.takeFirst().first().toString(), "home");
        side.setMusic("music-search", {}, false);
        QVERIFY(side.findChild<QToolButton *>("musicNav-onRepeat")->isHidden());
        side.setMusic({}, {}, false);
        QVERIFY(trending->isVisible());
        QCOMPARE(toggle->accessibleName(), videoMenu);
        side.activateShortcut(0);
        QCOMPARE(routes.takeFirst().first().toString(), "home");
    }

    void routesAndScrolling() {
        applyTheme("dark");
        Sidebar side;
        side.resize(218, 350);
        side.show();
        QSignalSpy selected(&side, &Sidebar::activated);
        QSignalSpy toggled(&side, &Sidebar::toggleRequested);
        auto *scroll = side.findChild<QScrollArea *>();
        auto *settings = side.findChild<QToolButton *>("nav-settings");
        auto *toggle = side.findChild<QToolButton *>("toggleSidebar");
        QVERIFY(scroll && settings && toggle);
        QVERIFY(Sidebar::route(-1).isEmpty());
        QVERIFY(Sidebar::route(13).isEmpty());
        for (bool compact : {false, true, false}) {
            side.setCompact(compact);
            QCOMPARE(side.isCompact(), compact);
            QCOMPARE(side.width(), compact ? 64 : 218);
            QTRY_VERIFY(scroll->verticalScrollBar()->maximum() > 0);
            QVERIFY(settings->isVisible());
            QVERIFY(settings->geometry().bottom() < side.height());
            QTest::mouseClick(toggle, Qt::LeftButton);
            for (int index = 0; index < 13; ++index) {
                const auto route = Sidebar::route(index);
                auto *button = side.findChild<QToolButton *>("nav-" + route);
                QVERIFY(button);
                side.setCurrent(route);
                if (button != settings) {
                    auto *viewport = scroll->viewport();
                    QTRY_VERIFY(viewport->rect().contains(button->mapTo(viewport, button->rect().center())));
                }
                QCOMPARE(button->text().isEmpty(), compact);
                QVERIFY(!button->accessibleName().isEmpty());
                if (route == "feed" || route == "subscriptions") {
                    const auto name = route == "feed" ? QStringLiteral("Subscriptions") : QStringLiteral("Channels");
                    QCOMPARE(button->accessibleName(), name);
                    QCOMPARE(button->text(), compact ? QString() : name);
                    QVERIFY(button->toolTip().startsWith(name));
                }
                QTest::mouseClick(button, Qt::LeftButton);
                QVERIFY(button->isChecked());
                QCOMPARE(selected.takeFirst().at(0).toString(), route);
            }
        }
        QCOMPARE(toggled.size(), 3);
    }

    void swipeScrollsWithoutActivatingRoute() {
        applyTheme("dark");
        Sidebar side;
        side.resize(218, 350);
        side.show();
        QVERIFY(QTest::qWaitForWindowExposed(&side));
        auto *scroll = side.findChild<QScrollArea *>("sidebarScroll");
        QVERIFY(scroll);
        auto *viewport = scroll->viewport();
        auto *bar = scroll->verticalScrollBar();
        QTRY_VERIFY(bar->maximum() > 0);
        bar->setValue(0);
        QSignalSpy selected(&side, &Sidebar::activated);
        const QPoint start(viewport->width() / 2, viewport->height() * 3 / 4);
        const QPoint end(start.x(), viewport->height() / 4);
        auto touch = QTest::touchEvent(viewport, QTest::createTouchDevice(), false);
        touch.press(0, start, viewport).commit();
        touch.move(0, (start + end) / 2, viewport).commit();
        touch.move(0, end, viewport).commit();
        QTRY_VERIFY(bar->value() > 0);
        touch.release(0, end, viewport).commit();
        QScroller::scroller(viewport)->stop();
        QVERIFY(selected.isEmpty());
        side.setCurrent("home");
        auto *home = side.findChild<QToolButton *>("nav-home");
        QVERIFY(home);
        QTest::mouseClick(home, Qt::LeftButton);
        QCOMPARE(selected.size(), 1);
        QCOMPARE(selected.first().first().toString(), "home");
    }

    void sidebarSectionsAndTouchTargets() {
        applyTheme("dark");
        Sidebar side;
        auto *brand = side.findChild<QToolButton *>("sidebarBrand");
        QSignalSpy home(&side, &Sidebar::homeRequested);
        side.setCompact(false);
        side.resize(218, 768);
        side.show();
        QApplication::processEvents();
        QVERIFY(brand && brand->isVisible());
        QCOMPARE(brand->toolTip(), "Home");
        QTest::mouseClick(brand, Qt::LeftButton);
        QCOMPARE(home.size(), 1);
        QVERIFY(!brand->hasFocus());
        const auto headings = side.findChildren<QLabel *>("sidebarSection");
        QCOMPARE(headings.size(), 3);
        for (const auto *heading : headings) {
            QVERIFY(heading->isVisible());
            QVERIFY(heading->contentsRect().width() >= heading->fontMetrics().horizontalAdvance(heading->text()));
        }
        for (const auto &route : side.visibleRoutes()) {
            auto *button = side.findChild<QToolButton *>("nav-" + route);
            QVERIFY(button && button->isVisible());
            QVERIFY(button->height() >= 40);
            QVERIFY(button->width() >= button->sizeHint().width());
        }
        side.setCompact(true);
        QVERIFY(brand->isHidden());
        for (const auto *heading : headings)
            QVERIFY(heading->isHidden());
        side.setCompact(false);
        side.setRoutes({}, {"music", "library", "podcasts"});
        for (const auto *heading : headings)
            QCOMPARE(heading->isVisible(), heading->text() != "Listen");
    }

    void compactSidebarSettlesBeforeFirstPaint() {
        QWidget window;
        QHBoxLayout row(&window);
        row.setContentsMargins(0, 0, 0, 0);
        Sidebar side;
        row.addWidget(&side);
        row.addStretch();
        auto *home = side.findChild<QToolButton *>("nav-home");
        auto *scroll = side.findChild<QScrollArea *>("sidebarScroll");
        QVERIFY(home && scroll);
        side.setCompact(true);
        window.resize(906, 620);
        window.show();
        QApplication::processEvents();
        const auto compactHome = home->geometry();
        const auto compactViewport = scroll->viewport()->geometry();
        const bool compactScrollbar = scroll->verticalScrollBar()->isVisible();
        window.resize(1280, 800);
        side.setCompact(false);
        QApplication::processEvents();
        window.resize(906, 620);
        side.setCompact(true);
        side.layout()->activate();
        row.activate();
        QCOMPARE(home->geometry(), compactHome);
        QCOMPARE(scroll->viewport()->geometry(), compactViewport);
        QCOMPARE(scroll->verticalScrollBar()->isVisible(), compactScrollbar);
    }

    void navigationFeedbackReversesAndRespectsReducedMotion() {
        applyTheme("dark");
        Sidebar side;
        side.setCompact(false);
        auto *music = side.findChild<QToolButton *>("nav-music");
        QVERIFY(music);
        side.resize(218, 800);
        side.show();
        const auto bounds = music->geometry();
        const auto fill = [&] {
            const auto image = music->grab().toImage();
            return image.pixelColor(qRound(6 * image.devicePixelRatio()), image.height() / 2);
        };
        const auto base = fill();
        side.setCurrent("music");
        if (feedbackDuration(music) > 0) {
            auto *fade = music->findChild<QVariantAnimation *>();
            QVERIFY(fade);
            QCOMPARE(fade->state(), QAbstractAnimation::Running);
            fade->setCurrentTime(fade->duration() / 2);
            const auto middle = fill();
            QVERIFY(middle != base);
            side.setCurrent("home");
            QCOMPARE(fill(), middle);
            QTRY_COMPARE(fade->state(), QAbstractAnimation::Stopped);
            QCOMPARE(fill(), base);
        }
        applyTheme("dark", "purple", false, true);
        QCOMPARE(feedbackDuration(music), 0);
        side.setCurrent("home");
        QCOMPARE(fill(), base);
        side.setCurrent("music");
        QVERIFY(fill() != base);
        QCOMPARE(music->geometry(), bounds);
        for (auto *fade : music->findChildren<QVariantAnimation *>())
            QCOMPARE(fade->state(), QAbstractAnimation::Stopped);
        applyTheme("dark");
    }

    void selectedSidebarTintFollowsSectionAndDirection_data() {
        QTest::addColumn<QString>("mode");
        QTest::addColumn<QString>("scheme");
        QTest::addColumn<bool>("compact");
        QTest::addColumn<bool>("rtl");
        QTest::newRow("dark") << QStringLiteral("dark") << QStringLiteral("purple") << false << false;
        QTest::newRow("light compact RTL") << QStringLiteral("light") << QStringLiteral("purple") << true << true;
        QTest::newRow("neutral") << QStringLiteral("dark") << QStringLiteral("neutral") << true << false;
        QTest::newRow("gruvbox") << QStringLiteral("light") << QStringLiteral("gruvbox") << false << true;
    }

    void selectedSidebarTintFollowsSectionAndDirection() {
        QFETCH(QString, mode);
        QFETCH(QString, scheme);
        QFETCH(bool, compact);
        QFETCH(bool, rtl);
        applyTheme(mode, scheme, false, true);
        Sidebar side;
        side.setLayoutDirection(rtl ? Qt::RightToLeft : Qt::LeftToRight);
        side.setCompact(compact);
        side.resize(side.width(), 800);
        side.show();
        side.setCurrent({});
        QSet<QRgb> tints;
        for (const auto &id : {"home", "music", "playlists"}) {
            auto *button = side.findChild<QToolButton *>(QStringLiteral("nav-") + id);
            QVERIFY(button);
            button->setAttribute(Qt::WA_UnderMouse, false);
            side.setCurrent(id);
            const auto image = button->grab().toImage();
            const int inset = qRound(8 * image.devicePixelRatio());
            const int trailing = rtl ? inset : image.width() - 1 - inset;
            const auto end = image.pixelColor(trailing, image.height() / 2);
            const auto start = image.pixelColor(image.width() - 1 - trailing, image.height() / 2);
            QVERIFY(mode == "dark" ? start.lightness() > end.lightness() : start.lightness() < end.lightness());
            tints.insert(end.rgb());
        }
        QCOMPARE(tints.size(), scheme == "purple" ? 3 : 1);
        applyTheme("dark");
    }

    void pointerReleasesFocusAndKeyboardKeepsIt() {
        Sidebar side;
        side.show();
        auto *music = side.findChild<QToolButton *>("nav-music");
        QVERIFY(music);
        QSignalSpy selected(&side, &Sidebar::activated);
        music->setFocus(Qt::TabFocusReason);
        QTRY_VERIFY(music->hasFocus());
        QTest::keyClick(music, Qt::Key_Return);
        QTest::keyClick(music, Qt::Key_Space);
        QCOMPARE(selected.size(), 2);
        QVERIFY(music->hasFocus());
        QTest::mouseClick(music, Qt::LeftButton);
        QCOMPARE(selected.size(), 3);
        QVERIFY(!music->hasFocus());
    }

    void customRoutesKeepTabAndShortcutOrder() {
        Sidebar side;
        side.resize(218, 350);
        side.show();
        side.setRoutes({"library", "missing", "music", "library", "settings"}, {"home", "settings"});
        const auto choices = Sidebar::routeChoices();
        QCOMPARE(choices.size(), 12);
        QCOMPARE(side.visibleRoutes().size(), 11);
        QCOMPARE(side.visibleRoutes().mid(0, 3), QStringList({"library", "music", "trending"}));
        auto *home = side.findChild<QToolButton *>("nav-home");
        auto *library = side.findChild<QToolButton *>("nav-library");
        auto *music = side.findChild<QToolButton *>("nav-music");
        auto *settings = side.findChild<QToolButton *>("nav-settings");
        QVERIFY(home && library && music && settings);
        for (bool compact : {false, true, false}) {
            side.setCompact(compact);
            QVERIFY(!home->isVisible());
            QVERIFY(settings->isVisible());
            QTRY_VERIFY(library->y() < music->y());
            QVERIFY(library->toolTip().contains("Ctrl+1"));
            QVERIFY(music->toolTip().contains("Ctrl+2"));
            library->setFocus(Qt::TabFocusReason);
            QTRY_VERIFY(library->hasFocus());
            QTest::keyClick(library, Qt::Key_Tab);
            QTRY_VERIFY(music->hasFocus());
        }
        side.setRoutes({}, {});
        QCOMPARE(side.visibleRoutes().first(), QStringLiteral("home"));
        QVERIFY(home->isVisible());
        QVERIFY(home->toolTip().contains("Ctrl+1"));
    }

    void modeButtonsFollowNavigationAndDoNotSubmitDrafts() {
        Header header;
        header.resize(1150, 70);
        header.setQuery("typed but not submitted");
        header.setSidebarHidden(true);
        header.show();
        QVERIFY(QTest::qWaitForWindowActive(&header));
        auto *video = header.findChild<QToolButton *>("modeVideo");
        auto *music = header.findChild<QToolButton *>("modeMusic");
        auto *menu = header.findChild<QToolButton *>("headerToggleSidebar");
        auto *query = header.findChild<QLineEdit *>("search");
        QVERIFY(video && music && menu && query);
        QSignalSpy requests(&header, &Header::modeRequested);
        QSignalSpy changes(&header, &Header::musicChanged);
        QSignalSpy searches(&header, &Header::searchRequested);
        QVERIFY(video->isChecked() && !music->isChecked());
        QCOMPARE(video->text(), "Video");
        QCOMPARE(music->text(), "Music");
        const auto videoMenu = menu->accessibleName();
        QTest::mouseClick(music, Qt::LeftButton);
        QCOMPARE(requests.takeFirst(), QVariantList({true}));
        QVERIFY(video->isChecked() && !music->isChecked());
        QVERIFY(changes.isEmpty());
        header.setMusic(true);
        header.setMusic(true);
        QVERIFY(!video->isChecked() && music->isChecked());
        QVERIFY(videoMenu != menu->accessibleName());
        QCOMPARE(menu->accessibleName(), menu->toolTip());
        QCOMPARE(changes.size(), 1);
        QVERIFY(requests.isEmpty());
        header.resize(480, 64);
        QTRY_VERIFY(video->text().isEmpty() && music->text().isEmpty());
        QCOMPARE(video->accessibleName(), "Video");
        QCOMPARE(music->accessibleName(), "Music");
        QVERIFY(!video->toolTip().isEmpty() && !music->toolTip().isEmpty());
        query->setFocus(Qt::ShortcutFocusReason);
        QTest::keyClick(query, Qt::Key_Tab);
        QCOMPARE(QApplication::focusWidget(), video);
        QTest::keyClick(video, Qt::Key_Tab);
        QCOMPARE(QApplication::focusWidget(), music);
        QTest::keyClick(music, Qt::Key_Return);
        QCOMPARE(requests.takeFirst(), QVariantList({true}));
        QTest::keyClick(music, Qt::Key_Backtab);
        QCOMPARE(QApplication::focusWidget(), video);
        QTest::keyClick(video, Qt::Key_Space);
        QCOMPARE(requests.takeFirst(), QVariantList({false}));
        header.setMusic(false);
        QVERIFY(video->isChecked() && !music->isChecked());
        QCOMPARE(menu->accessibleName(), videoMenu);
        QCOMPARE(query->text(), "typed but not submitted");
        QVERIFY(searches.isEmpty());
    }

    void hiddenSidebarMovesMenuAndBrandIntoTheHeader() {
        QTemporaryDir root;
        Store store(root.path());
        App app(store);
        Header header;
        header.enableVoiceInput(app);
        header.setBackEnabled(true);
        header.setProfile(QString(160, 'P'));
        header.setQuery("draft");
        header.resize(640, 64);
        header.show();
        QVERIFY(QTest::qWaitForWindowActive(&header));
        QSignalSpy toggle(&header, &Header::toggleSidebarRequested);
        QSignalSpy home(&header, &Header::homeRequested);
        auto *menu = header.findChild<QToolButton *>("headerToggleSidebar");
        auto *brand = header.findChild<QToolButton *>("headerBrand");
        auto *search = header.findChild<QLineEdit *>("search");
        auto *back = header.findChild<QToolButton *>("back");
        QVERIFY(menu && brand && search && back);
        QVERIFY(!brand->findChild<QLabel *>("betaBadge"));
        auto *modes = header.findChild<QWidget *>("modeSwitch");
        QVERIFY(modes && !brand->isVisible() && !menu->isVisible());
        header.setSidebarHidden(true);
        for (auto direction : {Qt::LeftToRight, Qt::RightToLeft}) {
            header.setLayoutDirection(direction);
            for (int width : {640, 480, 1200, 640}) {
                header.resize(width, 64);
                QApplication::processEvents();
                QCOMPARE(header.width(), width);
                QVERIFY(menu->isVisible() && !menu->accessibleName().isEmpty());
                QCOMPARE(brand->isVisible(), width >= 600);
                if (brand->isVisible()) {
                    QVERIFY(header.rect().contains(brand->geometry()));
                    QVERIFY(brand->width() >= brand->sizeHint().width());
                    QVERIFY(!menu->geometry().intersects(brand->geometry()));
                }
                QVERIFY(header.rect().contains(menu->geometry()));
                QVERIFY(modes->isVisible() && header.rect().contains(modes->geometry()));
                QVERIFY(!modes->geometry().intersects(search->geometry()));
                QVERIFY(search->width() >= 150);
                QCOMPARE(search->text(), "draft");
            }
        }
        menu->setFocus(Qt::TabFocusReason);
        QTest::keyClick(menu, Qt::Key_Return);
        QCOMPARE(toggle.size(), 1);
        QTest::keyClick(menu, Qt::Key_Tab);
        QCOMPARE(QApplication::focusWidget(), brand);
        QCOMPARE(brand->toolTip(), "Home");
        QTest::keyClick(brand, Qt::Key_Return);
        QCOMPARE(home.size(), 1);
        header.setMusic(true);
        QCOMPARE(brand->toolTip(), "Music home");
        QVERIFY(brand->accessibleName().contains(brand->toolTip()));
        QTest::keyClick(brand, Qt::Key_Space);
        QCOMPARE(home.size(), 2);
        QVERIFY(brand->hasFocus());
        QTest::keyClick(brand, Qt::Key_Tab);
        QCOMPARE(QApplication::focusWidget(), back);
        QTest::keyClick(back, Qt::Key_Tab);
        QCOMPARE(QApplication::focusWidget(), search);
        header.setSidebarHidden(false);
        QVERIFY(menu->isHidden() && brand->isHidden());
        QCOMPARE(search->text(), "draft");
    }

    void searchScopesAndControls() {
        Header header;
        header.resize(960, 60);
        header.show();
        QSignalSpy searches(&header, &Header::searchRequested);
        QSignalSpy back(&header, &Header::backRequested);
        QSignalSpy profiles(&header, &Header::profileRequested);
        auto *search = header.findChild<QLineEdit *>("search");
        QVERIFY(!header.findChild<QToolButton *>("watchScope"));
        QVERIFY(!header.findChild<QToolButton *>("musicScope"));
        auto *profile = header.findChild<QToolButton *>("profile");
        QVERIFY(!header.findChild<QToolButton *>("shortcuts"));
        auto *previous = header.findChild<QToolButton *>("back");
        QVERIFY(search && profile && previous);
        QVERIFY(!header.isMusic());
        QCOMPARE(search->accessibleName(), "Search videos");
        QVERIFY(!previous->isEnabled());
        header.setBackEnabled(true);
        header.setProfile("Test &profile <1>");
        QCOMPARE(profile->text(), QStringLiteral("Test &profile <1>"));
        QCOMPARE(profile->toolTip(), QStringLiteral("<qt>Test &amp;profile &lt;1&gt;</qt>"));
        QVERIFY(profile->shortcut().isEmpty());
        previous->setFocus();
        QTest::keyClick(previous, Qt::Key_Tab);
        QTRY_VERIFY(search->hasFocus());
        header.setMusic(true);
        QVERIFY(header.isMusic());
        QCOMPARE(search->accessibleName(), "Search music");
        header.setQuery("  sample  ");
        header.focusSearch();
        QTRY_VERIFY(search->hasFocus());
        QCOMPARE(search->selectedText(), QStringLiteral("  sample  "));
        QTest::keyClick(search, Qt::Key_Return);
        QCOMPARE(searches.takeFirst(), QVariantList({"sample", true}));
        header.setMusic(false);
        QVERIFY(!header.isMusic());
        QCOMPARE(search->accessibleName(), "Search videos");
        QVERIFY(searches.isEmpty());
        QTest::keyClick(search, Qt::Key_Return);
        QCOMPARE(searches.takeFirst(), QVariantList({"sample", false}));
        auto *searchAction = header.findChild<QAction *>("submitSearch");
        QVERIFY(searchAction);
        searchAction->trigger();
        QCOMPARE(searches.takeFirst(), QVariantList({"sample", false}));
        header.setMusic(true);
        QVERIFY(header.isMusic());
        QCOMPARE(searches.size(), 0);
        header.setQuery("    ");
        QTest::keyClick(search, Qt::Key_Return);
        QCOMPARE(searches.size(), 0);
        QTest::mouseClick(profile, Qt::LeftButton);
        QTest::mouseClick(previous, Qt::LeftButton);
        QCOMPARE(profiles.size(), 1);
        QCOMPARE(back.size(), 1);
    }

    void compactHeaderRetainsTypedText() {
        QWidget window;
        auto *row = new QHBoxLayout(&window);
        row->setContentsMargins(0, 0, 0, 0);
        auto *side = new Sidebar(&window);
        auto *header = new Header(&window);
        auto *field = header->findChild<QLineEdit *>();
        auto *profile = header->findChild<QToolButton *>("profile");
        QVERIFY(profile && field);
        row->addWidget(side);
        row->addWidget(header, 1, Qt::AlignTop);
        header->setProfile(QString(180, 'W'));
        header->setMusic(true);
        header->setQuery("unfinished");
        window.show();
        for (int width : {1366, 640, 900, 640, 1920}) {
            side->setCompact(width < 900);
            window.resize(width, 480);
            QTRY_COMPARE(window.width(), width);
            QTRY_VERIFY(profile->geometry().right() < header->width());
            QVERIFY(field->width() > 100);
            QCOMPARE(field->text(), QStringLiteral("unfinished"));
            QVERIFY(header->isMusic());
            QCOMPARE(field->placeholderText(), header->width() < 600 ? "Search music" : "Search music  Ctrl+L");
            QCOMPARE(profile->text().isEmpty(), header->width() < 810);
        }
    }

    void suggestionKeyboardIntent_data() {
        QTest::addColumn<bool>("music");
        QTest::addColumn<QList<Qt::Key>>("keys");
        QTest::addColumn<QString>("expected");
        QTest::newRow("watch-typed") << false << QList<Qt::Key>{} << QStringLiteral("rain");
        QTest::newRow("music-typed") << true << QList<Qt::Key>{} << QStringLiteral("rain");
        QTest::newRow("first") << false << QList<Qt::Key>{Qt::Key_Down} << QStringLiteral("rain sounds");
        QTest::newRow("second") << true << QList<Qt::Key>{Qt::Key_Down, Qt::Key_Down} << QStringLiteral("rain songs");
        QTest::newRow("dismiss") << true << QList<Qt::Key>{Qt::Key_Down, Qt::Key_Escape} << QStringLiteral("rain");
    }

    void suggestionKeyboardIntent() {
        QFETCH(bool, music);
        QFETCH(QList<Qt::Key>, keys);
        QFETCH(QString, expected);
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        store.setSetting("searchSuggestions", true);
        App app(store);
        Header header;
        header.enableSuggestions(app);
        header.setMusic(music);
        header.show();
        header.focusSearch();
        auto *field = header.findChild<QLineEdit *>("search");
        auto *delay = header.findChild<QTimer *>("suggestionDelay");
        QVERIFY(field && delay);
        delay->setInterval(0);
        QTRY_VERIFY(field->hasFocus());
        QSignalSpy sent(&app, &App::queryRequested);
        QSignalSpy searches(&header, &Header::searchRequested);
        QTest::keyClicks(field, "rain");
        QTRY_COMPARE(sent.size(), 1);
        Result result;
        result.extra["suggestions"] = QJsonArray{"rain sounds", "rain songs"};
        emit app.queryFinished(sent.takeFirst().first().toULongLong(), result);
        QTRY_VERIFY(QApplication::activePopupWidget());
        for (const auto key : keys) {
            QVERIFY(QApplication::activePopupWidget());
            QTest::keyClick(QApplication::activePopupWidget(), key);
        }
        if (keys.contains(Qt::Key_Escape)) {
            QTRY_VERIFY(!QApplication::activePopupWidget());
            QTRY_VERIFY(field->hasFocus());
            QCOMPARE(field->text(), QStringLiteral("rain"));
        }
        QVERIFY(searches.isEmpty());
        auto *popup = QApplication::activePopupWidget();
        QTest::keyClick(popup ? popup : field, music ? Qt::Key_Enter : Qt::Key_Return);
        QCOMPARE(searches.size(), 1);
        QCOMPARE(searches.takeFirst(), QVariantList({expected, music}));
        QCOMPARE(field->text(), expected);
        QTRY_VERIFY(!QApplication::activePopupWidget());
        QVERIFY(!field->hasFocus());
    }

    void suggestionsFollowActiveProfileAndSearchFocus() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        App app(store);
        Header header;
        header.enableSuggestions(app);
        header.show();
        header.focusSearch();
        auto *field = header.findChild<QLineEdit *>("search");
        auto *delay = header.findChild<QTimer *>("suggestionDelay");
        QVERIFY(field && delay);
        QTRY_VERIFY(field->hasFocus());
        QSignalSpy sent(&app, &App::queryRequested);
        QSignalSpy cancelled(&app, &App::cancelRequested);
        QSignalSpy searches(&header, &Header::searchRequested);
        auto type = [field](const QString &text) {
            field->selectAll();
            QTest::keyClicks(field, text);
        };
        type("no suggestions by default");
        QVERIFY(!delay->isActive());
        store.setSetting("searchSuggestions", true);
        type("https://example.test/private");
        QVERIFY(!delay->isActive());
        type("/tmp/local");
        QVERIFY(!delay->isActive());
        type("old destination");
        QVERIFY(delay->isActive());
        store.setSetting("network/proxyEnabled", true);
        QVERIFY(!delay->isActive());
        QCOMPARE(field->text(), "old destination");
        type("old language");
        QTRY_COMPARE(sent.size(), 1);
        auto stale = sent.takeFirst();
        store.setSetting("network/language", "fr");
        QCOMPARE(cancelled.size(), 1);
        QCOMPARE(cancelled.takeFirst().first(), stale.first());
        Result prior;
        prior.extra["suggestions"] = QJsonArray{"stale"};
        emit app.queryFinished(stale.first().toULongLong(), prior);
        QVERIFY(!QApplication::activePopupWidget());
        type("sample");
        QVERIFY(delay->isActive());
        QTRY_COMPARE(sent.size(), 1);
        const auto first = sent.takeFirst();
        const auto id = first.at(0).toULongLong();
        const auto query = first.at(1).value<Query>();
        QCOMPARE(query.type, QueryType::Suggestions);
        QCOMPARE(query.text, QStringLiteral("sample"));
        QVERIFY(!query.options.value("music").toBool());
        type("other");
        QCOMPARE(cancelled.size(), 1);
        QCOMPARE(cancelled.takeFirst().at(0).toULongLong(), id);
        Result result;
        result.extra["suggestions"] = QJsonArray{"first candidate", "other candidate"};
        emit app.queryFinished(id, result);
        QVERIFY(!QApplication::activePopupWidget());
        store.setSetting("incognito", true);
        QVERIFY(!delay->isActive());
        type("private");
        QVERIFY(!delay->isActive());
        store.setSetting("incognito", false);
        type("edited");
        QTRY_COMPARE(sent.size(), 1);
        emit app.queryFinished(sent.takeFirst().at(0).toULongLong(), result);
        QTRY_VERIFY(QApplication::activePopupWidget());
        auto *popup = qobject_cast<QAbstractItemView *>(QApplication::activePopupWidget());
        QVERIFY(popup);
        QCOMPARE(popup->model()->rowCount(), 2);
        popup->setCurrentIndex(popup->model()->index(0, 0));
        QTest::keyClick(popup, Qt::Key_Return);
        QCOMPARE(searches.size(), 1);
        QCOMPARE(searches.takeFirst(), QVariantList({"first candidate", false}));
        QTRY_VERIFY(!QApplication::activePopupWidget());
        header.activateWindow();
        QTRY_VERIFY(header.isActiveWindow());
        header.focusSearch();
        QTRY_VERIFY(field->hasFocus());
        type("candidate");
        QVERIFY(delay->isActive());
        QTRY_COMPARE(sent.size(), 1);
        emit app.queryFinished(sent.takeFirst().at(0).toULongLong(), result);
        QTRY_COMPARE(QApplication::activePopupWidget(), popup);
        const auto second = popup->model()->index(1, 0);
        QTest::mouseClick(popup->viewport(), Qt::LeftButton, Qt::NoModifier,
                          popup->visualRect(second).center());
        QCOMPARE(searches.size(), 1);
        QCOMPARE(searches.takeFirst(), QVariantList({"other candidate", false}));
        QTRY_VERIFY(!QApplication::activePopupWidget());
        header.activateWindow();
        QTRY_VERIFY(header.isActiveWindow());
        header.focusSearch();
        QTRY_VERIFY(field->hasFocus());
        header.setMusic(true);
        type("music draft");
        QTRY_COMPARE(sent.size(), 1);
        const auto musicRequest = sent.takeFirst();
        const auto musicQuery = musicRequest.at(1).value<Query>();
        QCOMPARE(musicQuery.type, QueryType::Suggestions);
        QCOMPARE(musicQuery.text, "music draft");
        QVERIFY(musicQuery.options.value("music").toBool());
        header.setMusic(true);
        QVERIFY(cancelled.isEmpty());
        header.setMusic(false);
        QCOMPARE(cancelled.size(), 1);
        QCOMPARE(cancelled.takeFirst().first(), musicRequest.first());
        emit app.queryFinished(musicRequest.first().toULongLong(), result);
        QVERIFY(!QApplication::activePopupWidget());
        QCOMPARE(field->text(), "music draft");
        type("pending");
        QVERIFY(delay->isActive());
        QTRY_COMPARE(sent.size(), 1);
        QVERIFY(store.switchProfile(store.addProfile("Another profile")));
        QCOMPARE(cancelled.size(), 1);
        emit app.queryFinished(sent.takeFirst().at(0).toULongLong(), result);
        QVERIFY(!QApplication::activePopupWidget());
        type("other profile");
        QVERIFY(!delay->isActive());
    }

    void palettesUpdateMountedControls() {
        Header header;
        header.show();
        for (const auto &scheme : {"neutral", "purple", "gruvbox"}) {
            applyTheme("light", scheme);
            const auto light = header.palette();
            QVERIFY(light.window().color().lightness() > light.text().color().lightness());
            QVERIFY(light.highlightedText().color().lightness() > light.highlight().color().lightness());
            applyTheme("dark", scheme);
            const auto dark = header.palette();
            QVERIFY(dark.window().color().lightness() < dark.text().color().lightness());
            QVERIFY(dark.highlightedText().color().lightness() < dark.highlight().color().lightness());
        }
        QCOMPARE(header.palette().window().color(), QColor(0x28, 0x28, 0x28));
        applyTheme("system", "purple");
        applyTheme("dark");
        QCOMPARE(header.palette().window().color(), QColor(0x15, 0x13, 0x1b));
    }
};

QTEST_MAIN(NavigationTest)
#include "NavigationTest.moc"
