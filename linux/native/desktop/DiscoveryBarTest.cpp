#include "DiscoveryBar.h"
#include "Theme.h"

#include <QMenu>
#include <QPushButton>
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
