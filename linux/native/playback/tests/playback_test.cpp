#include "media_relay.h"
#include "core/modules.h"
#include "core/sources.h"
#include "playback/sponsor_notice.h"
#include "playback/sound_panel.h"
#include "playback/transport_button.h"
#include "playback/video_surface.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDataStream>
#include <QDialog>
#include <QDialogButtonBox>
#include <QDoubleSpinBox>
#include <QFile>
#include <QGraphicsOpacityEffect>
#include <QLabel>
#include <QMenu>
#include <QPointer>
#include <QPushButton>
#include <QScrollArea>
#include <QSignalSpy>
#include <QSlider>
#include <QSpinBox>
#include <QStackedWidget>
#include <QTemporaryDir>
#include <QTest>
#include <QTimeLine>
#if QT_VERSION >= QT_VERSION_CHECK(6, 12, 0)
#include <QAccessibilityHints>
#include <QApplication>
#include <QStyleHints>
#endif
#include <algorithm>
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

    QMenu *sleepMenu() const {
        auto *options = views.player->findChild<QToolButton *>("playbackOptions");
        if (!options || !options->isVisible())
            return nullptr;
        options->click();
        auto *menu = options->findChild<QMenu *>("playerMenu");
        if (!menu)
            return nullptr;
        for (auto *action : menu->actions()) {
            if (action->text() == "Sleep timer…" && action->isEnabled()) {
                menu->close();
                action->trigger();
                return options->findChild<QMenu *>("sleepMenu");
            }
        }
        return nullptr;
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

struct MatchedSong {
    MediaItem song;
    QUrl url;
    QByteArray wav;

    void prepare(Player &player) {
        constexpr quint32 rate = 8000;
        const QByteArray silence(4 * rate * sizeof(qint16), 0);
        QDataStream stream(&wav, QIODevice::WriteOnly);
        stream.setByteOrder(QDataStream::LittleEndian);
        stream.writeRawData("RIFF", 4);
        stream << quint32(36 + silence.size());
        stream.writeRawData("WAVEfmt ", 8);
        stream << quint32(16) << quint16(1) << quint16(1) << rate << quint32(rate * 2) << quint16(2)
               << quint16(16);
        stream.writeRawData("data", 4);
        stream << quint32(silence.size());
        stream.writeRawData(silence.constData(), silence.size());
        QFile file(player.root.filePath("matched.wav"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        QCOMPARE(file.write(wav), wav.size());
        file.close();
        MediaItem local;
        local.kind = Kind::LocalAudio;
        local.url = QUrl::fromLocalFile(file.fileName());
        local.extra["libraryPath"] = true;
        url = local.url;
        auto &sources = PlaybackSources::forApp(player.app);
        sources.localSong = [local](const MediaItem &) { return local; };
        player.app.setLocalValidator([local](const MediaItem &item) { return item.url == local.url; });
        song.kind = Kind::Song;
        song.id = "song0000001";
        song.isPublic = true;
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
        state.hasVideo = true;
        p.views.player->resize(800, 500);
        p.views.player->show();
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

    void videoSettingsApplyToPlayback() {
        Player p;
        auto *page = p.views.player;
        page->resize(1000, 600);
        page->show();
        p.app.play(p.pattern());
        emit p.app.pauseRequested(true);
        QTRY_VERIFY(p.app.state().hasVideo && p.app.state().seekable);
        auto *options = page->findChild<QToolButton *>("playbackOptions");
        auto *sound = page->findChild<SoundPanel *>();
        QVERIFY(options && sound);
        options->click();
        QPointer<QMenu> menu = options->findChild<QMenu *>("videoSettingsMenu");
        QVERIFY(menu);
        auto *stable = menu->findChild<QAction *>("stableVolume");
        auto *voice = menu->findChild<QAction *>("voiceBoost");
        auto *ambient = menu->findChild<QAction *>("ambientMode");
        QVERIFY(stable && voice && ambient);
        QCOMPARE(stable->isChecked(), sound->stableVolume());
        QCOMPARE(voice->isChecked(), sound->voiceBoost());
        QVERIFY(ambient->isChecked());
        for (auto *action : {stable, voice, ambient}) {
            QVERIFY(menu->actions().contains(action) && action->isCheckable() && action->isEnabled());
            const bool before = action->isChecked();
            action->trigger();
            QVERIFY(menu);
            QCOMPARE(action->isChecked(), !before);
        }
        QCOMPARE(sound->stableVolume(), stable->isChecked());
        QCOMPARE(sound->voiceBoost(), voice->isChecked());
        QVERIFY(!p.store.setting("ambientMode", true).toBool());
        QVERIFY(!sound->isVisible());
        for (const auto *name : {"videoSleep", "videoCaptions", "videoSpeed"}) {
            auto *action = menu->findChild<QAction *>(name);
            QVERIFY2(action && menu->actions().contains(action) && action->menu(), name);
        }
        auto *speed = menu->findChild<QAction *>("videoSpeed")->menu();
        QAction *preset = nullptr;
        for (auto *action : speed->actions())
            if (action->data().toDouble() == 1.25)
                preset = action;
        QVERIFY(preset && preset->isEnabled());
        QSignalSpy rates(&p.app, &App::rateRequested);
        preset->trigger();
        QCOMPARE(rates.size(), 1);
        QCOMPARE(rates.first().first().toDouble(), 1.25);
        QCOMPARE(p.app.state().rate, 1.25);
    }

    void videoSettingsDismissWithoutLeavingMenus() {
        Player p;
        auto *page = p.views.player;
        page->resize(1000, 600);
        page->show();
        auto *video = page->findChild<VideoSurface *>("videoSurface");
        auto *options = page->findChild<QToolButton *>("playbackOptions");
        QVERIFY(video && options);
        const auto first = p.pattern();
        auto second = first;
        second.id = "second";
        p.app.playQueue({first, second});
        emit p.app.pauseRequested(true);
        enum class Dismiss { Gear, Escape, Close, CloseSubmenu, Next, Stop };
        for (auto by : {Dismiss::Gear, Dismiss::Escape, Dismiss::Close, Dismiss::CloseSubmenu,
                        Dismiss::Next, Dismiss::Stop}) {
            QTRY_VERIFY(p.app.state().hasVideo && p.app.state().seekable);
            video->showControls();
            QVERIFY(video->isAncestorOf(options));
            QTRY_COMPARE(video->childAt(options->mapTo(video, options->rect().center())), options);
            QTest::mouseClick(options, Qt::LeftButton);
            QPointer<QWidget> panel = video->findChild<QWidget *>("videoSettings");
            QPointer<QMenu> menu = options->findChild<QMenu *>("playerMenu");
            QVERIFY(panel && menu);
            QVERIFY(!menu->isVisible() && !panel->isWindow());
            QTRY_VERIFY(panel && panel->isVisible());
            QVERIFY(video->rect().contains(QRect(panel->mapTo(video, QPoint()), panel->size())));
            QCOMPARE(page->findChildren<QWidget *>("videoSettings").size(), 1);
            QCOMPARE(options->findChildren<QMenu *>("videoSettingsMenu").size(), 1);
            switch (by) {
            case Dismiss::Gear:
                QCOMPARE(video->childAt(options->mapTo(video, options->rect().center())), options);
                QTest::mouseClick(options, Qt::LeftButton);
                break;
            case Dismiss::Escape:
                QTest::keyClick(panel, Qt::Key_Escape);
                break;
            case Dismiss::Close:
            case Dismiss::CloseSubmenu: {
                auto *close = panel->findChild<QToolButton *>("videoSettingsClose");
                QVERIFY(close && close->isVisible());
                if (by == Dismiss::CloseSubmenu) {
                    const auto rows = panel->findChildren<QAbstractButton *>();
                    const auto speed = std::find_if(rows.cbegin(), rows.cend(), [](auto *row) {
                        return row->text() == "Playback speed";
                    });
                    QVERIFY(speed != rows.cend());
                    (*speed)->click();
                    auto *back = panel->findChild<QAbstractButton *>("videoSettingsBack");
                    QVERIFY(back && back->isVisible());
                    QVERIFY(!back->geometry().intersects(close->geometry()));
                }
                QCOMPARE(panel->childAt(close->geometry().center()), close);
                QTest::mouseClick(close, Qt::LeftButton);
                break;
            }
            case Dismiss::Next:
                p.app.next();
                emit p.app.pauseRequested(true);
                QTRY_COMPARE(p.app.state().item.id, second.id);
                break;
            case Dismiss::Stop:
                p.app.stop();
                break;
            }
            QTRY_VERIFY(!panel && !menu);
        }
    }

    void directCaptionsCloseOnSelectionOrSecondClick() {
        Player p;
        auto *page = p.views.player;
        page->resize(1000, 600);
        page->show();
        p.app.play(p.pattern());
        emit p.app.pauseRequested(true);
        QTRY_VERIFY(p.app.state().hasVideo && p.app.state().seekable);
        auto *captions = page->findChild<QToolButton *>("playerCaptions");
        QVERIFY(captions && captions->isEnabled());
        for (bool chooseOff : {false, true}) {
            captions->click();
            QPointer<QWidget> panel = page->findChild<QWidget *>("videoSettings");
            QVERIFY(panel && panel->isVisible());
            if (chooseOff) {
                const auto rows = panel->findChildren<QAbstractButton *>();
                const auto off = std::find_if(rows.cbegin(), rows.cend(), [](auto *row) { return row->text() == "Off"; });
                QVERIFY(off != rows.cend());
                (*off)->click();
            } else {
                captions->click();
            }
            QTRY_VERIFY(!panel);
        }
        QCOMPARE(p.app.state().status, PlaybackStatus::Paused);
    }

    void videoGesturesUseClipRelativeChapters() {
        Player p;
        auto clip = p.pattern();
        clip.extra["chapters"] = QJsonArray{QJsonObject{{"startMs", 0}}, QJsonObject{{"startMs", 1000}},
                                            QJsonObject{{"startMs", 3000}}, QJsonObject{{"startMs", 5000}}};
        auto *video = p.views.player->findChild<VideoSurface *>("videoSurface");
        auto *back = p.views.player->findChild<QToolButton *>("collapsePlayer");
        QVERIFY(video && back);
        p.app.play(clip);
        emit p.app.pauseRequested(true);
        QTRY_VERIFY(p.app.state().seekable && p.app.state().hasVideo);
        QSignalSpy seeks(&p.app, &App::seekRequested);
        emit video->chapterStepRequested(true);
        QCOMPARE(seeks.count(), 1);
        QCOMPARE(seeks.takeFirst().at(0).toLongLong(), 2000);
        QTRY_VERIFY(p.app.state().positionMs >= 2000);
        emit video->chapterStepRequested(true);
        QVERIFY(seeks.isEmpty());
        emit video->chapterStepRequested(false);
        QCOMPARE(seeks.count(), 1);
        QCOMPARE(seeks.takeFirst().at(0).toLongLong(), 0);
        QVERIFY(back->isHidden());
        emit p.app.windowRequested("fullscreen-video");
        QVERIFY(video->isFullscreen());
        emit p.app.windowRequested("fullscreen-video");
        QVERIFY(!video->isFullscreen());
    }

    void detachedVideoEpisodeUsesDirectionalSeekLabels() {
        Player p;
        MediaItem episode;
        episode.kind = Kind::Episode;
        episode.id = "episode";
        episode.url = QUrl("https://fixture.invalid/episode.mp4");
        episode.extra["mime"] = "video/mp4";
        QSignalSpy resolves(&p.app, &App::resolveRequested);
        p.app.play(episode);
        emit p.app.pauseRequested(true);
        QTRY_COMPARE(resolves.size(), 1);
        Source source;
        source.item = episode;
        source.url = p.pattern().url;
        emit p.app.resolved(resolves.first().first().toULongLong(), source);
        QTRY_VERIFY(p.app.state().hasVideo && p.app.state().seekable);
        auto *video = p.views.player->findChild<VideoSurface *>("videoSurface");
        QVERIFY(video);
        video->togglePictureInPicture();
        auto *pip = video->findChild<QWidget *>("detachedVideo");
        QVERIFY(pip);
        auto labels = [pip] {
            QStringList names;
            for (auto *button : pip->findChildren<QToolButton *>())
                names << button->accessibleName();
            return names;
        };
        QVERIFY(labels().contains("Back 15 seconds"));
        QVERIFY(labels().contains("Forward 30 seconds"));
        p.store.setSetting("skipStep", 20);
        QVERIFY(labels().contains("Back 15 seconds"));
        QVERIFY(labels().contains("Forward 30 seconds"));
        auto *close = pip->findChild<QToolButton *>("exitDetached");
        QVERIFY(close && close->isVisible());
        QCOMPARE(close->accessibleName(), "Close picture in picture");
        QTest::mouseClick(close, Qt::LeftButton);
        QVERIFY(!video->isPictureInPicture());
        QVERIFY(!pip->isVisible());
        QCOMPARE(p.app.state().status, PlaybackStatus::Paused);
    }

    void startupPublishesOnlyChangedProperties_data() {
        QTest::addColumn<bool>("music");
        QTest::addColumn<int>("duration");
        QTest::newRow("video cue") << false << 4000;
        QTest::newRow("matched song") << true << 4000;
        QTest::newRow("corrected song duration") << true << 5000;
    }

    void startupPublishesOnlyChangedProperties() {
        QFETCH(bool, music);
        QFETCH(int, duration);
        Player p;
        MediaItem item;
        if (music) {
            MatchedSong track;
            track.prepare(p);
            QVERIFY(track.url.isLocalFile());
            item = track.song;
        } else {
            item = p.pattern();
        }
        item.durationMs = duration;

        PlayerState previous;
        QSignalSpy states(&p.app, &App::stateChanged);
        connect(&p.app, &App::playRequested, p.views.player, [&] {
            previous = p.app.state();
            states.clear();
        }, Qt::SingleShotConnection);
        p.app.play(item);
        QTRY_VERIFY(p.app.state().status == PlaybackStatus::Playing && p.app.state().seekable);
        QTRY_COMPARE(p.app.state().durationMs, 4000);
        QCOMPARE(p.app.state().hasVideo, !music);
        QCOMPARE(p.app.state().item.key(), item.key());
        QCOMPARE(previous.durationMs, duration);
        QVERIFY(!states.isEmpty());
        for (const auto &args : states) {
            const auto state = args.first().value<PlayerState>();
            QVERIFY(state.status != previous.status || state.durationMs != previous.durationMs ||
                    state.seekable != previous.seekable || state.positionMs != previous.positionMs ||
                    state.bufferedMs != previous.bufferedMs);
            previous = state;
        }
    }

    void artworkFollowsVisibilityAndPreferences_data() {
        QTest::addColumn<bool>("library");
        QTest::newRow("matched song") << true;
        QTest::newRow("song thumbnail") << false;
    }

    void artworkFollowsVisibilityAndPreferences() {
        QFETCH(bool, library);
        Player p;
        MatchedSong track;
        track.prepare(p);
        QVERIFY(track.url.isLocalFile());
        track.song.thumbnail = QUrl("https://fixture.invalid/cover");
        p.store.setSetting("autoplayNext", false);
        p.store.setSetting("showThumbnails", false);
        p.views.player->show();
        QSignalSpy images(&p.app, &App::imageRequested);
        QSignalSpy covers(&p.app, &App::localImageRequested);
        QSignalSpy cancelled(&p.app, &App::cancelRequested);
        if (!library)
            PlaybackSources::forApp(p.app).localSong = {};
        QSignalSpy resolve(&p.app, &App::resolveRequested);
        p.app.play(track.song);
        if (!library) {
            QTRY_COMPARE(resolve.size(), 1);
            Source source;
            source.item = track.song;
            source.url = track.url;
            emit p.app.resolved(resolve.first().first().toULongLong(), source);
        }
        QTRY_VERIFY(p.app.state().status == PlaybackStatus::Playing && p.app.state().seekable);
        QVERIFY(images.isEmpty() && covers.isEmpty());

        p.views.player->hide();
        p.store.setSetting("showThumbnails", true);
        QCoreApplication::processEvents();
        QVERIFY(images.isEmpty() && covers.isEmpty());
        p.views.player->show();
        auto &requests = library ? covers : images;
        QTRY_COMPARE(requests.size(), 1);
        const auto id = requests.first().first().toULongLong();
        QCOMPARE(requests.first().at(2).toSize(), QSize(900, 900));
        const auto key = library ? "localMusicArtwork" : "showThumbnails";
        p.store.setSetting(key, false);
        QVERIFY(cancelled.contains({id}));
        auto *stage = p.views.player->findChild<QStackedWidget *>();
        QVERIFY(stage && stage->currentWidget());
        const auto coverColor = [stage] {
            const auto image = stage->currentWidget()->grab().toImage();
            return image.pixelColor(image.rect().center());
        };
        QImage cover(8, 8, QImage::Format_RGB32);
        cover.fill(Qt::magenta);
        const auto placeholder = coverColor();
        emit p.app.imageReady(id, cover);
        QCOMPARE(coverColor(), placeholder);
        p.store.setSetting(key, true);
        QTRY_COMPARE(requests.size(), 2);
        const auto replacement = requests.last().first().toULongLong();
        QVERIFY(replacement != id);
        emit p.app.imageReady(replacement, cover);
        QCOMPARE(coverColor(), QColor(Qt::magenta));

        p.app.finished();
        p.app.clearQueue();
        p.store.setSetting(key, false);
        p.store.setSetting(key, true);
        QCoreApplication::processEvents();
        QCOMPARE(requests.size(), 2);
        QVERIFY((library ? images : covers).isEmpty());
    }

    void downloadMenuUsesResolvedSongSource() {
        Player p;
        MatchedSong track;
        track.prepare(p);
        QVERIFY(track.url.isLocalFile());
        const auto &song = track.song;
        const auto &wav = track.wav;
        p.app.play(song);
        QTRY_COMPARE(p.app.source().url, track.url);
        QCOMPARE(p.app.state().item.key(), song.key());
        QVERIFY(!p.app.state().item.url.isLocalFile());
        auto check = [&](bool available) {
            for (auto *view : {p.views.player, p.views.transport}) {
                auto *options = view->findChild<QToolButton *>("playbackOptions");
                QVERIFY(options);
                options->click();
                auto *menu = options->findChild<QMenu *>("playerMenu");
                QVERIFY(menu);
                QStringList actions;
                for (auto *action : menu->actions())
                    actions << action->text();
                menu->close();
                QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
                QVERIFY(actions.contains("Details"));
                QCOMPARE(actions.contains("Download"), available);
            }
        };
        check(false);
        PlaybackSources::forApp(p.app).localSong = {};
        QTcpServer server;
        QVERIFY(test::serveMedia(server, wav, "audio/wav", wav.size()));
        Source remote;
        remote.lease = std::make_shared<int>(1);
        remote.item = song;
        remote.url = QUrl(QString("http://127.0.0.1:%1/song").arg(server.serverPort()));
        QSignalSpy resolves(&p.app, &App::resolveRequested);
        p.app.play(song);
        QTRY_COMPARE(resolves.size(), 1);
        emit p.app.resolved(resolves.first().first().toULongLong(), remote);
        QCOMPARE(p.app.source().url, remote.url);
        check(true);
    }

    void transcriptMenuMatchesTransportAvailability() {
        Player p;
        QFile pattern(p.pattern().url.toLocalFile());
        QVERIFY(pattern.open(QIODevice::ReadOnly));
        const auto body = pattern.readAll();
        QTcpServer server;
        QVERIFY(test::serveMedia(server, body, "application/octet-stream", body.size()));
        Source source;
        source.lease = std::make_shared<int>(1);
        source.url = QUrl(QString("http://127.0.0.1:%1/pattern").arg(server.serverPort()));
        source.item.id = "video000001";
        source.item.instanceId = "fixture";
        source.item.extra["captions"] = QJsonArray{QJsonObject{{"label", "English"}}};
        p.views.player->resize(1000, 600);
        p.views.player->show();
        auto *options = p.views.player->findChild<QToolButton *>("playbackOptions");
        auto *copy = p.views.player->findChild<QToolButton *>("copyTranscript");
        auto *show = p.views.player->findChild<QToolButton *>("showTranscript");
        QVERIFY(options && copy && show);
        QSignalSpy resolves(&p.app, &App::resolveRequested);
        p.app.play(source.item);
        QTRY_COMPARE(resolves.size(), 1);
        emit p.app.resolved(resolves.first().first().toULongLong(), source);
        auto state = p.app.state();
        auto check = [&](bool available) {
            p.app.updateState(state);
            QCOMPARE(copy->isEnabled(), available);
            QCOMPARE(show->isEnabled(), available);
            options->click();
            auto *menu = options->findChild<QMenu *>("playerMenu");
            QVERIFY(menu);
            QStringList actions;
            for (auto *action : menu->actions())
                actions << action->text();
            if (available) {
                state.status = PlaybackStatus::Loading;
                p.app.updateState(state);
                for (auto *action : menu->actions())
                    if (action->text() == "Copy transcript" || action->text() == "Open transcript…")
                        QVERIFY(!action->isEnabled());
                state.status = PlaybackStatus::Paused;
                p.app.updateState(state);
            }
            menu->close();
            QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
            QCOMPARE(actions.contains("Copy transcript"), available);
            QCOMPARE(actions.contains("Open transcript…"), available);
        };
        state.status = PlaybackStatus::Loading;
        check(false);
        state.status = PlaybackStatus::Paused;
        check(true);
        state.item.instanceId.clear();
        check(false);
        state.item.instanceId = "fixture";
        state.item.id = "invalid";
        check(false);
        state.item.id = source.item.id;
        state.item.extra["captions"] = QJsonArray{QJsonObject{{"label", "  "}}};
        check(false);
        source.lease.reset();
        source.url = QUrl::fromLocalFile(pattern.fileName());
        p.app.play(source.item);
        QTRY_COMPARE(resolves.size(), 2);
        emit p.app.resolved(resolves.last().first().toULongLong(), source);
        state = p.app.state();
        state.status = PlaybackStatus::Paused;
        check(false);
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

    void videoStartupShowsLoadingUntilReady() {
        Player p;
        p.views.player->resize(800, 500);
        p.views.player->show();
        auto *video = p.views.player->findChild<QWidget *>("videoSurface");
        auto *loading = p.views.player->findChild<QWidget *>("videoLoading");
        QVERIFY(video && loading);
        auto *rotation = loading->findChild<QTimeLine *>();
        QVERIFY(rotation);
        QCOMPARE(rotation->state(), QTimeLine::NotRunning);
        MediaItem item;
        item.kind = Kind::Video;
        item.id = "video000001";
        QSignalSpy resolves(&p.app, &App::resolveRequested);
        p.app.play(item);
        QVERIFY(loading->isVisible() && !video->isVisible());
        QTRY_COMPARE(resolves.size(), 1);
        const auto frame = loading->grab().toImage();
        const auto outside = loading->palette().color(QPalette::Window);
        const auto inset = qRound(8 * frame.devicePixelRatio());
        for (int x : {0, frame.width() - 1}) {
            for (int y : {0, frame.height() - 1}) {
                QCOMPARE(frame.pixelColor(x, y), outside);
                QCOMPARE(frame.pixelColor(x ? x - inset : inset, y ? y - inset : inset), QColor(Qt::black));
            }
        }
        QCOMPARE(frame.pixelColor(frame.rect().center()), QColor(Qt::black));
        bool ring = false;
        for (int x = 0; x < frame.width(); ++x)
            ring |= frame.pixelColor(x, frame.height() / 2) != QColor(Qt::black);
        QVERIFY(ring);
        p.views.player->hide();
        QCOMPARE(rotation->state(), QTimeLine::NotRunning);
        p.views.player->show();
        p.store.setSetting("reduceMotion", true);
        QVERIFY(loading->isVisible());
        QCOMPARE(rotation->state(), QTimeLine::NotRunning);
        p.store.setSetting("reduceMotion", false);
#if QT_VERSION >= QT_VERSION_CHECK(6, 12, 0)
        if (qApp->styleHints()->accessibility()->motionPreference() == Qt::MotionPreference::ReducedMotion)
            QCOMPARE(rotation->state(), QTimeLine::NotRunning);
        else
#endif
        {
            QSignalSpy frames(rotation, &QTimeLine::frameChanged);
            QTRY_VERIFY(!frames.isEmpty());
        }
        Source source;
        source.item = item;
        source.url = p.pattern().url;
        emit p.app.resolved(resolves.first().first().toULongLong(), source);
        QVERIFY(p.app.state().hasVideo && loading->isVisible());
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        QVERIFY(video->isVisible() && !loading->isVisible());
        QCOMPARE(rotation->state(), QTimeLine::NotRunning);
        auto buffering = p.app.state();
        buffering.status = PlaybackStatus::Loading;
        p.app.updateState(buffering);
        QVERIFY(video->isVisible() && !loading->isVisible());
        p.app.stop();
        QCOMPARE(rotation->state(), QTimeLine::NotRunning);
    }

    void modeBeforeMediaLoads() {
        Player p;
        p.views.player->show();
        auto *mode = p.views.player->findChild<QLabel *>("playerMode");
        auto *loading = p.views.player->findChild<QWidget *>("videoLoading");
        auto *timer = p.views.player->findChild<QToolButton *>("sleepTimer");
        QVERIFY(mode && loading && timer);
        auto state = p.app.state();
        state.item.title = "Shared title";
        state.item.kind = Kind::Video;
        state.status = PlaybackStatus::Loading;
        p.app.updateState(state);
        QCOMPARE(mode->text(), "Watch");
        QVERIFY(!mode->isVisible() && !timer->isVisible());
        QVERIFY(loading->isVisible());
        state.error = "No playable stream";
        state.status = PlaybackStatus::Error;
        p.app.updateState(state);
        QCOMPARE(mode->text(), "Watch");
        QVERIFY(!loading->isVisible());
        state.item.kind = Kind::Song;
        p.app.updateState(state);
        QCOMPARE(mode->text(), "Music");
        QVERIFY(mode->isVisible() && timer->isVisible());
        state.status = PlaybackStatus::Loading;
        state.error.clear();
        p.app.updateState(state);
        QVERIFY(!loading->isVisible());
        state.item.kind = Kind::Episode;
        p.app.updateState(state);
        QCOMPARE(mode->text(), "Podcast");
        QVERIFY(mode->isVisible() && timer->isVisible());
        QVERIFY(!loading->isVisible());
        state.item.kind = Kind::LocalVideo;
        p.app.updateState(state);
        QCOMPARE(mode->text(), "Watch");
        QVERIFY(!mode->isVisible() && !timer->isVisible());
        QVERIFY(loading->isVisible());
        state.casting = true;
        p.app.updateState(state);
        QVERIFY(!loading->isVisible());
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
        auto *menu = p.sleepMenu();
        QVERIFY(menu && !menu->actions().isEmpty());
        menu->actions().first()->trigger();
        menu->close();
        QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        p.app.next();
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        QCOMPARE(p.app.state().item.id, second.id);
        menu = p.sleepMenu();
        QVERIFY(menu && menu->actions().last()->isEnabled());
        p.app.stop();
        QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        menu = p.sleepMenu();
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
        auto *menu = p.sleepMenu();
        QVERIFY(menu);
        auto *custom = menu->findChild<QAction *>("customSleepTimer");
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
        auto *video = p.views.player->findChild<VideoSurface *>("videoSurface");
        QVERIFY(video && play && !play->isHidden());
        QTest::mouseClick(video, Qt::LeftButton);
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

    void videoClickCancelsPendingResolution() {
        Player p;
        p.views.player->show();
        MediaItem item;
        item.kind = Kind::Video;
        item.id = "video000002";
        QSignalSpy resolves(&p.app, &App::resolveRequested);
        p.app.play(item);
        QTRY_COMPARE(resolves.size(), 1);
        auto *loading = p.views.player->findChild<QWidget *>("videoLoading");
        auto *play = p.views.player->findChild<QToolButton *>("playerPlay");
        auto *controls = p.views.player->findChild<QWidget *>("playerControls");
        QVERIFY(loading && loading->isVisible() && play && play->isHidden() && controls);
        QTRY_VERIFY(loading->rect().contains(
            loading->mapFromGlobal(controls->mapToGlobal(controls->rect().center()))));
        QTest::mouseClick(loading, Qt::LeftButton);
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Stopped);
        QVERIFY(!loading->isVisible());
    }

    void closeScrolledPlayerWhilePaused() {
        Player p;
        QPointer<QWidget> controls;
        {
            QScrollArea window;
            window.resize(800, 400);
            auto *page = p.views.player;
            page->resize(760, 500);
            window.setWidget(page);
            p.views.player = nullptr;
            window.show();
            p.app.play(p.pattern());
            QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
            p.app.toggle();
            QTRY_COMPARE(p.app.state().status, PlaybackStatus::Paused);
            auto *video = page->findChild<VideoSurface *>("videoSurface");
            controls = page->findChild<QWidget *>("playerControls");
            QVERIFY(video && controls && video->isAncestorOf(controls));
            window.ensureWidgetVisible(controls);
            video->showControls();
            auto *effect = qobject_cast<QGraphicsOpacityEffect *>(controls->graphicsEffect());
            QVERIFY(effect);
            QTRY_COMPARE(effect->opacity(), 1.);
            window.close();
        }
        QVERIFY(!controls);
    }

    void videoControlsRevealInsideTheFrameWithoutReflow() {
        Player p;
        auto *page = p.views.player;
        page->resize(800, 500);
        page->show();
        auto state = p.app.state();
        state.item.kind = Kind::Video;
        state.status = PlaybackStatus::Playing;
        state.hasVideo = state.seekable = true;
        state.durationMs = 60000;
        p.app.updateState(state);
        auto *frame = page->findChild<QWidget *>("videoBox");
        auto *video = page->findChild<VideoSurface *>("videoSurface");
        auto *timeline = page->findChild<QWidget *>("videoTimeline");
        auto *controls = page->findChild<QWidget *>("playerControls");
        auto *seek = page->findChild<QSlider *>("playerSeek");
        auto *volume = page->findChild<QSlider *>("playerVolume");
        auto *options = page->findChild<QToolButton *>("playbackOptions");
        auto *mode = page->findChild<QLabel *>("playerMode");
        auto *timer = page->findChild<QToolButton *>("sleepTimer");
        QVERIFY(frame && video && timeline && controls && seek && volume && options && mode && timer);
        auto *effect = qobject_cast<QGraphicsOpacityEffect *>(controls->graphicsEffect());
        QVERIFY(effect && !mode->isVisible() && !timer->isVisible());
        page->setFocus(Qt::TabFocusReason);
        QTest::mouseMove(page, QPoint(1, 1));
        QTRY_COMPARE(effect->opacity(), 0.);
        QTRY_COMPARE(controls->height(), controls->sizeHint().height());
        QVERIFY(!timeline->updatesEnabled());
        state.positionMs = 30000;
        p.app.updateState(state);
        QCOMPARE(seek->value(), 30000);
        const int compactHeight = controls->height();
        for (bool theater : {true, false}) {
            emit p.app.windowRequested(theater ? "theater-on" : "theater-off");
            if (theater)
                QTRY_VERIFY(controls->height() > compactHeight);
            else
                QTRY_COMPARE(controls->height(), compactHeight);
            QTRY_COMPARE(controls->height(), controls->sizeHint().height());
            const QRect picture(video->mapTo(frame, QPoint()), video->size());
            const QRect bar(controls->mapTo(frame, QPoint()), controls->size());
            QCOMPARE(picture.width(), frame->width());
            QVERIFY(qAbs(picture.bottom() - frame->rect().bottom()) <= 2);
            QCOMPARE(bar.left(), picture.left());
            QCOMPARE(bar.width(), picture.width());
            QVERIFY(qAbs(bar.bottom() - picture.bottom()) <= 2);
            QVERIFY(bar.top() > picture.top() && bar.top() < picture.bottom());
            QCOMPARE(timeline->mapTo(frame, QPoint()), bar.topLeft());
            QCOMPARE(timeline->width(), picture.width());
            QVERIFY(controls->testAttribute(Qt::WA_TransparentForMouseEvents));
            const auto seekPoint = seek->mapTo(frame, seek->rect().center());
            QCOMPARE(frame->childAt(seekPoint), video);
            for (auto *control : QList<QWidget *>{seek, volume, options}) {
                QVERIFY(control->isVisible());
                QVERIFY(bar.contains(QRect(control->mapTo(frame, QPoint()), control->size())));
            }
            const auto background = [frame, bar] {
                const auto image = frame->grab().toImage();
                const auto sample = bar.topLeft() + QPoint(2, bar.height() / 2);
                return image.pixelColor(sample * image.devicePixelRatio());
            };
            QCOMPARE(background(), QColor(Qt::black));
            emit video->pointerHovered(true);
            emit video->controlsRequested();
            QTRY_COMPARE(effect->opacity(), 1.);
            QVERIFY(!controls->testAttribute(Qt::WA_TransparentForMouseEvents));
            QCOMPARE(frame->childAt(seekPoint), seek);
            QVERIFY(timeline->updatesEnabled());
            QCOMPARE(seek->value(), 30000);
            QCOMPARE(background(), QColor(Qt::black));
            QCOMPARE(timeline->palette().windowText().color(), QColor(Qt::white));
            seek->setFocus(Qt::TabFocusReason);
            QTRY_VERIFY(seek->hasFocus());
            emit video->pointerHovered(false);
            emit video->controlsLeft();
            QCoreApplication::processEvents();
            QCOMPARE(effect->opacity(), 1.);
            page->setFocus(Qt::TabFocusReason);
            QTRY_COMPARE(effect->opacity(), 0.);
            QVERIFY(!timeline->updatesEnabled());
            QCOMPARE(QRect(video->mapTo(frame, QPoint()), video->size()), picture);
            QCOMPARE(QRect(controls->mapTo(frame, QPoint()), controls->size()), bar);
        }
        state.item.kind = Kind::Song;
        state.hasVideo = false;
        p.app.updateState(state);
        QVERIFY(!controls->graphicsEffect());
        QVERIFY(!controls->testAttribute(Qt::WA_TransparentForMouseEvents));
        QVERIFY(mode->isVisible() && timer->isVisible());
        QVERIFY(timeline->updatesEnabled());
        QVERIFY(page->findChild<QToolButton *>("playerPlay")->isVisible());
    }
};

QTEST_MAIN(PlaybackTest)
#include "playback_test.moc"
