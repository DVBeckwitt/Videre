#include "core/modules.h"
#include "core/sources.h"
#include "playback/sound_panel.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDataStream>
#include <QDialog>
#include <QFile>
#include <QMenu>
#include <QPushButton>
#include <QSignalSpy>
#include <QSpinBox>
#include <QTemporaryDir>
#include <QTest>
#include <QToolButton>
#include <QWidget>
#include <clocale>
#include <cmath>
#include <numbers>

namespace videre {
void installHeadlessPlayback(App &app, Views &views);
}

using namespace videre;

namespace {
constexpr int songSeconds = 3;
constexpr int fadeSeconds = 1;
constexpr int fadeMs = fadeSeconds * 1000;
constexpr int timeoutMs = 3 * songSeconds * 1000;
enum class Transition { Pause = 1, Crossfade = 3, Gapless = 4 };

MediaItem tone(const QTemporaryDir &root, const QString &id, int frequency) {
    QFile file(root.filePath(id + ".wav"));
    if (!file.open(QIODevice::WriteOnly))
        return {};
    constexpr int sampleRate = 48000;
    constexpr int samples = songSeconds * sampleRate;
    constexpr int bytes = samples * sizeof(qint16);
    QDataStream out(&file);
    out.setByteOrder(QDataStream::LittleEndian);
    out.writeRawData("RIFF", 4);
    out << quint32(bytes + 36);
    out.writeRawData("WAVEfmt ", 8);
    out << quint32(16) << quint16(1) << quint16(1) << quint32(sampleRate) << quint32(2 * sampleRate)
        << quint16(2) << quint16(16);
    out.writeRawData("data", 4);
    out << quint32(bytes);
    for (int i = 0; i < samples; ++i)
        out << qint16(2000 * std::sin(i * 2.0 * std::numbers::pi * frequency / sampleRate));
    if (out.status() != QDataStream::Ok || !file.flush())
        return {};

    MediaItem item;
    item.kind = Kind::LocalAudio;
    item.id = item.title = id;
    item.url = QUrl::fromLocalFile(file.fileName());
    item.durationMs = songSeconds * 1000;
    item.extra = {{"libraryPath", true}};
    return item;
}

struct Player {
    bool allowed = true;
    int preflightChecks = 0;
    int playbackChecks = 0;
    int requests = 0;
    qint64 secondStart = -1;
    qint64 firstPlayingMs = -1;
    QString error;
    Store store;
    App app;
    Views views;

    Player(const QString &path, const MediaItem &second, Transition mode = Transition::Crossfade)
        : store(path), app(store) {
        store.setSetting("playbackSound",
                         QVariantMap{{"transition", int(mode)}, {"transitionSeconds", fadeSeconds}});
        app.setLocalValidator([this, id = second.id](const MediaItem &item) {
            if (item.id != id)
                return true;
            if (app.queue().at(app.currentIndex()).id != id)
                ++preflightChecks;
            else
                ++playbackChecks;
            return allowed;
        });
        QObject::connect(&app, &App::playRequested, &app,
                         [this, id = second.id](const Source &source, qint64 start) {
                             ++requests;
                             if (source.item.id == id)
                                 secondStart = start;
                         });
        QObject::connect(&app, &App::stateChanged, &app, [this, id = second.id](const PlayerState &state) {
            if (state.status == PlaybackStatus::Error)
                error = state.error;
            if (state.item.id == id && state.status == PlaybackStatus::Playing && firstPlayingMs < 0)
                firstPlayingMs = state.positionMs;
        });
        installHeadlessPlayback(app, views);
    }

    QDialog *sleepDialog() {
        auto *page = views.player;
        auto *timer = page->findChild<QToolButton *>("sleepTimer");
        if (!timer)
            return nullptr;
        timer->click();
        auto *menu = timer->findChild<QMenu *>("sleepMenu");
        auto *custom = menu ? menu->findChild<QAction *>("customSleepTimer") : nullptr;
        if (!custom || !custom->isEnabled())
            return nullptr;
        custom->trigger();
        menu->close();
        return page->findChild<QDialog *>("sleepDialog");
    }

    void verifyLoopDisabled() {
        QTRY_VERIFY(app.state().seekable);
        auto *options = views.player->findChild<QToolButton *>("playbackOptions");
        QVERIFY(options);
        options->click();
        auto *menu = options->findChild<QMenu *>("playerMenu");
        QVERIFY(menu);
        auto *start = menu->findChild<QAction *>("setLoopStart");
        QVERIFY(start);
        auto *loop = qobject_cast<QMenu *>(start->parent());
        QVERIFY(loop && !loop->isEnabled());
        menu->close();
    }

    ~Player() {
        delete views.player;
        delete views.transport;
        delete views.queue;
    }
};
}

class CrossfadeTest final : public QObject {
    Q_OBJECT

    QTemporaryDir media;
    MediaItem first, second;

    Items album() const {
        Items tracks{first, second};
        for (auto &track : tracks) {
            track.album = "Test album";
            track.author = "Test artist";
        }
        return tracks;
    }

private slots:
    void initTestCase() {
        std::setlocale(LC_NUMERIC, "C");
        QVERIFY(media.isValid());
        first = tone(media, "first", 440);
        second = tone(media, "second", 660);
        QVERIFY(!first.url.isEmpty());
        QVERIFY(!second.url.isEmpty());
    }

    void queueHandoff_data() {
        QTest::addColumn<qint64>("resumeMs");
        QTest::newRow("already playing") << qint64(0);
        QTest::newRow("saved position takes priority") << qint64(songSeconds * 1000 / 2);
    }

    void queueHandoff() {
        QFETCH(qint64, resumeMs);
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player player(profile.path(), second);
        player.store.setProgress(second, resumeMs);
        player.app.playQueue({first, second});
        QTRY_VERIFY_WITH_TIMEOUT(player.firstPlayingMs >= 0 || !player.error.isEmpty(), timeoutMs);
        QVERIFY2(player.error.isEmpty(), qPrintable(player.error));
        QCOMPARE(player.app.currentIndex(), 1);
        QCOMPARE(player.requests, 2);
        QCOMPARE(player.secondStart, resumeMs);
        QCOMPARE(player.playbackChecks, 1);
        if (resumeMs) {
            QCOMPARE(player.preflightChecks, 0);
            QCOMPARE_GE(player.firstPlayingMs, resumeMs);
        } else {
            QCOMPARE(player.preflightChecks, 2);
            QCOMPARE_GE(player.firstPlayingMs, fadeMs / 4);
            QCOMPARE_LT(player.firstPlayingMs, 2 * fadeMs);
        }
    }

    void albumEligibility() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player player(profile.path(), second, Transition::Gapless);
        const auto tracks = album();
        player.app.playQueue(tracks);
        QTRY_COMPARE_WITH_TIMEOUT(player.preflightChecks, 1, timeoutMs);
        auto *panel = player.views.player->findChild<SoundPanel *>();
        QVERIFY(panel);
        auto next = tracks.last();
        QVERIFY(panel->gaplessFor(next));
        next.album.clear();
        QVERIFY(!panel->gaplessFor(next));
        next.album = tracks.first().album;
        next.author = "Guest artist";
        QVERIFY(!panel->gaplessFor(next));
        next.extra["albumArtist"] = tracks.first().author;
        QVERIFY(panel->gaplessFor(next));
        next.live = true;
        QVERIFY(!panel->gaplessFor(next));
        next.live = false;
        next.extra["sponsorSegmentsRemoved"] = true;
        QVERIFY(!panel->gaplessFor(next));
        next.extra.remove("sponsorSegmentsRemoved");
        next.extra["cueStartUs"] = 0;
        QVERIFY(!panel->gaplessFor(next));
        next.extra.remove("cueStartUs");
        auto *silence = panel->findChild<QCheckBox *>("skipSilence");
        auto *equalizer = panel->findChild<QCheckBox *>("enableEqualizer");
        auto *gain = panel->findChild<QComboBox *>("replayGain");
        QVERIFY(silence && equalizer && gain);
        silence->setChecked(true);
        QVERIFY(!panel->gaplessFor(next));
        silence->setChecked(false);
        equalizer->setChecked(true);
        QVERIFY(!panel->gaplessFor(next));
        equalizer->setChecked(false);
        gain->setCurrentIndex(int(ReplayGainMode::Track));
        QVERIFY(panel->gaplessFor(next));
        next.extra["trackGainDb"] = -3.;
        QVERIFY(!panel->gaplessFor(next));
    }

    void albumHandoff_data() {
        QTest::addColumn<qint64>("resumeMs");
        QTest::newRow("continue album") << qint64(0);
        QTest::newRow("resume changed after preflight") << second.durationMs / 2;
    }

    void albumHandoff() {
        QFETCH(qint64, resumeMs);
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player player(profile.path(), second, Transition::Gapless);
        const auto tracks = album();
        player.app.playQueue(tracks);
        QTRY_COMPARE_WITH_TIMEOUT(player.preflightChecks, 1, timeoutMs);
        QCOMPARE(player.app.currentIndex(), 0);
        QCOMPARE(player.requests, 1);
        if (resumeMs)
            player.store.setProgress(tracks.last(), resumeMs);
        QTRY_VERIFY_WITH_TIMEOUT(player.firstPlayingMs >= 0 || !player.error.isEmpty(), timeoutMs);
        QVERIFY2(player.error.isEmpty(), qPrintable(player.error));
        QCOMPARE(player.app.currentIndex(), 1);
        QCOMPARE(player.app.state().item.id, second.id);
        QCOMPARE(player.app.state().durationMs, second.durationMs);
        QCOMPARE(player.secondStart, resumeMs);
        QCOMPARE_GE(player.firstPlayingMs, resumeMs);
        QTRY_VERIFY(player.app.state().seekable && player.app.state().positionMs > resumeMs);
        QCOMPARE(player.preflightChecks, 1);
        QCOMPARE(player.playbackChecks, 1);
        QCOMPARE(player.requests, 2);
    }

    void repeatAlbumFromLastTrack() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player player(profile.path(), first, Transition::Gapless);
        player.app.setRepeat(Repeat::All);
        player.app.playQueue(album(), 1);
        QTRY_VERIFY_WITH_TIMEOUT(player.preflightChecks > 0 || player.requests > 1, timeoutMs);
        QCOMPARE(player.requests, 1);
        QCOMPARE(player.preflightChecks, 1);
        QCOMPARE(player.app.currentIndex(), 1);
        QTRY_VERIFY_WITH_TIMEOUT(player.firstPlayingMs >= 0 || !player.error.isEmpty(), timeoutMs);
        QVERIFY2(player.error.isEmpty(), qPrintable(player.error));
        QCOMPARE(player.app.currentIndex(), 0);
        QCOMPARE(player.app.state().item.id, first.id);
        QCOMPARE(player.secondStart, 0);
        QCOMPARE(player.playbackChecks, 1);
        QCOMPARE(player.requests, 2);
    }

    void downloadedAlbum() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        auto tracks = album();
        for (auto &track : tracks) {
            track.kind = Kind::Song;
            track.extra = {{"downloaded", true}, {"downloadFormat", "wav"},
                           {"downloadBytes", QFile(track.url.toLocalFile()).size()}};
        }
        Player player(profile.path(), tracks.last(), Transition::Gapless);
        QList<QString> checks;
        PlaybackSources::forApp(player.app).download = [&](const MediaItem &item) {
            checks.append(item.id);
            return std::optional{item};
        };
        QSignalSpy network(&player.app, &App::resolveRequested);
        player.app.playQueue(tracks);
        QTRY_COMPARE_WITH_TIMEOUT(checks.size(), 2, timeoutMs);
        QCOMPARE(player.app.currentIndex(), 0);
        QCOMPARE(player.requests, 1);
        QTRY_VERIFY_WITH_TIMEOUT(player.firstPlayingMs >= 0 || !player.error.isEmpty(), timeoutMs);
        QVERIFY2(player.error.isEmpty(), qPrintable(player.error));
        QCOMPARE(checks, QStringList({first.id, second.id, second.id}));
        QCOMPARE(player.requests, 2);
        QCOMPARE(player.app.currentIndex(), 1);
        QVERIFY(network.isEmpty());
    }

    void albumPermissionRevokedAtBoundary() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player player(profile.path(), second, Transition::Gapless);
        player.app.playQueue(album());
        QTRY_COMPARE_WITH_TIMEOUT(player.preflightChecks, 1, timeoutMs);
        player.allowed = false;
        QTRY_COMPARE_WITH_TIMEOUT(player.app.state().status, PlaybackStatus::Error, timeoutMs);
        QCOMPARE(player.preflightChecks, 1);
        QCOMPARE(player.playbackChecks, 1);
        QCOMPARE(player.requests, 1);
        QCOMPARE(player.firstPlayingMs, -1);
        QVERIFY(!player.error.isEmpty());
        player.allowed = true;
        player.app.playIndex(1);
        QTRY_COMPARE(player.app.state().status, PlaybackStatus::Playing);
        QTRY_VERIFY(player.app.state().positionMs > 0);
        QCOMPARE(player.app.state().item.id, second.id);
        QCOMPARE(player.requests, 2);
    }

    void albumInvalidation() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player player(profile.path(), second, Transition::Gapless);
        auto tracks = album();
        const auto third = tone(media, "replacement", 880);
        QVERIFY(!third.url.isEmpty());
        tracks.append(third);
        player.app.playQueue(tracks);
        QTRY_COMPARE_WITH_TIMEOUT(player.preflightChecks, 1, timeoutMs);
        player.app.toggle();
        QTRY_COMPARE(player.app.state().status, PlaybackStatus::Paused);
        player.app.toggle();
        QTRY_COMPARE_WITH_TIMEOUT(player.preflightChecks, 2, timeoutMs);
        QTRY_VERIFY(player.app.state().seekable);
        emit player.app.seekRequested(first.durationMs / 2);
        QTRY_COMPARE_WITH_TIMEOUT(player.preflightChecks, 3, timeoutMs);
        player.app.move(1, 0);
        QCOMPARE(player.app.currentIndex(), 1);
        QTRY_COMPARE_WITH_TIMEOUT(player.app.state().item.id, third.id, timeoutMs);
        QTRY_COMPARE(player.app.state().status, PlaybackStatus::Playing);
        QCOMPARE(player.requests, 2);
        QCOMPARE(player.playbackChecks, 0);
        QCOMPARE(player.firstPlayingMs, -1);
        QVERIFY2(player.error.isEmpty(), qPrintable(player.error));
    }

    void resumeEpisodeWithoutPublishedDuration() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        MediaItem episode;
        episode.kind = Kind::Episode;
        episode.id = episode.title = "episode";
        episode.url = QUrl("https://example.invalid/feed/episode.wav");
        Player player(profile.path(), episode);
        connect(&player.app, &App::resolveRequested, &player.app,
                [&](quint64 id, const MediaItem &requested) {
                    Source source;
                    source.item = requested;
                    source.item.url.clear();
                    source.url = second.url;
                    emit player.app.resolved(id, source);
                });
        const auto resume = second.durationMs / 2;
        player.store.setProgress(episode, resume);
        player.app.play(episode);
        QTRY_VERIFY_WITH_TIMEOUT(player.firstPlayingMs >= 0 || !player.error.isEmpty(), timeoutMs);
        QVERIFY2(player.error.isEmpty(), qPrintable(player.error));
        QCOMPARE(player.secondStart, resume);
        QVERIFY(player.app.state().item.url.isEmpty());
        QCOMPARE_GE(player.firstPlayingMs, resume);
        QTRY_COMPARE(player.app.state().durationMs, second.durationMs);
        QTRY_VERIFY(player.app.state().positionMs > resume);
        player.app.stop();
        QVERIFY(player.store.progress(episode) > resume);
    }

    void countSongsAcrossManualNextAndRepeat() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        auto clip = second;
        clip.durationMs = 750;
        clip.extra["cueEndUs"] = clip.durationMs * 1000;
        int completedClips = 0;
        Player player(profile.path(), clip);
        connect(&PlaybackSources::forApp(player.app), &PlaybackSources::progressRecorded, &player.app,
                [&](const MediaItem &item, qint64, qint64, bool completed) {
                    if (completed && item.id == clip.id)
                        ++completedClips;
                });
        player.views.player->show();
        player.app.playQueue({first, clip});
        QTRY_COMPARE(player.app.state().status, PlaybackStatus::Playing);
        emit player.app.volumeRequested(.42);
        auto *dialog = player.sleepDialog();
        QVERIFY(dialog && dialog->isVisible());
        auto *mode = dialog->findChild<QComboBox *>("sleepMode");
        auto *minutes = dialog->findChild<QSpinBox *>("sleepMinutes");
        auto *count = dialog->findChild<QSpinBox *>("sleepTracks");
        auto *fade = dialog->findChild<QCheckBox *>("sleepFade");
        auto *set = dialog->findChild<QPushButton *>("sleepSet");
        QVERIFY(mode && minutes && count && fade && set);
        QCOMPARE(minutes->minimum(), 1);
        QCOMPARE(minutes->maximum(), 360);
        QCOMPARE(minutes->value(), 30);
        mode->setCurrentIndex(1);
        QVERIFY(!minutes->isVisible() && count->isVisible());
        QCOMPARE(count->maximum(), 30);
        count->setValue(2);
        fade->setChecked(true);
        set->click();
        player.verifyLoopDisabled();
        player.app.next();
        player.app.setRepeat(Repeat::One);
        QTRY_VERIFY_WITH_TIMEOUT(player.requests >= 3 &&
                                 player.app.state().status == PlaybackStatus::Paused &&
                                 player.app.state().positionMs == clip.durationMs, timeoutMs);
        QCOMPARE(player.requests, 3);
        QCOMPARE(player.store.progress(clip), qint64(0));
        QCOMPARE(completedClips, 2);
        QCOMPARE(player.app.state().volume, .42);
        QCOMPARE(player.store.setting("volume").toDouble(), .42);
        player.app.toggle();
        QTRY_COMPARE(player.app.state().status, PlaybackStatus::Playing);
        QCOMPARE(player.app.currentIndex(), 1);
        player.app.stop();
    }

    void sleepAtEndPausesManualReplacement() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player player(profile.path(), second);
        player.views.player->show();
        player.app.playQueue({first, second});
        QTRY_COMPARE(player.app.state().status, PlaybackStatus::Playing);
        auto *dialog = player.sleepDialog();
        QVERIFY(dialog && dialog->isVisible());
        auto *mode = dialog->findChild<QComboBox *>("sleepMode");
        auto *set = dialog->findChild<QPushButton *>("sleepSet");
        QVERIFY(mode && set);
        mode->setCurrentIndex(2);
        set->click();
        player.verifyLoopDisabled();
        player.app.next();
        QTRY_COMPARE(player.requests, 2);
        QTRY_COMPARE(player.app.state().status, PlaybackStatus::Paused);
        QCOMPARE(player.app.currentIndex(), 1);
        QCOMPARE(player.app.state().positionMs, 0);
        player.app.stop();
    }

    void openControlsDuringOverlap() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player player(profile.path(), second);
        player.app.playQueue({first, second});
        QTRY_COMPARE_WITH_TIMEOUT(player.preflightChecks, 2, timeoutMs);
        auto *sound = player.views.player->findChild<QToolButton *>("audioSettings");
        QVERIFY(sound);
        sound->click();
        auto *panel = player.views.player->findChild<QWidget *>("soundPanel");
        QVERIFY(panel && panel->isVisible());
        QCOMPARE(player.app.currentIndex(), 0);
        QTRY_VERIFY_WITH_TIMEOUT(player.firstPlayingMs >= 0, timeoutMs);
        QVERIFY(player.firstPlayingMs >= fadeMs / 4);
        QCOMPARE(player.preflightChecks, 2);
        QCOMPARE(player.playbackChecks, 1);
    }

    void revokedAfterPreflight() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player player(profile.path(), second);
        player.app.playQueue({first, second});
        QTRY_COMPARE_WITH_TIMEOUT(player.preflightChecks, 1, timeoutMs);
        QCOMPARE(player.app.currentIndex(), 0);
        player.allowed = false;
        QTRY_COMPARE_WITH_TIMEOUT(player.preflightChecks, 2, timeoutMs);
        QCOMPARE(player.app.currentIndex(), 0);
        QTRY_COMPARE_WITH_TIMEOUT(player.app.state().status, PlaybackStatus::Error, timeoutMs);
        QCOMPARE(player.preflightChecks, 2);
        QCOMPARE(player.app.currentIndex(), 1);
        QCOMPARE(player.playbackChecks, 1);
        QCOMPARE(player.requests, 1);
        QCOMPARE(player.firstPlayingMs, -1);
        QVERIFY(!player.error.isEmpty());
    }

    void reorderDuringOverlap() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        const auto third = tone(media, "third", 880);
        QVERIFY(!third.url.isEmpty());
        Player player(profile.path(), second);
        player.app.playQueue({first, second, third});
        QTRY_COMPARE_WITH_TIMEOUT(player.preflightChecks, 2, timeoutMs);
        player.app.move(1, 0);
        QCOMPARE(player.app.currentIndex(), 1);
        QCOMPARE(player.app.state().item.id, first.id);
        QTRY_COMPARE_WITH_TIMEOUT(player.app.state().item.id, third.id, timeoutMs);
        QTRY_COMPARE_WITH_TIMEOUT(player.app.state().status, PlaybackStatus::Playing, timeoutMs);
        QCOMPARE(player.app.currentIndex(), 2);
        QCOMPARE(player.requests, 2);
        QCOMPARE(player.playbackChecks, 0);
        QCOMPARE(player.secondStart, -1);
        QCOMPARE(player.firstPlayingMs, -1);
    }

    void stopAfterPreflight() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player player(profile.path(), second);
        player.app.playQueue({first, second});
        QTRY_COMPARE_WITH_TIMEOUT(player.preflightChecks, 1, timeoutMs);
        player.app.stop();
        QSignalSpy resolved(&player.app, &App::resolved);
        const auto barrier = player.app.resolve(first, true);
        QTRY_COMPARE(resolved.count(), 1);
        QCOMPARE(resolved.first().first().toULongLong(), barrier);
        QCOMPARE(player.app.state().status, PlaybackStatus::Stopped);
        QCOMPARE(player.app.currentIndex(), 0);
        QCOMPARE(player.requests, 1);
        QCOMPARE(player.preflightChecks, 1);
        QCOMPARE(player.playbackChecks, 0);
        QCOMPARE(player.firstPlayingMs, -1);
    }

    void disabledAutoplayStopsBeforeRepeatPause() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player player(profile.path(), first, Transition::Pause);
        player.store.setSetting("autoplayNext", false);
        player.app.setRepeat(Repeat::One);
        auto clip = first;
        clip.durationMs = 750;
        clip.extra["cueEndUs"] = clip.durationMs * 1000;
        player.app.playQueue({clip, second});
        QTRY_VERIFY_WITH_TIMEOUT(player.firstPlayingMs >= 0 || !player.error.isEmpty(), timeoutMs);
        QVERIFY2(player.error.isEmpty(), qPrintable(player.error));
        QTRY_VERIFY_WITH_TIMEOUT(player.requests > 1 ||
                                 player.app.state().status == PlaybackStatus::Stopped ||
                                 (player.app.state().status == PlaybackStatus::Paused &&
                                  player.app.state().positionMs == clip.durationMs), timeoutMs);
        QCOMPARE(player.app.state().status, PlaybackStatus::Stopped);
        QCOMPARE(player.app.state().positionMs, clip.durationMs);
        QCOMPARE(player.app.currentIndex(), 0);
        QCOMPARE(player.requests, 1);
    }

    void disableAutoplayAfterPreflight() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player player(profile.path(), second);
        player.app.playQueue({first, second});
        QTRY_COMPARE_WITH_TIMEOUT(player.preflightChecks, 1, timeoutMs);
        player.store.setSetting("autoplayNext", false);
        QTRY_COMPARE_WITH_TIMEOUT(player.app.state().status, PlaybackStatus::Stopped, timeoutMs);
        QCOMPARE(player.app.currentIndex(), 0);
        QCOMPARE(player.requests, 1);
        QCOMPARE(player.preflightChecks, 1);
        QCOMPARE(player.playbackChecks, 0);
        QCOMPARE(player.firstPlayingMs, -1);
    }
};

QTEST_MAIN(CrossfadeTest)
#include "crossfade_test.moc"
