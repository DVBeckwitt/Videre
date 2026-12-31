#include "playback/sleep_timer.h"

#include <QSignalSpy>
#include <QTest>

using namespace videre;

namespace {
PlayerState song() {
    PlayerState state;
    state.item.kind = Kind::LocalAudio;
    state.item.id = "song";
    state.status = PlaybackStatus::Playing;
    state.durationMs = 180000;
    state.volume = 0.4;
    return state;
}

void expire(PlaybackSleepTimer &timer) {
    QVERIFY(QMetaObject::invokeMethod(&timer, "timeout", Qt::DirectConnection));
}
}

class SleepTimerTest final : public QObject {
    Q_OBJECT
private slots:
    void boundsAndReplacement() {
        PlaybackSleepTimer timer;
        timer.update(song());
        QVERIFY(!timer.active());
        QCOMPARE(timer.remainingMs(), -1);
        timer.startTime(360, false, false, false);
        QVERIFY(timer.remainingMs() > 359 * 60000);
        timer.startTime(0, false, false, true);
        timer.startTime(361, false, false, true);
        timer.startTracks(0, false);
        timer.startTracks(31, false);
        QVERIFY(timer.remainingMs() > 359 * 60000);
        timer.startTracks(30, false);
        QCOMPARE(timer.tracks(), 30);
        QCOMPARE(timer.remainingMs(), -1);
        expire(timer);
        QCOMPARE(timer.tracks(), 30);
        timer.cancel();
        QVERIFY(!timer.active());
        QCOMPARE(timer.tracks(), 0);
    }

    void countRealCompletionsOnly() {
        PlaybackSleepTimer timer;
        QSignalSpy armed(&timer, &PlaybackSleepTimer::endArmed);
        auto state = song();
        timer.update(state);
        timer.startTracks(2, true);
        timer.changedTrack();
        QCOMPARE(timer.tracks(), 2);
        auto other = state.item;
        other.live = true;
        QVERIFY(!timer.finished(other));
        other.live = false;
        other.kind = Kind::Episode;
        QVERIFY(!timer.finished(other));
        QCOMPARE(timer.tracks(), 2);
        timer.update(state);
        QVERIFY(!timer.finished(state.item));
        QCOMPARE(timer.tracks(), 1);
        QVERIFY(armed.isEmpty());
        auto outgoing = state;
        outgoing.status = PlaybackStatus::Paused;
        outgoing.positionMs = outgoing.durationMs;
        timer.update(outgoing);
        QCOMPARE(timer.gain(), 1.);
        QVERIFY(!timer.finished(outgoing.item));
        timer.changedTrack();
        timer.update(state);
        QVERIFY(timer.endsHere());
        state.positionMs = 150000;
        timer.update(state);
        QCOMPARE(timer.gain(), 0.5);
        QVERIFY(timer.finished(state.item));
        QVERIFY(!timer.finished(state.item));
        QVERIFY(!timer.active());
        QCOMPARE(timer.gain(), 1.);
    }

    void finalTrackSpeedAndSeek() {
        PlaybackSleepTimer timer;
        QSignalSpy armed(&timer, &PlaybackSleepTimer::endArmed);
        QSignalSpy changes(&timer, &PlaybackSleepTimer::gainChanged);
        auto state = song();
        timer.update(state);
        timer.startTracks(1, true);
        QCOMPARE(armed.size(), 1);
        state.rate = 2;
        state.positionMs = 120000;
        timer.update(state);
        timer.update(state);
        QCOMPARE(changes.size(), 1);
        QCOMPARE(timer.gain(), 0.5);
        QCOMPARE(state.volume, 0.4);
        state.positionMs = 1000;
        timer.update(state);
        QCOMPARE(timer.gain(), 1.);
        state.positionMs = 170000;
        timer.update(state);
        timer.atEnd(true);
        QCOMPARE(armed.size(), 2);
        QCOMPARE(timer.gain(), 1.);
        state.positionMs = 175000;
        timer.update(state);
        QCOMPARE(timer.gain(), 0.5);
        timer.changedTrack();
        QVERIFY(!timer.active());
        QCOMPARE(timer.gain(), 1.);
    }

    void linearSignalFade() {
        PlaybackSleepTimer timer;
        auto state = song();
        timer.update(state);
        timer.atEnd(true);
        QCOMPARE(timer.mpvVolume(state), 40);
        state.positionMs = state.durationMs - 30000;
        timer.update(state);
        QCOMPARE(timer.mpvVolume(state), 32);
        state.volume = 1.;
        QCOMPARE(timer.mpvVolume(state), 79);
        state.muted = true;
        QCOMPARE(timer.mpvVolume(state), 0);
        state.muted = false;
        state.positionMs = state.durationMs;
        timer.update(state);
        QCOMPARE(timer.mpvVolume(state), 0);
        timer.cancel();
        QCOMPARE(timer.mpvVolume(state), 100);
    }

    void fadeOnlyLocalPlaybackOfMusic() {
        PlaybackSleepTimer timer;
        auto state = song();
        timer.update(state);
        timer.atEnd(true);
        state.positionMs = 170000;
        state.item.live = true;
        timer.update(state);
        QCOMPARE(timer.gain(), 1.);
        state.item.live = false;
        state.item.kind = Kind::Video;
        timer.update(state);
        QCOMPARE(timer.gain(), 1.);
        state.item.kind = Kind::Song;
        state.casting = true;
        timer.update(state);
        QCOMPARE(timer.gain(), 1.);
        state.casting = false;
        timer.update(state);
        QVERIFY(timer.gain() < 1.);
        timer.cancel();
        QCOMPARE(timer.gain(), 1.);
    }

    void finishSongAtDeadline() {
        PlaybackSleepTimer timer;
        QSignalSpy armed(&timer, &PlaybackSleepTimer::endArmed);
        QSignalSpy expired(&timer, &PlaybackSleepTimer::expired);
        auto state = song();
        timer.update(state);
        timer.startTime(1, true, true, false);
        timer.changedTrack();
        state.item.id = "next";
        state.positionMs = 170000;
        timer.update(state);
        expire(timer);
        QCOMPARE(armed.size(), 1);
        QVERIFY(expired.isEmpty());
        QVERIFY(timer.endsHere());
        QCOMPARE(timer.remainingMs(), -1);
        state.status = PlaybackStatus::Loading;
        timer.update(state);
        state.status = PlaybackStatus::Playing;
        state.positionMs = 175000;
        timer.update(state);
        QCOMPARE(timer.gain(), 0.5);
        QVERIFY(timer.finished(state.item));
        QVERIFY(!timer.active());
    }

    void unavailableAtDeadline() {
        for (auto status : {PlaybackStatus::Paused, PlaybackStatus::Loading, PlaybackStatus::Error}) {
            PlaybackSleepTimer timer;
            auto state = song();
            timer.update(state);
            timer.startTime(1, true, true, true);
            state.status = status;
            timer.update(state);
            QSignalSpy expired(&timer, &PlaybackSleepTimer::expired);
            expire(timer);
            QCOMPARE(expired.size(), 1);
            QVERIFY(expired.first().first().toBool());
            QVERIFY(!timer.active());
            QCOMPARE(timer.gain(), 1.);
        }
    }

    void timedFadeAwaitsNativePause() {
        PlaybackSleepTimer timer;
        auto state = song();
        timer.update(state);
        QSignalSpy expired(&timer, &PlaybackSleepTimer::expired);
        timer.startTime(1, false, true, false);
        QTRY_VERIFY(timer.gain() < 1. && timer.gain() > 0.);
        const auto gain = timer.gain();
        timer.changedTrack();
        QCOMPARE(timer.gain(), gain);
        state.item.id = "successor";
        timer.update(state);
        QVERIFY(timer.gain() <= gain);
        expire(timer);
        QCOMPARE(expired.size(), 1);
        QVERIFY(!expired.first().first().toBool());
        QVERIFY(!timer.active());
        QCOMPARE(timer.gain(), 0.);
        timer.update(state);
        state.status = PlaybackStatus::Paused;
        timer.update(state);
        QCOMPARE(timer.gain(), 0.);
        timer.acknowledgePause();
        QCOMPARE(timer.gain(), 1.);
        timer.startTracks(2, false);
        timer.acknowledgePause();
        QCOMPARE(timer.tracks(), 2);
    }
};

QTEST_GUILESS_MAIN(SleepTimerTest)
#include "sleep_timer_test.moc"
