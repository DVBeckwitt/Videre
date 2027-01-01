#include "core/modules.h"
#include "core/sources.h"
#include "playback/engine.h"
#include "playback/paired_video.h"
#include "playback/video_surface.h"

#include <QDataStream>
#include <QFile>
#include <QMenu>
#include <QSignalSpy>
#include <QStackedWidget>
#include <QTemporaryDir>
#include <QTest>
#include <QToolButton>
#include <algorithm>
#include <clocale>

namespace videre {
void installHeadlessPlayback(App &app, Views &views);
}

using namespace videre;

namespace {
constexpr int frameRate = 25;
constexpr int frameMs = 1000 / frameRate;
constexpr int seconds = 5;

std::optional<Source> leaseVideo(const QString &movie, qint64 offset) {
    auto file = std::make_shared<QFile>(movie);
    if (!file->open(QIODevice::ReadOnly))
        return {};
    Source video;
    video.item.durationMs = seconds * 1000;
    video.url = QUrl::fromLocalFile(QString("/proc/self/fd/%1").arg(file->handle()));
    video.extra["offsetMs"] = offset;
    video.lease = file;
    return video;
}

struct InstalledPlayer {
    Store store;
    std::weak_ptr<void> lease;
    App app;
    Views views;
    PairedVideo *paired;

    InstalledPlayer(const QString &path, const QString &movie, const MediaItem &song, qint64 offset)
        : store(path), app(store) {
        app.setLocalValidator([song](const MediaItem &item) { return item.key() == song.key(); });
        PlaybackSources::forApp(app).localVideo = [this, movie, offset](const MediaItem &) {
            auto video = leaseVideo(movie, offset);
            if (video)
                lease = video->lease;
            return video;
        };
        installHeadlessPlayback(app, views);
        paired = views.player->findChild<PairedVideo *>();
        views.player->resize(800, 500);
        views.player->show();
        app.play(song);
    }

    ~InstalledPlayer() {
        delete views.player;
        delete views.transport;
        delete views.queue;
    }

    bool trigger(const QString &name) {
        auto *options = views.player->findChild<QToolButton *>("playbackOptions");
        if (!options)
            return false;
        options->click();
        const auto menus = options->findChildren<QMenu *>("playerMenu");
        if (menus.isEmpty())
            return false;
        auto *menu = menus.last();
        auto *action = menu->findChild<QAction *>(name);
        if (!action || !action->isEnabled())
            return false;
        action->trigger();
        menu->close();
        return true;
    }
};

struct Player {
    Store store;
    App app;
    PlaybackSources &sources;
    PairedVideo paired;
    std::weak_ptr<void> lease;
    int requests = 0;
    QString recording;
    qint64 offset = 0;

    Player(const QString &path, const QString &movie, const MediaItem &song, bool matched = false)
        : store(path), app(store), sources(PlaybackSources::forApp(app)), paired(app) {
        app.setLocalValidator([song](const MediaItem &item) { return item.key() == song.key(); });
        sources.localVideo = [this, movie](const MediaItem &track) -> std::optional<Source> {
            recording = track.id;
            auto video = leaseVideo(movie, offset);
            if (video)
                lease = video->lease;
            return video;
        };
        QObject::connect(&app, &App::playRequested, &app, [this] {
            ++requests;
            auto state = app.state();
            state.status = PlaybackStatus::Paused;
            state.seekable = true;
            app.updateState(state);
        });
        paired.resize(320, 180);
        paired.show();
        if (matched) {
            sources.localSong = [song](const MediaItem &) { return song; };
            MediaItem online;
            online.kind = Kind::Song;
            online.id = "matched";
            online.durationMs = song.durationMs;
            app.play(online, 1000);
        } else {
            app.play(song, 1000);
        }
    }

    void toggle() {
        QMenu menu;
        paired.addToMenu(&menu);
        auto *action = menu.findChild<QAction *>("toggleLocalVideo");
        QVERIFY(action);
        action->trigger();
    }
};
}

class PairedVideoTest final : public QObject {
    Q_OBJECT
    QTemporaryDir media;
    MediaItem song;
    QString movie;

private slots:
    void initTestCase() {
        std::setlocale(LC_NUMERIC, "C");
        QVERIFY(media.isValid());
        movie = media.filePath("frames.y4m");
        QFile frames(movie);
        QVERIFY(frames.open(QIODevice::WriteOnly));
        frames.write("YUV4MPEG2 W64 H32 F25:1 Ip A1:1 C420jpeg\n");
        for (int i = 0; i < seconds * frameRate; ++i) {
            frames.write("FRAME\n");
            frames.write(QByteArray(64 * 32, char(20 + i)));
            frames.write(QByteArray(64 * 16, char(128)));
        }
        QVERIFY(frames.flush());
        QFile audio(media.filePath("song.wav"));
        QVERIFY(audio.open(QIODevice::WriteOnly));
        QDataStream out(&audio);
        out.setByteOrder(QDataStream::LittleEndian);
        constexpr int sampleRate = 8000;
        constexpr int bytes = seconds * sampleRate * sizeof(qint16);
        out.writeRawData("RIFF", 4);
        out << quint32(bytes + 36);
        out.writeRawData("WAVEfmt ", 8);
        out << quint32(16) << quint16(1) << quint16(1) << quint32(sampleRate)
            << quint32(2 * sampleRate) << quint16(2) << quint16(16);
        out.writeRawData("data", 4);
        out << quint32(bytes);
        QCOMPARE(audio.write(QByteArray(bytes, 0)), bytes);
        QVERIFY(audio.flush());
        song.kind = Kind::LocalAudio;
        song.id = "track";
        song.url = QUrl::fromLocalFile(audio.fileName());
        song.durationMs = seconds * 1000;
        song.extra = {{"libraryPath", true}};
    }

    void lyricMenuActions() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        InstalledPlayer p(profile.path(), movie, song, 0);
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        QSignalSpy commands(&p.app, &App::windowRequested);
        QVERIFY(p.trigger("compactLyrics"));
        QCOMPARE(commands.size(), 1);
        QCOMPARE(commands.first().first().toString(), "compact-lyrics");
        QVERIFY(p.trigger("miniPlayerLyrics"));
        QVERIFY(p.store.setting("miniPlayerLyrics").toBool());
        QVERIFY(p.trigger("miniPlayerLyrics"));
        QVERIFY(!p.store.setting("miniPlayerLyrics").toBool());
    }

    void installedPlayerReturnsToArtwork() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        InstalledPlayer p(profile.path(), movie, song, 0);
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        auto *stage = p.views.player->findChild<QStackedWidget *>();
        QVERIFY(stage && p.paired);
        auto *cover = stage->currentWidget();
        QVERIFY(cover && cover != p.paired && cover->isVisible());
        QVERIFY(p.trigger("toggleLocalVideo"));
        QTRY_VERIFY(p.paired->isVisible() && p.paired->showing());
        QCOMPARE(stage->currentWidget(), p.paired);
        QVERIFY(!cover->isVisible());
        QVERIFY(!p.lease.expired());
        QVERIFY(!p.app.state().hasVideo);
        QTRY_VERIFY(p.paired->findChild<Engine *>() &&
                    !p.paired->findChild<Engine *>()->videoTracks().isEmpty());
        p.app.stop();
        QVERIFY(!p.paired->showing());
        QVERIFY(!p.paired->isVisible());
        QCOMPARE(stage->currentWidget(), cover);
        QVERIFY(cover->isVisible());
        QVERIFY(p.lease.expired());
    }

    void closePlayerWithPairedVideo() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        InstalledPlayer p(profile.path(), movie, song, 0);
        QVERIFY(p.paired);
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Playing);
        QVERIFY(p.trigger("toggleLocalVideo"));
        QTRY_VERIFY(p.paired->isVisible() && p.paired->showing());
        QVERIFY(!p.lease.expired());
        auto *controls = p.views.player->findChild<QWidget *>("playerControls");
        QVERIFY(controls);
        bool releasedBeforeControls = false;
        connect(controls, &QObject::destroyed, &p.app, [&] { releasedBeforeControls = p.lease.expired(); });
        delete p.views.player;
        p.views.player = nullptr;
        QVERIFY(releasedBeforeControls);
    }

    void loopRestartsPairedVideo() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        constexpr qint64 offset = 200;
        InstalledPlayer p(profile.path(), movie, song, offset);
        QTRY_VERIFY(p.app.state().status == PlaybackStatus::Playing && p.app.state().seekable);
        emit p.app.pauseRequested(true);
        QTRY_COMPARE(p.app.state().status, PlaybackStatus::Paused);
        emit p.app.seekRequested(400);
        QTRY_VERIFY(qAbs(p.app.state().positionMs - 400) <= frameMs);
        const auto start = p.app.state().positionMs;
        QVERIFY(p.trigger("setLoopStart"));
        QVERIFY(p.trigger("toggleLocalVideo"));
        QVERIFY(p.paired);
        auto *engine = p.paired->findChild<Engine *>();
        QVERIFY(engine);
        QSignalSpy frames(engine, &Engine::positionChanged);
        QTRY_VERIFY(!frames.empty() && qAbs(frames.last().first().toLongLong() - start - offset) <= frameMs);
        emit p.app.seekRequested(1600);
        QTRY_VERIFY(qAbs(p.app.state().positionMs - 1600) <= frameMs);
        QTRY_VERIFY(qAbs(frames.last().first().toLongLong() - 1600 - offset) <= frameMs);
        QVERIFY(p.trigger("setLoopEnd"));
        QTRY_VERIFY(qAbs(p.app.state().positionMs - start) <= frameMs);
        QTRY_VERIFY(qAbs(frames.last().first().toLongLong() - start - offset) <= frameMs);
        QSignalSpy jumps(&p.app, &App::seekRequested);
        QObject loopObserver;
        connect(&p.app, &App::seekRequested, &loopObserver, [&frames] { frames.clear(); });
        emit p.app.pauseRequested(false);
        QTRY_VERIFY(!jumps.empty());
        QCOMPARE(jumps.first().first().toLongLong(), start);
        QTRY_VERIFY(std::any_of(frames.cbegin(), frames.cend(), [start](const auto &event) {
            return qAbs(event.first().toLongLong() - start - offset) <= frameMs;
        }));
        QVERIFY(p.trigger("clearLoop"));
        QVERIFY(p.paired->showing());
    }

    void positiveOffsetAndControls() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player p(profile.path(), movie, song);
        QTRY_COMPARE(p.requests, 1);
        QVERIFY(!p.paired.showing());
        QVERIFY(p.lease.expired());
        QMenu menu;
        p.paired.addToMenu(&menu);
        auto *edit = menu.findChild<QAction *>("pairLocalVideo");
        QVERIFY(edit);
        QSignalSpy commands(&p.app, &App::windowRequested);
        edit->trigger();
        QCOMPARE(commands.size(), 1);
        QCOMPARE(commands.first().first().toString(), "local-video-pair");
        p.offset = 400;
        p.toggle();
        QVERIFY(p.paired.showing());
        QCOMPARE(p.recording, song.id);
        auto *engine = p.paired.findChild<Engine *>();
        QVERIFY(engine);
        QSignalSpy positions(engine, &Engine::positionChanged);
        QTRY_VERIFY(!positions.empty() && qAbs(positions.last().first().toLongLong() - 1400) <= frameMs);
        QTRY_VERIFY(!engine->videoTracks().isEmpty() && engine->videoTracks().first().selected);
        QVERIFY(engine->audioTracks().isEmpty());
        auto *surface = p.paired.findChild<VideoSurface *>();
        QVERIFY(surface);
        emit p.app.windowRequested("pip");
        QVERIFY(surface->isPictureInPicture());
        emit p.app.windowRequested("playback-performance");
        QVERIFY(surface->isPictureInPicture());
        emit p.app.windowRequested("pip");
        QVERIFY(!surface->isPictureInPicture());
        surface->toggleFullscreen();
        QVERIFY(surface->isFullscreen());
        emit p.app.windowRequested("queue");
        QVERIFY(!surface->isFullscreen());
        QSignalSpy toggle(&p.app, &App::pauseRequested);
        QSignalSpy volume(&p.app, &App::volumeRequested);
        emit surface->clicked();
        emit surface->volumeRequested(-5);
        QCOMPARE(toggle.count(), 1);
        QCOMPARE(toggle.first().first().toBool(), false);
        QCOMPARE(volume.count(), 1);
        QCOMPARE(volume.first().first().toDouble(), .95);
        emit surface->seekRequested(600);
        QTRY_VERIFY(qAbs(positions.last().first().toLongLong() - 2000) <= frameMs);
        QCOMPARE(p.app.state().positionMs, 1000);
        QCOMPARE(p.requests, 1);
        p.paired.hide();
        QVERIFY(!p.paired.showing());
        QVERIFY(p.lease.expired());
        QCOMPARE(p.app.state().status, PlaybackStatus::Paused);
    }

    void delayMatchedRecordingAndRevoke() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player p(profile.path(), movie, song, true);
        QTRY_COMPARE(p.requests, 1);
        p.offset = -1400;
        p.toggle();
        QCOMPARE(p.recording, song.id);
        auto *engine = p.paired.findChild<Engine *>();
        QVERIFY(engine);
        QSignalSpy positions(engine, &Engine::positionChanged);
        QSignalSpy playing(engine, &Engine::playingChanged);
        QTRY_VERIFY(!positions.empty());
        QCOMPARE(positions.last().first().toLongLong(), 0);
        auto state = p.app.state();
        state.status = PlaybackStatus::Playing;
        state.rate = 2;
        p.app.updateState(state);
        QTRY_VERIFY(!playing.empty() && playing.last().first().toBool());
        state.status = PlaybackStatus::Paused;
        state.positionMs = 3000;
        p.app.updateState(state);
        QTRY_VERIFY(!playing.last().first().toBool());
        QTRY_VERIFY(qAbs(positions.last().first().toLongLong() - 1600) <= frameMs);
        emit p.sources.localVideoChanged();
        QVERIFY(!p.paired.showing());
        QVERIFY(p.lease.expired());
        QCOMPARE(p.app.state().item.id, "matched");
        QCOMPARE(p.app.state().positionMs, 3000);
    }

    void invalidGrantKeepsSong() {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        Player p(profile.path(), movie, song);
        QTRY_COMPARE(p.requests, 1);
        QSignalSpy notices(&p.app, &App::notification);
        p.offset = 86400001;
        p.toggle();
        QCOMPARE(notices.count(), 1);
        QVERIFY(!p.paired.showing());
        QVERIFY(p.lease.expired());
        p.sources.localVideo = [this](const MediaItem &) {
            Source unleased;
            unleased.url = QUrl::fromLocalFile(movie);
            unleased.extra["offsetMs"] = 0;
            return unleased;
        };
        p.toggle();
        QCOMPARE(notices.count(), 2);
        QVERIFY(!p.paired.showing());
        QCOMPARE(p.app.state().item.id, song.id);
        QCOMPARE(p.app.state().status, PlaybackStatus::Paused);
        QCOMPARE(p.requests, 1);
    }
};

QTEST_MAIN(PairedVideoTest)
#include "paired_video_test.moc"
