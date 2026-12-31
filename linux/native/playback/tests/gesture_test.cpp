#include "playback/transport.h"
#include "core/sources.h"

#include <QApplication>
#include <QLabel>
#include <QMouseEvent>
#include <QSignalSpy>
#include <QSlider>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>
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
        const QPointF center = next->rect().center();
        QMouseEvent move(QEvent::MouseMove, center, next->mapToGlobal(center), Qt::NoButton,
                         Qt::LeftButton, Qt::NoModifier);
        QApplication::sendEvent(next, &move);
        QVERIFY(!next->isDown());
        QTest::mouseRelease(next, Qt::LeftButton);
        QCOMPARE(seeks.size(), 0);
        QCOMPARE(p.app.currentIndex(), 0);
    }

    void holdsRequireFiniteSeekableMusic() {
        MusicPlayer p;
        auto *next = p.button("nextTrack");
        auto *timer = p.transport.findChild<QTimer *>(QString(), Qt::FindDirectChildrenOnly);
        QVERIFY(next && timer);
        QTest::mousePress(next, Qt::LeftButton);
        QVERIFY(timer->isActive());
        p.state.item.live = true;
        p.app.updateState(p.state);
        QVERIFY(!timer->isActive());
        QVERIFY(!next->isDown());
        QTest::mouseRelease(next, Qt::LeftButton);
        QCOMPARE(p.app.currentIndex(), 0);
        QTest::mousePress(next, Qt::LeftButton);
        QVERIFY(!timer->isActive());
        QTest::mouseRelease(next, Qt::LeftButton);
        QCOMPARE(p.app.currentIndex(), 1);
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

    void inlineLyricsRespectPrivacyAndSpace() {
        MusicPlayer p;
        QWidget window;
        PlaybackTransport bar(p.app, false, &window);
        window.resize(900, 110);
        bar.resize(860, bar.height());
        QSignalSpy events(&p.app, &App::windowRequested);
        auto &sources = PlaybackSources::forApp(p.app);
        auto *line = bar.findChild<QLabel *>("miniPlayerLyric");
        QVERIFY(line);
        QVERIFY(!p.transport.findChild<QLabel *>("miniPlayerLyric"));
        window.show();
        QVERIFY(QTest::qWaitForWindowExposed(&window));
        const auto send = [&] { emit sources.lyricLineChanged(p.state.item.key(), "  <test>\nline "); };
        send();
        QVERIFY(line->isHidden());
        QVERIFY(events.isEmpty());
        p.store.setSetting("miniPlayerLyrics", true);
        QTRY_COMPARE(events.size(), 1);
        QCOMPARE(events.last().first().toString(), "mini-lyrics-show");
        send();
        QVERIFY(line->isVisible());
        QCOMPARE(line->textFormat(), Qt::PlainText);
        QCOMPARE(line->text(), "<test> line");
        emit sources.lyricLineChanged("different", "unrelated");
        QCOMPARE(line->text(), "<test> line");
        bar.resize(639, bar.height());
        QTRY_VERIFY(line->isHidden());
        QCOMPARE(events.last().first().toString(), "mini-lyrics-hide");
        bar.resize(640, bar.height());
        QTRY_COMPARE(events.last().first().toString(), "mini-lyrics-show");
        QVERIFY(line->text().isEmpty());
        send();
        QVERIFY(line->isVisible());
        p.store.setSetting("incognito", true);
        send();
        QVERIFY(line->isHidden());
        QVERIFY(line->text().isEmpty());
        p.store.setSetting("incognito", false);
        send();
        QVERIFY(line->isVisible());
        p.state.item.extra["sponsorSegmentsRemoved"] = true;
        p.app.updateState(p.state);
        send();
        QVERIFY(line->isHidden());
        QVERIFY(line->text().isEmpty());
        p.state.item.extra.remove("sponsorSegmentsRemoved");
        p.app.updateState(p.state);
        send();
        QVERIFY(line->isVisible());
        p.state.item.id = "next";
        p.app.updateState(p.state);
        QVERIFY(line->isHidden());
        send();
        p.state.casting = true;
        p.app.updateState(p.state);
        QVERIFY(line->isHidden());
        QCOMPARE(events.last().first().toString(), "mini-lyrics-hide");
        p.state.casting = false;
        p.app.updateState(p.state);
        QCOMPARE(events.last().first().toString(), "mini-lyrics-show");
        send();
        window.hide();
        QVERIFY(line->isHidden());
        QCOMPARE(events.last().first().toString(), "mini-lyrics-hide");
        window.show();
        QTRY_COMPARE(events.last().first().toString(), "mini-lyrics-show");
        send();
        QVERIFY(line->isVisible());
        auto font = bar.font();
        font.setPixelSize(52);
        bar.setFont(font);
        QTRY_VERIFY(line->isHidden());
        QCOMPARE(events.last().first().toString(), "mini-lyrics-hide");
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
        p.transport.setSeekPreview(50000);
        slider->setSliderDown(true);
        p.transport.setSeekPreview(-1);
        slider->setSliderDown(false);
        p.app.updateState(p.state);
        QCOMPARE(slider->value(), 26000);
    }
};

QTEST_MAIN(GestureTest)
#include "gesture_test.moc"
