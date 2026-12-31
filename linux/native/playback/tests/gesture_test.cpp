#include "playback/transport.h"

#include <QLabel>
#include <QSignalSpy>
#include <QSlider>
#include <QTemporaryDir>
#include <QTest>
#include <QToolButton>

using namespace videre;

namespace {
struct MusicPlayer {
    QTemporaryDir root;
    Store store{root.path()};
    App app{store};
    PlaybackTransport transport{app, true};
    PlayerState state;

    MusicPlayer() {
        state.item.id = "first";
        state.item.kind = Kind::Song;
        state.status = PlaybackStatus::Paused;
        state.positionMs = 25000;
        state.durationMs = 60000;
        state.seekable = true;
        auto second = state.item;
        second.id = "second";
        app.enqueue({state.item, second});
        app.updateState(state);
        transport.resize(920, 120);
        transport.show();
    }

    QToolButton *button(const QString &name) {
        return transport.findChild<QToolButton *>(name);
    }
};
}

class GestureTest : public QObject {
    Q_OBJECT

private slots:
    void longPressSeeksOnceWithoutChangingSong() {
        MusicPlayer p;
        QSignalSpy seeks(&p.app, &App::seekRequested);
        auto *next = p.button("nextTrack");
        auto *previous = p.button("previousTrack");
        QVERIFY(next && previous);
        QVERIFY(next->isEnabled() && previous->isEnabled());
        QCOMPARE(p.app.currentIndex(), 0);
        QTest::mousePress(next, Qt::LeftButton);
        QTRY_COMPARE(seeks.size(), 1);
        QCOMPARE(seeks.at(0).at(0).toLongLong(), 35000);
        QTest::mouseRelease(next, Qt::LeftButton);
        QCOMPARE(p.app.currentIndex(), 0);
        QTest::mousePress(previous, Qt::LeftButton);
        QTRY_COMPARE(seeks.size(), 2);
        QTest::mouseRelease(previous, Qt::LeftButton);
        QCOMPARE(seeks.at(1).at(0).toLongLong(), 15000);
        QCOMPARE(seeks.size(), 2);
        QCOMPARE(p.app.currentIndex(), 0);
        QTest::mouseClick(next, Qt::LeftButton);
        QCOMPARE(p.app.currentIndex(), 1);
        QCOMPARE(seeks.size(), 2);
    }

    void replacementCancelsHoldAndRelease() {
        MusicPlayer p;
        auto *next = p.button("nextTrack");
        QVERIFY(next && next->isEnabled());
        QSignalSpy seeks(&p.app, &App::seekRequested);
        QTest::mousePress(next, Qt::LeftButton);
        QVERIFY(next->isDown());
        p.state.item.id = "replacement";
        p.app.updateState(p.state);
        QVERIFY(!next->isDown());
        QTest::mouseRelease(next, Qt::LeftButton);
        QCOMPARE(seeks.size(), 0);
        QCOMPARE(p.app.currentIndex(), 0);
    }

    void contextualStepAndLimits() {
        MusicPlayer p;
        auto *back = p.button("backwardSeek");
        auto *forward = p.button("forwardSeek");
        QVERIFY(back && forward);
        QSignalSpy seeks(&p.app, &App::seekRequested);
        p.state.item.kind = Kind::Episode;
        p.app.updateState(p.state);
        QVERIFY(back->accessibleName().contains("15"));
        QVERIFY(forward->accessibleName().contains("30"));
        QTest::mouseClick(back, Qt::LeftButton);
        QTest::mouseClick(forward, Qt::LeftButton);
        QCOMPARE(seeks.size(), 2);
        QCOMPARE(seeks.at(0).at(0).toLongLong(), 10000);
        QCOMPARE(seeks.at(1).at(0).toLongLong(), 55000);
        p.state.item.kind = Kind::Video;
        p.state.positionMs = 4000;
        p.app.updateState(p.state);
        QTest::mouseClick(back, Qt::LeftButton);
        QTest::mouseClick(forward, Qt::LeftButton);
        QCOMPARE(seeks.at(2).at(0).toLongLong(), 0);
        QCOMPARE(seeks.at(3).at(0).toLongLong(), 14000);
        p.state.positionMs = 55000;
        p.app.updateState(p.state);
        QTest::mouseClick(forward, Qt::LeftButton);
        QCOMPARE(seeks.at(4).at(0).toLongLong(), 60000);
        p.state.seekable = false;
        p.app.updateState(p.state);
        QVERIFY(!back->isEnabled() && !forward->isEnabled());
    }

    void previewTracksDragAcrossClockUpdates() {
        MusicPlayer p;
        auto *slider = p.transport.findChild<QSlider *>("playerSeek");
        auto *elapsed = p.transport.findChild<QLabel *>("elapsedTime");
        QVERIFY(slider && elapsed);
        QSignalSpy seeks(&p.app, &App::seekRequested);
        p.transport.setSeekPreview(35000);
        QCOMPARE(slider->value(), 35000);
        QCOMPARE(elapsed->text(), "0:35");
        p.state.positionMs += 1000;
        p.app.updateState(p.state);
        QCOMPARE(slider->value(), 35000);
        p.transport.setSeekPreview(-1);
        QCOMPARE(slider->value(), 26000);
        QCOMPARE(elapsed->text(), "0:26");
        QCOMPARE(seeks.size(), 0);
    }
};

QTEST_MAIN(GestureTest)
#include "gesture_test.moc"
