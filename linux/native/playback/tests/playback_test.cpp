#include "media_relay.h"
#include "core/modules.h"
#include "playback/sponsor_notice.h"
#include "playback/sound_panel.h"
#include "playback/transport_button.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QDoubleSpinBox>
#include <QFile>
#include <QLabel>
#include <QMenu>
#include <QPointer>
#include <QPushButton>
#include <QSignalSpy>
#include <QSlider>
#include <QSpinBox>
#include <QTemporaryDir>
#include <QTest>
#include <clocale>
#include <limits>

using namespace videre;

namespace {
struct Player {
    QTemporaryDir root;
    Store store{root.path()};
    App app{store};
    Views views;

    Player() { installPlayback(app, views); }
    ~Player() {
        delete views.player;
        delete views.transport;
        delete views.queue;
    }

    MediaItem pattern() const {
        QFile video(root.filePath("clip.y4m"));
        if (!video.open(QIODevice::WriteOnly))
            return {};
        video.write("YUV4MPEG2 W64 H32 F25:1 Ip A1:1 C420jpeg\n");
        for (int i = 0; i < 150; ++i) {
            video.write("FRAME\n");
            video.write(QByteArray(64 * 32, char(i + 30)));
            video.write(QByteArray(64 * 16, char(128)));
        }
        MediaItem item;
        item.kind = Kind::LocalVideo;
        item.id = "clip";
        item.title = "Generated pattern";
        item.url = QUrl::fromLocalFile(video.fileName());
        item.durationMs = 4000;
        item.extra = {{"openedFile", true}, {"cueStartUs", 1000000}, {"cueEndUs", 5000000}};
        return item;
    }
};
} // namespace

class PlaybackTest : public QObject {
    Q_OBJECT
private slots:
    void initTestCase() {
        std::setlocale(LC_NUMERIC, "C");
        for (const auto *name :
             {"http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY", "ALL_PROXY", "all_proxy"})
            qunsetenv(name);
    }

    void times() {
        QCOMPARE(playbackTime(-1), "0:00");
        QCOMPARE(playbackTime(59999), "0:59");
        QCOMPARE(playbackTime(3661000), "1:01:01");
        QCOMPARE(playbackTime(90000000), "25:00:00");
    }

    void queuedWhileStopped() {
        Player p;
        auto *play = p.views.transport->findChild<QToolButton *>("transportPlay");
        QVERIFY(play);
        QVERIFY(!play->isEnabled());
        p.app.enqueue(p.pattern());
        QVERIFY(play->isEnabled());
        p.app.clearQueue();
        QVERIFY(!play->isEnabled());
    }

    void seekOnceOnRelease() {
        Player p;
        QSignalSpy seeks(&p.app, &App::seekRequested);
        PlayerState state;
        state.item = p.pattern();
        state.durationMs = 90000;
        state.status = PlaybackStatus::Paused;
        state.seekable = true;
        p.app.updateState(state);
        for (auto *view : {p.views.player, p.views.transport}) {
            view->resize(780, 450);
            view->show();
            QCoreApplication::processEvents();
            auto *slider =
                view->findChild<QSlider *>(view == p.views.player ? "playerSeek" : "transportSeek");
            QVERIFY(slider);
            seeks.clear();
            QTest::mousePress(slider, Qt::LeftButton, {}, slider->rect().center());
            state.positionMs += 500;
            p.app.updateState(state);
            QCOMPARE(seeks.size(), 0);
            QTest::mouseRelease(slider, Qt::LeftButton, {}, slider->rect().center());
            QCOMPARE(seeks.size(), 1);
            QVERIFY(qAbs(seeks.first().first().toLongLong() - 45000) < 1000);
        }
    }

    void liveDvrControls() {
        Player p;
        QSignalSpy seeks(&p.app, &App::seekRequested);
        QSignalSpy pauses(&p.app, &App::pauseRequested);
        PlayerState state;
        state.item.kind = Kind::Video;
        state.item.live = true;
        state.status = PlaybackStatus::Playing;
        p.app.updateState(state);
        for (auto *view : {p.views.player, p.views.transport}) {
            auto *timeline =
                view->findChild<QSlider *>(view == p.views.player ? "playerSeek" : "transportSeek");
            auto *goLive = view->findChild<QToolButton *>("goLive");
            auto *elapsed = view->findChild<QLabel *>("elapsedTime");
            QVERIFY(timeline && goLive && elapsed);
            QVERIFY(!timeline->isEnabled());
            QVERIFY(goLive->isHidden());
            state.seekable = true;
            state.durationMs = 60000;
            state.positionMs = 45000;
            p.app.updateState(state);
            QVERIFY(timeline->isEnabled());
            QVERIFY(!goLive->isHidden());
            QCOMPARE(elapsed->text(), QStringLiteral("−0:15"));
            QCOMPARE(timeline->value(), 45000);
            state.durationMs += 1000;
            p.app.updateState(state);
            QCOMPARE(elapsed->text(), QStringLiteral("−0:16"));
            timeline->setSliderDown(true);
            timeline->setSliderPosition(35000);
            state.durationMs += 1000;
            p.app.updateState(state);
            QCOMPARE(elapsed->text(), QStringLiteral("−0:27"));
            QCOMPARE(seeks.size(), 0);
            timeline->setSliderDown(false);
            QCOMPARE(seeks.size(), 1);
            QCOMPARE(seeks.takeFirst().first().toLongLong(), 35000);
            state.status = PlaybackStatus::Paused;
            p.app.updateState(state);
            goLive->click();
            QCOMPARE(seeks.size(), 1);
            QCOMPARE(seeks.takeFirst().first().toLongLong(), state.durationMs);
            QCOMPARE(pauses.size(), 1);
            QVERIFY(!pauses.takeFirst().first().toBool());
            state.status = PlaybackStatus::Playing;
            state.seekable = false;
            state.durationMs = state.positionMs = 0;
            p.app.updateState(state);
            QVERIFY(!timeline->isEnabled());
            QVERIFY(goLive->isHidden());
        }
    }

    void volumeAndRate() {
        Player p;
        emit p.app.volumeRequested(.37);
        emit p.app.muteRequested(true);
        QVERIFY(p.app.state().muted);
        QCOMPARE(p.app.state().volume, .37);
        emit p.app.muteRequested(false);
        emit p.app.volumeRequested(0);
        emit p.app.muteRequested(false);
        QVERIFY(!p.app.state().muted);
        emit p.app.volumeRequested(std::numeric_limits<double>::quiet_NaN());
        QCOMPARE(p.app.state().volume, .37);
        emit p.app.rateRequested(1.25);
        emit p.app.rateRequested(-1);
        QCOMPARE(p.app.state().rate, 1.25);
        QTRY_COMPARE(p.store.setting("volume").toDouble(), .37);
        QCOMPARE(p.store.setting("rate").toDouble(), 1.25);
    }

    void gainAndAlbumContext() {
        MediaItem song;
        song.id = "a";
        song.kind = Kind::LocalAudio;
        song.album = "Record";
        song.author = "Artist";
        auto next = song;
        next.id = "b";
        QVERIFY(isAlbumQueue({song, next}));
        QVERIFY(!isAlbumQueue({song, song}));
        next.author = "Another";
        QVERIFY(!isAlbumQueue({song, next}));
        next.extra["albumArtist"] = song.author;
        QVERIFY(isAlbumQueue({song, next}));
        next.kind = Kind::Song;
        QVERIFY(!isAlbumQueue({song, next}));
        QCOMPARE(replayScale(song, ReplayGainMode::Album, true, -2, 4), 1.);
        constexpr double halfDb = -6.020599913279624;
        QCOMPARE(replayScale(song, ReplayGainMode::Track, false, 2., halfDb), 0.5);
        song.extra = {
            {"trackGainDb", halfDb}, {"albumGainDb", 12.}, {"trackPeak", .8}, {"albumPeak", .6}};
        QCOMPARE(replayScale(song, ReplayGainMode::Contextual, false, 0., -2.), .5);
        QCOMPARE(replayScale(song, ReplayGainMode::Contextual, true, 0., -2.), 1.25);
        QCOMPARE(replayScale(song, ReplayGainMode::Track, true, 0., -2.), .5);
        QCOMPARE(replayScale(song, ReplayGainMode::Off, true, 4., 0.), 1.);
        song.extra.remove("albumGainDb");
        QCOMPARE(replayScale(song, ReplayGainMode::Album, true, 0., -2.), .5);
    }

    void settings() {
        Player p;
        auto *player = p.views.player;
        auto *open = player->findChild<QToolButton *>("audioSettings");
        QVERIFY(open);
        open->click();
        auto *speed = player->findChild<QDoubleSpinBox *>("playbackSpeed");
        auto *pitch = player->findChild<QSpinBox *>("playbackPitch");
        auto *eq = player->findChild<QCheckBox *>("enableEqualizer");
        auto *band = player->findChild<QSlider *>("band1k");
        auto *silence = player->findChild<QCheckBox *>("skipSilence");
        auto *transition = player->findChild<QComboBox *>("songTransition");
        auto *seconds = player->findChild<QSpinBox *>("transitionSeconds");
        QVERIFY(transition && seconds);
        QVERIFY(!seconds->isEnabled());
        transition->setCurrentIndex(1);
        QVERIFY(seconds->isEnabled());
        seconds->setValue(5);
        QVERIFY(speed && pitch && eq && band && silence);
        speed->setValue(1.2);
        pitch->setValue(4);
        eq->setChecked(true);
        band->setValue(6);
        silence->setChecked(true);
        QCOMPARE(p.app.state().rate, 1.2);
        QTRY_COMPARE(p.store.setting("playbackSound").toMap().value("pitch").toInt(), 4);
        const auto settings = p.store.setting("playbackSound").toMap();
        QCOMPARE(settings.value("bands").toList().value(5).toInt(), 6);
        QVERIFY(settings.value("enableEq").toBool());
        QVERIFY(settings.value("skipSilence").toBool());
        QCOMPARE(settings.value("transition").toInt(), 1);
        QCOMPARE(settings.value("transitionSeconds").toInt(), 5);
        const auto original = p.store.profileId();
        const auto other = p.store.addProfile("Other");
        QVERIFY(p.store.switchProfile(other));
        QCOMPARE(pitch->value(), 0);
        QVERIFY(!eq->isChecked());
        QVERIFY(!silence->isChecked());
        QVERIFY(p.store.switchProfile(original));
        QCOMPARE(pitch->value(), 4);
        QCOMPARE(band->value(), 6);
        QCOMPARE(speed->value(), 1.2);
        QVERIFY(eq->isChecked());
    }

    void performanceBeforePlayback() {
        Player p;
        p.views.player->show();
        emit p.app.windowRequested("playback-performance");
        auto *dialog = p.views.player->findChild<QDialog *>("playbackPerformance");
        QVERIFY(dialog && dialog->isVisible());
        QVERIFY(!p.views.player->findChild<QWidget *>("soundPanel"));
        auto *seconds = dialog->findChild<QSpinBox *>("cacheSeconds");
        auto *memory = dialog->findChild<QSpinBox *>("cacheMiB");
        auto *threads = dialog->findChild<QSpinBox *>("decoderThreads");
        auto *acceleration = dialog->findChild<QCheckBox *>("hardwareDecoding");
        auto *prefetch = dialog->findChild<QComboBox *>("localPrefetch");
        auto *reconnect = dialog->findChild<QCheckBox *>("resumeAfterReconnect");
        auto *buttons = dialog->findChild<QDialogButtonBox *>();
        QVERIFY(seconds && memory && threads && acceleration && prefetch && reconnect && buttons);
        QCOMPARE(seconds->value(), 30);
        QCOMPARE(memory->value(), 32);
        QCOMPARE(threads->value(), 0);
        QVERIFY(acceleration->isChecked());
        QCOMPARE(prefetch->currentData().toInt(), 0);
        QVERIFY(!reconnect->isChecked());
        seconds->setValue(12);
        memory->setValue(24);
        threads->setValue(4);
        acceleration->setChecked(false);
        prefetch->setCurrentIndex(prefetch->findData(3));
        reconnect->setChecked(true);
        buttons->button(QDialogButtonBox::Save)->click();
        const auto saved = p.store.setting("playbackPerformance").toMap();
        QCOMPARE(saved.value("cacheSeconds").toInt(), 12);
        QCOMPARE(saved.value("cacheMiB").toInt(), 24);
        QCOMPARE(saved.value("decoderThreads").toInt(), 4);
        QVERIFY(!saved.value("hardwareDecoding").toBool());
        QCOMPARE(saved.value("localPrefetch").toInt(), 3);
        QVERIFY(saved.value("resumeAfterReconnect").toBool());
        QVERIFY(!p.views.player->findChild<QWidget *>("soundPanel"));
        QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        emit p.app.windowRequested("playback-performance");
        dialog = p.views.player->findChild<QDialog *>("playbackPerformance");
        QVERIFY(dialog && dialog->isVisible());
        QCOMPARE(dialog->findChild<QSpinBox *>("cacheSeconds")->value(), 12);
        const auto other = p.store.addProfile("Other");
        QVERIFY(p.store.switchProfile(other));
        QVERIFY(!dialog->isVisible());
        QVERIFY(p.store.setting("playbackPerformance").toMap().isEmpty());
    }

    void pauseWhileResolving() {
        Player p;
        p.app.play(p.pattern());
        QCOMPARE(p.app.state().status, PlaybackStatus::Loading);
        emit p.app.pauseRequested(true);
        QTRY_VERIFY(p.app.state().seekable);
        QCOMPARE(p.app.state().status, PlaybackStatus::Paused);
        emit p.app.pauseRequested(false);
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
    }

    void modeBeforeMediaLoads() {
        Player p;
        auto *mode = p.views.player->findChild<QLabel *>("playerMode");
        QVERIFY(mode);
        auto state = p.app.state();
        state.item.title = "Shared title";
        state.item.kind = Kind::Video;
        state.status = PlaybackStatus::Loading;
        p.app.updateState(state);
        QCOMPARE(mode->text(), "Watch");
        state.error = "No playable stream";
        state.status = PlaybackStatus::Error;
        p.app.updateState(state);
        QCOMPARE(mode->text(), "Watch");
        state.item.kind = Kind::Song;
        p.app.updateState(state);
        QCOMPARE(mode->text(), "Music");
        state.item.kind = Kind::Episode;
        p.app.updateState(state);
        QCOMPARE(mode->text(), "Podcast");
        state.item.kind = Kind::LocalVideo;
        p.app.updateState(state);
        QCOMPARE(mode->text(), "Watch");
    }

    void privateAndUnleasedSources() {
        Player p;
        QSignalSpy notices(&p.app, &App::notification);
        Source invalid;
        invalid.item.kind = Kind::Video;
        invalid.url = QUrl("https://example.invalid/watch");
        emit p.app.playRequested(invalid, 0);
        QCOMPARE(p.app.state().status, PlaybackStatus::Error);
        QCOMPARE(notices.count(), 1);
        QVERIFY(!p.views.player->findChild<QWidget *>("soundPanel"));
        invalid.item.kind = Kind::Episode;
        emit p.app.playRequested(invalid, 0);
        QVERIFY(!p.views.player->findChild<QWidget *>("soundPanel"));
        invalid.lease = std::make_shared<int>(1);
        invalid.url = QUrl("http://127.0.0.1:1234/media");
        invalid.audioUrl = QUrl("http://127.0.0.1:2345/audio");
        emit p.app.playRequested(invalid, 0);
        QVERIFY(!p.views.player->findChild<QWidget *>("soundPanel"));
    }

    void segmentsRequireConsent() {
        Player p;
        SponsorSegments sponsored(p.app);
        Source source;
        source.lease = std::make_shared<int>(5);
        source.item.id = "video000001";
        source.item.isPublic = true;
        QSignalSpy requests(&p.app, &App::queryRequested);
        sponsored.load(source);
        QCoreApplication::processEvents();
        QCOMPARE(requests.count(), 0);
        source.item.isPublic = false;
        sponsored.load(source);
        p.store.setSetting("sponsorBlock", true);
        QCoreApplication::processEvents();
        QCOMPARE(requests.count(), 0);
        source.item.isPublic = true;
        p.store.setSetting("incognito", true);
        sponsored.load(source);
        QCoreApplication::processEvents();
        QCOMPARE(requests.count(), 0);
        p.store.setSetting("incognito", false);
        QTRY_COMPARE(requests.count(), 1);
        const auto request = requests.takeFirst();
        const auto query = request.last().value<Query>();
        QCOMPARE(query.type, QueryType::SponsorSegments);
        QCOMPARE(query.id, source.item.id);
        Result result;
        result.extra["segments"] =
            QJsonArray{QJsonObject{{"startMs", 3000}, {"endMs", 5000}, {"category", "sponsor"}},
                       QJsonObject{{"startMs", 1000}, {"endMs", 3200}, {"category", "sponsor"}},
                       QJsonObject{{"startMs", 6000}, {"endMs", 7500}, {"category", "other"}},
                       QJsonObject{{"startMs", 8000}, {"endMs", 7999}, {"category", "sponsor"}}};
        emit p.app.queryFinished(request.first().toULongLong(), result);
        QCOMPARE(sponsored.actionAt(999, 10000).endMs, -1);
        QCOMPARE(sponsored.actionAt(1000, 10000).endMs, 5000);
        QCOMPARE(sponsored.actionAt(1010, 10000).endMs, -1);
        QCOMPARE(sponsored.actionAt(5000, 10000).endMs, -1);
        QCOMPARE(sponsored.actionAt(6500, 10000).endMs, -1);
        QCOMPARE(sponsored.actionAt(8100, 10000).endMs, -1);
        p.store.setSetting("sponsorBlock", false);
        QCOMPARE(sponsored.actionAt(2000, 10000).endMs, -1);
        p.store.setSetting("sponsorBlock", true);
        QTRY_COMPARE(requests.count(), 1);
        sponsored.clear();
        emit p.app.queryFinished(requests.first().first().toULongLong(), result);
        QCOMPARE(sponsored.actionAt(2500, 10000).endMs, -1);
    }

    void sponsorSettings() {
        Player p;
        p.views.player->show();
        emit p.app.windowRequested("sponsor-settings");
        auto *dialog = p.views.player->findChild<QDialog *>("sponsorDialog");
        QVERIFY(dialog && dialog->isVisible());
        auto *enabled = dialog->findChild<QCheckBox *>("sponsorEnabled");
        auto *intro = dialog->findChild<QComboBox *>("sponsorPolicy_intro");
        auto *reset = dialog->findChild<QPushButton *>("sponsorDefaults");
        auto *privacy = dialog->findChild<QLabel *>("sponsorPrivacy");
        QVERIFY(enabled && intro && reset && privacy);
        QVERIFY(!enabled->isChecked() && !intro->isEnabled());
        enabled->click();
        QVERIFY(p.store.setting("sponsorBlock").toBool());
        QVERIFY(intro->isEnabled() && !reset->isEnabled());
        QCOMPARE(sponsorPolicy(p.store, "sponsor"), SponsorPolicy::Skip);
        QCOMPARE(sponsorPolicy(p.store, "music_offtopic"), SponsorPolicy::Skip);
        QCOMPARE(intro->currentData().toInt(), int(SponsorPolicy::Off));
        intro->setCurrentIndex(intro->findData(int(SponsorPolicy::Prompt)));
        QCOMPARE(sponsorPolicy(p.store, "intro"), SponsorPolicy::Prompt);
        QVERIFY(reset->isEnabled());
        p.store.setSetting("incognito", true);
        QVERIFY(privacy->isVisible());
        reset->click();
        QCOMPARE(sponsorPolicy(p.store, "intro"), SponsorPolicy::Off);
        QCOMPARE(intro->currentData().toInt(), int(SponsorPolicy::Off));
        QVERIFY(enabled->isChecked());
        p.store.setSetting("sponsorBlock", false);
        QVERIFY(!enabled->isChecked() && !intro->isEnabled());
        enabled->click();
        intro->setCurrentIndex(intro->findData(int(SponsorPolicy::Prompt)));
        const auto original = p.store.profileId();
        const auto secondary = p.store.addProfile("Separate");
        QVERIFY(!secondary.isEmpty());
        QVERIFY(p.store.switchProfile(secondary));
        QVERIFY(!dialog->isVisible());
        QVERIFY(!p.store.setting("sponsorBlock", false).toBool());
        QCOMPARE(sponsorPolicy(p.store, "intro"), SponsorPolicy::Off);
        QVERIFY(p.store.switchProfile(original));
        QVERIFY(p.store.setting("sponsorBlock").toBool());
        QCOMPARE(sponsorPolicy(p.store, "intro"), SponsorPolicy::Prompt);
    }

    void sponsorPromptAndReplay() {
        Player p;
        QFile pattern(p.pattern().url.toLocalFile());
        QVERIFY(pattern.open(QIODevice::ReadOnly));
        const auto body = pattern.readAll();
        QTcpServer server;
        QVERIFY(test::serveMedia(server, body, "application/octet-stream", body.size()));
        p.store.setSetting("sponsorBlock", true);
        setSponsorPolicy(p.store, "intro", SponsorPolicy::Prompt);
        connect(&p.app, &App::queryRequested, this, [&](quint64 id, const Query &query) {
            if (query.type != QueryType::SponsorSegments)
                return;
            Result result;
            result.extra["segments"] =
                QJsonArray{QJsonObject{{"startMs", 200}, {"endMs", 1800}, {"category", "intro"}},
                           QJsonObject{{"startMs", 2000}, {"endMs", 3500}, {"category", "sponsor"}}};
            emit p.app.queryFinished(id, result);
        });
        p.views.player->show();
        p.views.transport->show();
        auto *full = p.views.player->findChild<QToolButton *>("sponsorAction");
        auto *bar = p.views.transport->findChild<QToolButton *>("sponsorAction");
        QVERIFY(full && bar && full->isHidden() && bar->isHidden());
        Source source;
        source.lease = std::make_shared<int>(5);
        source.item.id = "video000001";
        source.item.isPublic = true;
        source.item.durationMs = 6000;
        source.url = QUrl(QString("http://127.0.0.1:%1/pattern").arg(server.serverPort()));
        QSignalSpy seeks(&p.app, &App::seekRequested);
        emit p.app.playRequested(source, 0);
        QTRY_VERIFY(full->isVisible() && bar->isVisible());
        QVERIFY(full->accessibleName().startsWith("Skip"));
        QVERIFY(seeks.isEmpty());
        full->click();
        QCOMPARE(seeks.count(), 1);
        QCOMPARE(seeks.first().first().toLongLong(), 1800);
        QTRY_COMPARE(seeks.count(), 2);
        QCOMPARE(seeks.last().first().toLongLong(), 3500);
        QVERIFY(bar->accessibleName().startsWith("Play once"));
        QTRY_VERIFY(p.app.state().positionMs >= 3500);
        emit p.app.pauseRequested(true);
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Paused);
        bar->click();
        QCOMPARE(seeks.count(), 3);
        QCOMPARE(seeks.last().first().toLongLong(), 2000);
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        QTRY_VERIFY(p.app.state().positionMs >= 2000 && p.app.state().positionMs < 3500);
        QVERIFY(full->isHidden() && bar->isHidden());
        QTRY_VERIFY(p.app.state().positionMs >= 3500);
        QCOMPARE(seeks.count(), 3);
        emit p.app.seekRequested(400);
        QTRY_VERIFY(full->isVisible() && bar->isVisible());
        p.store.setSetting("incognito", true);
        QVERIFY(full->isHidden() && bar->isHidden());
        full->click();
        QCOMPARE(seeks.count(), 4);
        p.app.stop();
    }

    void sleepTimerAcrossTracks() {
        Player p;
        p.views.player->show();
        const auto first = p.pattern();
        auto second = first;
        second.id = "second";
        p.app.playQueue({first, second});
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        auto *sleep = p.views.player->findChild<QToolButton *>("sleepTimer");
        QVERIFY(sleep);
        auto timerMenu = [sleep, &p] {
            sleep->click();
            return p.views.player->findChild<QMenu *>("sleepMenu");
        };
        auto *menu = timerMenu();
        QVERIFY(menu && !menu->actions().isEmpty());
        menu->actions().first()->trigger();
        menu->close();
        QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        p.app.next();
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        QCOMPARE(p.app.state().item.id, second.id);
        menu = timerMenu();
        QVERIFY(menu && menu->actions().last()->isEnabled());
        p.app.stop();
        QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        menu = timerMenu();
        QVERIFY(menu && !menu->actions().last()->isEnabled());
    }

    void customVideoTimerClosesWhenPlaybackChanges() {
        Player p;
        p.views.player->show();
        const auto first = p.pattern();
        auto second = first;
        second.id = "second";
        p.app.playQueue({first, second});
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        auto *timer = p.views.player->findChild<QToolButton *>("sleepTimer");
        QVERIFY(timer);
        timer->click();
        auto *custom = timer->findChild<QAction *>("customSleepTimer");
        QVERIFY(custom && custom->isEnabled());
        custom->trigger();
        QPointer<QDialog> dialog = p.views.player->findChild<QDialog *>("sleepDialog");
        QVERIFY(dialog && dialog->isVisible());
        auto *minutes = dialog->findChild<QSpinBox *>("sleepMinutes");
        auto *stop = dialog->findChild<QCheckBox *>("sleepStopPlayback");
        auto *tracks = dialog->findChild<QSpinBox *>("sleepTracks");
        QVERIFY(minutes && stop && tracks);
        QCOMPARE(minutes->minimum(), 1);
        QCOMPARE(minutes->maximum(), 360);
        QCOMPARE(minutes->value(), 5);
        QVERIFY(stop->isVisible() && stop->isChecked());
        QVERIFY(!tracks->isVisible());
        p.app.next();
        QTRY_VERIFY(!dialog || !dialog->isVisible());
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        QCOMPARE(p.app.state().item.id, second.id);
        p.app.stop();
    }

    void naturalCompletionAdvancesOnlyOnce() {
        Player p;
        p.views.player->show();
        auto shortClip = p.pattern();
        auto following = shortClip;
        following.id = "following";
        shortClip.extra["cueEndUs"] = 1500000;
        shortClip.durationMs = 500;
        QSignalSpy opened(&p.app, &App::playRequested);
        p.app.playQueue({shortClip, following});
        QTRY_COMPARE(p.app.state().item.id, following.id);
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        QCOMPARE(p.app.currentIndex(), 1);
        QCOMPARE(opened.count(), 2);
        p.app.stop();
    }

    void interruptedSourceIsNotCompleted() {
        Player p;
        p.views.player->show();
        auto item = p.pattern();
        const auto patternUrl = item.url;
        item.kind = Kind::Video;
        item.url.clear();
        item.isPublic = true;
        item.extra["cueEndUs"] = 1500000;
        int resolutions = 0;
        connect(&p.app, &App::resolveRequested, &p.app, [&](quint64 id, const MediaItem &requested) {
            ++resolutions;
            Source source;
            source.item = requested;
            source.url = patternUrl;
            source.instanceId = resolutions == 1 ? "primary" : "backup";
            source.extra["failedInstances"] = requested.extra["failedInstances"].toArray();
            source.extra["noRetry"] = resolutions > 1;
            source.retryable = [] { return true; };
            emit p.app.resolved(id, source);
        });
        QSignalSpy notices(&p.app, &App::notification);
        p.app.play(item);
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Error);
        QVERIFY(p.app.state().error.contains("interrupted"));
        QCOMPARE(resolutions, 2);
        QCOMPARE(notices.count(), 1);
    }

    void liveWindowIgnoresVideoMetadata() {
        Player p;
        auto live = p.pattern();
        live.live = true;
        p.app.play(live, 2000);
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        QTRY_VERIFY(p.app.state().seekable);
        QCOMPARE(p.app.state().durationMs, 6000);
        QVERIFY(p.app.state().positionMs < 2000);
        emit p.app.pauseRequested(true);
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Paused);
        emit p.app.seekRequested(3000);
        QTRY_VERIFY(qAbs(p.app.state().positionMs - 3000) < 100);
        p.app.stop();
        QCOMPARE(p.store.progress(live), 0);
    }

    void clipSeekingAndStop() {
        Player p;
        p.views.player->resize(800, 500);
        p.views.player->show();
        p.app.play(p.pattern());
        QTRY_VERIFY(p.app.state().status != PlaybackStatus::Loading);
        QVERIFY2(p.app.state().status == PlaybackStatus::Playing, qPrintable(p.app.state().error));
        QTRY_VERIFY(p.app.state().seekable);
        QCOMPARE(p.app.state().durationMs, 4000);
        auto *play = p.views.player->findChild<QToolButton *>("playerPlay");
        QVERIFY(play);
        play->click();
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Paused);
        emit p.app.seekRequested(1500);
        QTRY_VERIFY(qAbs(p.app.state().positionMs - 1500) < 100);
        auto remote = p.app.state();
        remote.casting = true;
        remote.positionMs = 3200;
        p.app.updateState(remote);
        emit p.app.pauseRequested(false);
        emit p.app.seekRequested(2000);
        QCOMPARE(p.app.state().status, PlaybackStatus::Paused);
        QCOMPARE(p.app.state().positionMs, 3200);
        auto *volume = p.views.player->findChild<QSlider *>("playerVolume");
        QVERIFY(volume && volume->isHidden());
        remote.casting = false;
        p.app.updateState(remote);
        emit p.app.seekRequested(2000);
        QTRY_VERIFY(qAbs(p.app.state().positionMs - 2000) < 100);
        p.app.stop();
        QCOMPARE(p.app.state().status, PlaybackStatus::Stopped);
        QVERIFY(!p.app.state().seekable);
        QVERIFY(!p.app.state().hasVideo);
        QCOMPARE(p.app.queue().size(), 1);
        p.app.toggle();
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        p.app.clearQueue();
        QCOMPARE(p.app.state().status, PlaybackStatus::Stopped);
        QCOMPARE(p.app.currentIndex(), -1);
    }
};

QTEST_MAIN(PlaybackTest)
#include "playback_test.moc"
