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
#include <QScrollArea>
#include <QScrollBar>
#include <QSignalSpy>
#include <QTest>
#include <QToolButton>

using namespace videre;

class NavigationTest : public QObject {
    Q_OBJECT

private slots:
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
                QTest::mouseClick(button, Qt::LeftButton);
                QVERIFY(button->isChecked());
                QCOMPARE(selected.takeFirst().at(0).toString(), route);
            }
        }
        QCOMPARE(toggled.size(), 3);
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

    void searchScopesAndControls() {
        Header header;
        header.resize(960, 60);
        header.show();
        QSignalSpy searches(&header, &Header::searchRequested);
        QSignalSpy destinations(&header, &Header::homeRequested);
        QSignalSpy back(&header, &Header::backRequested);
        QSignalSpy shortcuts(&header, &Header::shortcutsRequested);
        QSignalSpy profiles(&header, &Header::profileRequested);
        auto *search = header.findChild<QLineEdit *>("search");
        auto *watch = header.findChild<QToolButton *>("watchScope");
        auto *music = header.findChild<QToolButton *>("musicScope");
        auto *profile = header.findChild<QToolButton *>("profile");
        auto *help = header.findChild<QToolButton *>("shortcuts");
        auto *previous = header.findChild<QToolButton *>("back");
        QVERIFY(search && watch && music && profile && help && previous);
        QVERIFY(watch->isChecked());
        QVERIFY(!previous->isEnabled());
        header.setBackEnabled(true);
        header.setProfile("Test &profile <1>");
        QCOMPARE(profile->text(), QStringLiteral("Test &profile <1>"));
        QCOMPARE(profile->toolTip(), QStringLiteral("<qt>Test &amp;profile &lt;1&gt;</qt>"));
        QVERIFY(profile->shortcut().isEmpty());
        QTest::mouseClick(music, Qt::LeftButton);
        QCOMPARE(destinations.takeFirst().at(0).toBool(), true);
        header.setQuery("  sample  ");
        header.focusSearch();
        QTRY_VERIFY(search->hasFocus());
        QCOMPARE(search->selectedText(), QStringLiteral("  sample  "));
        QTest::keyClick(search, Qt::Key_Return);
        QCOMPARE(searches.takeFirst(), QVariantList({"sample", true}));
        QTest::mouseClick(watch, Qt::LeftButton);
        QCOMPARE(searches.takeFirst(), QVariantList({"sample", false}));
        auto *searchAction = header.findChild<QAction *>("submitSearch");
        QVERIFY(searchAction);
        searchAction->trigger();
        QCOMPARE(searches.takeFirst(), QVariantList({"sample", false}));
        header.setMusic(true);
        QVERIFY(music->isChecked());
        QCOMPARE(searches.size(), 0);
        header.setQuery("    ");
        QTest::keyClick(search, Qt::Key_Return);
        QCOMPARE(searches.size(), 0);
        QTest::mouseClick(profile, Qt::LeftButton);
        QTest::mouseClick(help, Qt::LeftButton);
        QTest::mouseClick(previous, Qt::LeftButton);
        QCOMPARE(profiles.size(), 1);
        QCOMPARE(shortcuts.size(), 1);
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
        auto *music = header->findChild<QToolButton *>("musicScope");
        QVERIFY(profile && music && field);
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
            QVERIFY(music->isChecked());
            QCOMPARE(profile->text().isEmpty(), header->width() < 810);
        }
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
