#include "DiscoveryBar.h"
#include "Theme.h"

#include <QLayout>
#include <QMenu>
#include <QPushButton>
#include <QScreen>
#include <QTest>

using namespace videre;

class DiscoveryBarTest : public QObject {
    Q_OBJECT
private slots:
    void initTestCase() { applyTheme("dark"); }

    void checkedTopicAndOverflowFollowWidth() {
        DiscoveryBar bar;
        const QStringList labels{"All", "Acoustic", "R&B", "Independent music", "Jazz", "Ambient"};
        QList<int> choices;
        bar.chosen = [&](int index) { choices.append(index); };
        QVERIFY(bar.isHidden());
        bar.resize(980, 44);
        bar.setChoices(labels, 2);
        bar.show();
        auto chip = [&](int row) {
            return bar.findChild<QPushButton *>("discoveryChoice-" + QString::number(row));
        };
        auto *more = bar.findChild<QPushButton *>("discoveryMore");
        QVERIFY(more && more->menu());
        QTRY_VERIFY(!more->isVisible());
        for (int i = 0; i < labels.size(); ++i) {
            QVERIFY(chip(i) && chip(i)->isVisible());
            QCOMPARE(chip(i)->isChecked(), i == 2);
            QCOMPARE(chip(i)->accessibleName(), labels.at(i));
        }
        chip(1)->setFocus();
        QTest::keyClick(chip(1), Qt::Key_Space);
        QCOMPARE(choices, QList<int>{1});
        QVERIFY(chip(1)->isChecked());
        QVERIFY(!chip(2)->isChecked());
        bar.resize(244, 44);
        QTRY_VERIFY(more->isVisible());
        QVERIFY(chip(1)->isVisible());
        for (int i = 0; i < labels.size(); ++i) {
            const auto *action = more->menu()->actions().at(i);
            QCOMPARE(action->isVisible(), !chip(i)->isVisible());
            if (chip(i)->isVisible())
                QVERIFY(bar.rect().contains(chip(i)->geometry()));
        }
        auto *last = more->menu()->actions().last();
        QVERIFY(last->isVisible());
        last->trigger();
        QCOMPARE(choices, QList<int>({1, 5}));
        QVERIFY(chip(5)->isChecked());
        QVERIFY(chip(5)->isVisible());
        QVERIFY(!chip(1)->isChecked());
        bar.resize(980, 44);
        QTRY_VERIFY(!more->isVisible());
        QVERIFY(chip(5)->isChecked());
        bar.setChoices({});
        QVERIFY(bar.isHidden());
    }

    void narrowRowsKeepChoicesReachable_data() {
        QTest::addColumn<Qt::LayoutDirection>("direction");
        QTest::newRow("ltr") << Qt::LeftToRight;
        QTest::newRow("rtl") << Qt::RightToLeft;
    }

    void narrowRowsKeepChoicesReachable() {
        QFETCH(Qt::LayoutDirection, direction);
        DiscoveryBar bar;
        bar.setLayoutDirection(direction);
        bar.resize(900, 44);
        bar.setChoices({"Discover", "Genres", "Top charts"}, 1);
        bar.show();
        auto *more = bar.findChild<QPushButton *>("discoveryMore");
        auto *genres = bar.findChild<QPushButton *>("discoveryChoice-1");
        QVERIFY(more && genres);
        QTRY_VERIFY(!more->isVisible());
        const int naturalWidth = bar.layout()->sizeHint().width();
        const int normalGap = bar.layout()->spacing();
        bar.resize(naturalWidth - 1, 44);
        QTRY_VERIFY(bar.layout()->spacing() < normalGap);
        QVERIFY(!more->isVisible());
        for (auto *choice : bar.findChildren<QPushButton *>()) {
            if (choice == more)
                continue;
            QVERIFY(choice->isVisible());
            QCOMPARE(choice->width(), choice->sizeHint().width());
            QTRY_VERIFY(bar.rect().contains(choice->geometry()));
        }

        bar.resize(more->sizeHint().width(), 44);
        QTRY_VERIFY(more->isVisible());
        QTRY_COMPARE(more->width(), more->sizeHint().width());
        QTRY_VERIFY(bar.rect().contains(more->geometry()));
        QVERIFY(more->accessibleName().contains(genres->accessibleName()));
        QVERIFY(more->menu()->actions().at(1)->isChecked());

        bar.resize(40, 44);
        QTRY_COMPARE(more->width(), bar.width());
        QTRY_VERIFY(bar.rect().contains(more->geometry()));
        QVERIFY(more->accessibleName().contains(genres->accessibleName()));
        more->menu()->popup(more->mapToGlobal(more->rect().bottomLeft()));
        QTRY_VERIFY(more->menu()->isVisible());
        QCOMPARE(more->menu()->actions().first()->text(), "Discover");
        QCOMPARE(more->menu()->actions().at(1)->text(), "Genres");
        more->menu()->close();

        bar.resize(naturalWidth, 44);
        QTRY_VERIFY(!more->isVisible());
        QCOMPARE(bar.layout()->spacing(), normalGap);
        QVERIFY(genres->isVisible() && genres->isChecked());
    }

    void navigatingFromAChoiceCanClearTheBar() {
        DiscoveryBar bar;
        bar.setChoices({"First", "Second"});
        int picked = -1;
        bar.chosen = [&](int index) {
            bar.chosen = {};
            bar.setChoices({});
            picked = index;
        };
        auto *second = bar.findChild<QPushButton *>("discoveryChoice-1");
        QVERIFY(second);
        second->click();
        QVERIFY(bar.isHidden());
        QCOMPARE(picked, 1);
    }

    void unchangedRefreshKeepsOverflowOpenAndUsesCurrentAction() {
        DiscoveryBar bar;
        const QStringList labels{"Pop", "Jazz", "Classical", "Electronic", "Afrobeats"};
        bar.resize(230, 44);
        bar.setChoices(labels, 0);
        bar.show();
        auto *more = bar.findChild<QPushButton *>("discoveryMore");
        QVERIFY(more && more->isVisible());
        auto *menu = more->menu();
        auto *last = menu->actions().last();
        QVERIFY(last->isVisible());
        menu->popup(more->mapToGlobal(more->rect().bottomLeft()));
        QTRY_VERIFY(menu->isVisible());
        menu->setActiveAction(last);
        bar.chosen = [](int) { QFAIL("Stale handler"); };
        bar.setChoices(labels, 0);
        int picked = -1;
        bar.chosen = [&](int index) { picked = index; };
        QVERIFY(menu->isVisible());
        QCOMPARE(menu->activeAction(), last);
        QTest::keyClick(menu, Qt::Key_Return);
        QCOMPARE(picked, 4);
        QVERIFY(last->isChecked());
        bar.setChoices(labels, 1, {4});
        QVERIFY(!last->isChecked() && !last->icon().isNull());
        QVERIFY(menu->actions().at(1)->isChecked());
        bar.setChoices(labels, 1);
        QVERIFY(last->icon().isNull());
        menu->popup(more->mapToGlobal(more->rect().bottomLeft()));
        QTRY_VERIFY(menu->isVisible());
        bar.setChoices({"Account feed", "RSS feeds"});
        QVERIFY(!menu->isVisible());
    }

    void largeOverflowMenuFitsTheScreenAndReachesTheLastChoice() {
        DiscoveryBar bar;
        bar.resize(576, 40);
        QStringList genres;
        for (int i = 0; i < 65; ++i)
            genres << QString("Singer-songwriter %1").arg(i);
        int selected = -1;
        bar.chosen = [&](int index) { selected = index; };
        bar.setChoices(genres, 0);
        bar.show();
        auto *more = bar.findChild<QPushButton *>("discoveryMore");
        QVERIFY(more && more->isVisible());
        auto *menu = more->menu();
        menu->popup(more->mapToGlobal(more->rect().bottomLeft()));
        QTRY_VERIFY(menu->isVisible());
        QVERIFY(menu->screen()->availableGeometry().contains(menu->geometry()));
        for (auto *action : menu->actions())
            if (action->isVisible())
                QTest::keyClick(menu, Qt::Key_Down);
        QCOMPARE(menu->activeAction(), menu->actions().last());
        QVERIFY(menu->rect().contains(menu->actionGeometry(menu->activeAction())));
        QTest::keyClick(menu, Qt::Key_Return);
        QCOMPARE(selected, 64);
    }

    void longTopicsRemainAccessibleWhenNarrow() {
        DiscoveryBar bar;
        const QString longName = QStringLiteral("Long topic ").repeated(12).trimmed();
        bar.resize(152, 40);
        bar.setChoices({longName, "Folk"}, 0);
        bar.show();
        auto *more = bar.findChild<QPushButton *>("discoveryMore");
        QVERIFY(more && more->menu());
        QTRY_VERIFY(more->isVisible());
        QVERIFY(more->accessibleName().contains(longName));
        QVERIFY(more->menu()->actions().first()->isChecked());
        QVERIFY(more->menu()->actions().first()->isVisible());
        bar.setChoices({"Rock"}, -1);
        QVERIFY(more->isHidden());
        auto *chip = bar.findChild<QPushButton *>("discoveryChoice-0");
        QVERIFY(chip && !chip->isChecked());
        QCOMPARE(chip->accessibleName(), "Rock");
    }

    void focusFollowsOverflowAndRetiredChoicesStayInactive() {
        DiscoveryBar bar;
        const auto title = QStringLiteral("Long video title & full credits");
        bar.resize(720, 44);
        bar.setChoices({"Feed", title}, 1);
        bar.show();
        bar.activateWindow();
        auto *more = bar.findChild<QPushButton *>("discoveryMore");
        auto *video = bar.findChild<QPushButton *>("discoveryChoice-1");
        QVERIFY(more && video && video->isVisible());
        video->setFocus(Qt::TabFocusReason);
        QTRY_VERIFY(video->hasFocus());
        bar.resize(152, 44);
        QTRY_VERIFY(more->isVisible() && more->hasFocus());
        auto *entry = more->menu()->actions().at(1);
        QVERIFY(entry->isVisible());
        more->menu()->popup(bar.mapToGlobal(QPoint()));
        QTRY_VERIFY(more->menu()->isVisible());
        QVERIFY(entry->text().contains(QChar(0x2026)));
        QCOMPARE(entry->toolTip(), QStringLiteral("<qt>Long video title &amp; full credits</qt>"));
        more->menu()->close();
        more->setFocus(Qt::TabFocusReason);
        QTRY_VERIFY(more->hasFocus());
        bar.resize(720, 44);
        QTRY_VERIFY(video->hasFocus());
        int calls = 0;
        bar.chosen = [&](int) { ++calls; };
        bar.setChoices({});
        bar.setChoices({"Other", "Playlist"});
        video->click();
        entry->trigger();
        QCOMPARE(calls, 0);
    }
};

QTEST_MAIN(DiscoveryBarTest)
#include "DiscoveryBarTest.moc"
