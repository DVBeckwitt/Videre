#include "platform/desktop_services.h"

#include "core/app.h"
#include "platform/launch_request.h"
#include "platform/downloads.h"
#include "platform/notification_target.h"

#include <QApplication>
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusReply>
#include <QDBusServiceWatcher>
#include <QDialog>
#include <QFile>
#include <QFileInfo>
#include <QKeyEvent>
#include <QPlainTextEdit>
#include <QProcess>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QWidget>
#include <QWindow>

#include <limits>
#include <stdexcept>

using namespace videre;

namespace {
const QString root = QStringLiteral("org.mpris.MediaPlayer2");
const QString player = root + ".Player";
const QString properties = QStringLiteral("org.freedesktop.DBus.Properties");
const QString mediaPath = QStringLiteral("/org/mpris/MediaPlayer2");

class MediaUpdates final : public QObject {
    Q_OBJECT
public:
    QList<QVariantMap> changes;
    QList<qint64> positions;
public slots:
    void changed(const QString &interface, const QVariantMap &values, const QStringList &) {
        if (interface == player)
            changes.append(values);
    }
    void seeked(qint64 position) { positions.append(position); }
};

class ScreenSaver final : public QObject {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.freedesktop.ScreenSaver")
public:
    uint grants = 0;
    QList<uint> released;

public slots:
    uint Inhibit(const QString &, const QString &) { return ++grants; }
    void UnInhibit(uint cookie) { released.append(cookie); }
};

class Notifications final : public QObject {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.freedesktop.Notifications")
public:
    QString summary;
    QStringList delivered;
    QString body;
    QStringList actions;
    QStringList capabilities{"actions", "body-markup"};
    uint serial = 0;
    QList<uint> closed;

public slots:
    QStringList GetCapabilities() { return capabilities; }
    void CloseNotification(uint id) { closed.append(id); }
    uint Notify(const QString &, uint replaces, const QString &, const QString &title, const QString &message,
                const QStringList &requested, const QVariantMap &, int) {
        summary = title;
        delivered.append(title);
        body = message;
        actions = requested;
        return replaces ? replaces : ++serial;
    }
};
} // namespace

class DesktopServicesTest final : public QObject {
    Q_OBJECT
    QDBusConnection client_ = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "test");
    const QString service_ = root + ".Videre.instance" + QString::number(QCoreApplication::applicationPid());

    QDBusMessage call(const QString &interface, const QString &method, const QVariantList &arguments = {}) {
        auto request = QDBusMessage::createMethodCall(service_, mediaPath, interface, method);
        request.setArguments(arguments);
        auto reply = client_.call(request, QDBus::BlockWithGui);
        if (reply.type() != QDBusMessage::ReplyMessage)
            QTest::qFail(qPrintable(reply.errorMessage()), __FILE__, __LINE__);
        return reply;
    }

    QVariant property(const QString &name) {
        return QDBusReply<QDBusVariant>(call(properties, "Get", {player, name})).value().variant();
    }

    void set(const QString &name, const QVariant &value) {
        call(properties, "Set", {player, name, QVariant::fromValue(QDBusVariant(value))});
    }

    void forward(const QString &argument, const QString &workingDirectory, int expectedExit = 0) {
        QProcess child;
        child.setWorkingDirectory(workingDirectory);
        child.start(QCoreApplication::applicationFilePath(), {"--secondary", argument});
        QVERIFY(child.waitForStarted());
        QTRY_COMPARE(child.state(), QProcess::NotRunning);
        QCOMPARE(child.exitStatus(), QProcess::NormalExit);
        QCOMPARE(child.exitCode(), expectedExit);
    }

private slots:
    void initTestCase() { QVERIFY(client_.isConnected()); }

    void secondaryLaunch() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        QSignalSpy opened(&app, &App::navigationRequested);
        QSignalSpy window(&app, &App::windowRequested);
        DesktopServices desktop;
        QVERIFY(desktop.start({"--music-home"}));
        forward("--music-library", dir.path());
        QVERIFY(opened.isEmpty());
        desktop.attach(app);
        QTRY_COMPARE(opened.size(), 2);
        QCOMPARE(opened.first().first().value<Page>(), Page::Music);
        QCOMPARE(opened.last().first().value<Page>(), Page::LocalMusic);
        desktop.attach(app);
        QCOMPARE(opened.size(), 2);
        QTRY_COMPARE(window.size(), 1);
        QCOMPARE(window.first().first(), "raise");
        window.clear();
        forward("--music-search", dir.path());
        QTRY_COMPARE(opened.size(), 3);
        QCOMPARE(opened.last().first().value<Page>(), Page::Search);
        QTRY_COMPARE(window.size(), 1);
        QCOMPARE(window.first().first(), "raise");
        QVERIFY(!desktop.OpenArguments(QStringList(maxLaunchArguments + 1, "a")));
        QVERIFY(!desktop.OpenArguments({QString(maxLaunchArgumentSize + 1, 'x')}));
        QCOMPARE(window.size(), 1);

        QFile audio(dir.filePath("Opened #1.wav"));
        QVERIFY(audio.open(QIODevice::WriteOnly));
        audio.write(QByteArray::fromHex("524946462800000057415645666d74201000000001000100"
                                        "401f0000803e000002001000646174610400000000000000"));
        audio.close();
        QSignalSpy plays(&app, &App::playRequested);
        forward(QFileInfo(audio).fileName(), dir.path());
        QTRY_COMPARE(plays.size(), 1);
        const auto item = plays.first().first().value<Source>().item;
        QCOMPARE(item.kind, Kind::LocalAudio);
        QCOMPARE(item.url.toLocalFile(), audio.fileName());
    }

    void failedHandoff() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QVERIFY(client_.registerService("com.github.dvbeckwitt.videre"));
        forward("--music-home", dir.path(), 2);
        QVERIFY(client_.unregisterService("com.github.dvbeckwitt.videre"));
    }

    void metadataAndCommands() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        DesktopServices desktop;
        QVERIFY(desktop.start({}));
        desktop.attach(app);
        QCOMPARE(property("PlaybackStatus").toString(), "Stopped");
        QSignalSpy window(&app, &App::windowRequested);
        call(root, "Raise");
        call(root, "Quit");
        QTRY_COMPARE(window.size(), 2);
        QCOMPARE(window.first().first(), "raise");
        QCOMPARE(window.last().first(), "quit");
        QSignalSpy opens(&app, &App::openRequested);
        call(player, "OpenUri", {"--shuffle-local-music"});
        call(player, "OpenUri", {"../relative.mp3"});
        call(player, "OpenUri", {"https://user@youtu.be/AbcDefGhIj0"});
        call(player, "OpenUri", {"https://youtu.be/AbcDefGhIj0"});
        QCOMPARE(opens.size(), 1);

        MediaUpdates updates;
        QVERIFY(client_.connect(service_, mediaPath, properties, "PropertiesChanged", &updates,
                                SLOT(changed(QString, QVariantMap, QStringList))));
        QVERIFY(client_.connect(service_, mediaPath, player, "Seeked", &updates, SLOT(seeked(qint64))));
        PlayerState state;
        state.status = PlaybackStatus::Playing;
        state.item.id = "one";
        state.item.title = "First";
        state.item.author = "Artist";
        state.item.thumbnail = QUrl("https://example.invalid/authenticated/art");
        state.positionMs = 3200;
        state.durationMs = 45000;
        state.seekable = true;
        app.updateState(state);
        QCOMPARE(property("PlaybackStatus").toString(), "Playing");
        QCOMPARE(property("Position").toLongLong(), 3200000);
        const auto meta = qdbus_cast<QVariantMap>(property("Metadata"));
        QCOMPARE(meta.value("mpris:length").toLongLong(), 45000000);
        QCOMPARE(meta.value("xesam:title"), "First");
        QVERIFY(!meta.contains("mpris:artUrl"));
        const auto track = meta.value("mpris:trackid");
        QVERIFY(!track.value<QDBusObjectPath>().path().isEmpty());

        QTRY_VERIFY(!updates.changes.isEmpty());
        updates.changes.clear();
        for (int i = 0; i < 100; ++i) {
            ++state.positionMs;
            app.updateState(state);
        }
        state.muted = true;
        app.updateState(state);
        QTRY_COMPARE(updates.changes.size(), 1);
        QCOMPARE(updates.changes.first().keys(), QStringList{"Volume"});
        QCOMPARE(property("Volume").toDouble(), 0.0);

        QSignalSpy seeks(&app, &App::seekRequested);
        call(player, "Seek", {std::numeric_limits<qint64>::min()});
        call(player, "SetPosition", {track, qint64(12345000)});
        call(player, "SetPosition", {track, qint64(45000001)});
        call(player, "Seek", {std::numeric_limits<qint64>::max()});
        QCOMPARE(seeks.size(), 2);
        QCOMPARE(seeks.at(0).first().toLongLong(), 0);
        QCOMPARE(seeks.at(1).first().toLongLong(), 12345);
        QTRY_COMPARE(updates.positions, QList<qint64>({0, 12345000}));
        state.item.id = "two";
        app.updateState(state);
        call(player, "SetPosition", {track, qint64(1000000)});
        QCOMPARE(seeks.size(), 2);
        store.setSetting("incognito", true);
        QVERIFY(!qdbus_cast<QVariantMap>(property("Metadata")).contains("xesam:title"));
        store.setSetting("incognito", false);
        state.item.url = QUrl("https://example.invalid/refreshed");
        app.updateState(state);
        QVERIFY(!qdbus_cast<QVariantMap>(property("Metadata")).contains("xesam:title"));
        state.item.id = "three";
        state.item.title = "Next public track";
        app.updateState(state);
        QCOMPARE(qdbus_cast<QVariantMap>(property("Metadata")).value("xesam:title"), state.item.title);

        QSignalSpy pause(&app, &App::pauseRequested);
        QSignalSpy volume(&app, &App::volumeRequested);
        QSignalSpy rate(&app, &App::rateRequested);
        set("Volume", 2.0);
        set("Rate", 0.0);
        set("Rate", 1.25);
        set("Rate", 9.0);
        QCOMPARE(volume.size(), 1);
        QCOMPARE(volume.last().first().toDouble(), 1.0);
        QCOMPARE(pause.size(), 1);
        QVERIFY(pause.last().first().toBool());
        QCOMPARE(rate.size(), 1);
        QCOMPARE(rate.last().first().toDouble(), 1.25);
        set("Shuffle", true);
        set("LoopStatus", "Track");
        QVERIFY(app.shuffled());
        QCOMPARE(app.repeat(), Repeat::One);
    }

    void staleSeekAfterReplacingLoadingDuplicate() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        DesktopServices desktop;
        QVERIFY(desktop.start({}));
        desktop.attach(app);
        QSignalSpy requests(&app, &App::resolveRequested);
        const auto track = [this] {
            return qdbus_cast<QVariantMap>(property("Metadata")).value("mpris:trackid");
        };
        MediaItem song;
        song.kind = Kind::Song;
        song.id = "Song0000001";
        song.title = "Repeated song";
        song.isPublic = true;
        song.durationMs = 45000;
        store.setSetting("incognito", true);
        app.play(song);
        QTRY_COMPARE(requests.size(), 1);
        const auto first = track();
        QVERIFY(!first.value<QDBusObjectPath>().path().isEmpty());
        app.enqueue(song);
        QCOMPARE(track(), first);
        store.setSetting("incognito", false);
        app.removeAt(0);
        QTRY_COMPARE(requests.size(), 2);
        const auto second = track();
        QVERIFY(!qdbus_cast<QVariantMap>(property("Metadata")).contains("xesam:title"));

        Source source;
        source.item = song;
        source.instanceId = "fixture";
        source.retryable = [] { return true; };
        source.url = QUrl("https://example.invalid/second");
        emit app.resolved(requests.last().first().toULongLong(), source);
        auto state = app.state();
        state.status = PlaybackStatus::Playing;
        state.seekable = true;
        app.updateState(state);
        QSignalSpy seeks(&app, &App::seekRequested);
        call(player, "SetPosition", {first, qint64(1000000)});
        QVERIFY(seeks.isEmpty());
        QVERIFY(second != first);
        call(player, "SetPosition", {second, qint64(2000000)});
        QCOMPARE(seeks.size(), 1);
        QCOMPARE(seeks.first().first().toLongLong(), 2000);

        state.status = PlaybackStatus::Error;
        app.updateState(state);
        QTRY_COMPARE(requests.size(), 3);
        app.enqueue(song);
        QCOMPARE(track(), second);
    }

    void liveWindowChangesOnlyPublishWholeSeconds() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        DesktopServices desktop;
        QVERIFY(desktop.start({}));
        desktop.attach(app);
        MediaUpdates updates;
        QVERIFY(client_.connect(service_, mediaPath, properties, "PropertiesChanged", &updates,
                                SLOT(changed(QString, QVariantMap, QStringList))));
        PlayerState state;
        state.status = PlaybackStatus::Playing;
        state.item.id = "live";
        state.item.live = true;
        state.item.durationMs = 180000;
        state.seekable = true;
        state.durationMs = 60000;
        app.updateState(state);
        QTRY_VERIFY(!updates.changes.isEmpty());
        updates.changes.clear();
        for (int i = 0; i < 100; ++i) {
            ++state.durationMs;
            ++state.positionMs;
            app.updateState(state);
        }
        QCOMPARE(qdbus_cast<QVariantMap>(property("Metadata")).value("mpris:length").toLongLong(), 60100000);
        state.durationMs = 61000;
        app.updateState(state);
        QTRY_VERIFY(!updates.changes.isEmpty());
        QCOMPARE(updates.changes.size(), 1);
        QVERIFY(updates.changes.first().contains("Metadata"));
        state.durationMs = 0;
        state.seekable = false;
        app.updateState(state);
        QVERIFY(!property("CanSeek").toBool());
        QVERIFY(!qdbus_cast<QVariantMap>(property("Metadata")).contains("mpris:length"));
    }

    void podcastControllerJumps() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        DesktopServices desktop;
        QVERIFY(desktop.start({}));
        desktop.attach(app);
        PlayerState state;
        state.item.id = "episode";
        state.item.kind = Kind::Episode;
        state.status = PlaybackStatus::Playing;
        state.seekable = true;
        state.durationMs = 90000;
        state.positionMs = 20000;
        app.updateState(state);
        QSignalSpy seeks(&app, &App::seekRequested);
        QCOMPARE(property("CanGoNext").toBool(), true);
        QCOMPARE(property("CanGoPrevious").toBool(), true);
        call(player, "Next");
        call(player, "Previous");
        QCOMPARE(seeks.size(), 2);
        QCOMPARE(seeks.at(0).first().toLongLong(), 50000);
        QCOMPARE(seeks.at(1).first().toLongLong(), 5000);
        state.status = PlaybackStatus::Paused;
        state.positionMs = 85000;
        app.updateState(state);
        call(player, "Next");
        state.positionMs = 5000;
        app.updateState(state);
        call(player, "Previous");
        QCOMPARE(seeks.size(), 4);
        QCOMPARE(seeks.at(2).first().toLongLong(), 90000);
        QCOMPARE(seeks.at(3).first().toLongLong(), 0);
        app.enqueue(state.item);
        MediaItem next;
        next.id = "next";
        app.enqueue(next);
        state.seekable = false;
        app.updateState(state);
        QCOMPARE(property("CanGoNext").toBool(), false);
        QCOMPARE(property("CanGoPrevious").toBool(), false);
        call(player, "Next");
        call(player, "Previous");
        QCOMPARE(seeks.size(), 4);
        QCOMPARE(app.currentIndex(), 0);
        state.item.kind = Kind::Song;
        app.updateState(state);
        QCOMPARE(property("CanGoNext").toBool(), true);
        call(player, "Next");
        QCOMPARE(app.currentIndex(), 1);
    }

    void foregroundMediaKeys() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        DesktopServices desktop;
        QVERIFY(desktop.start({}));
        desktop.attach(app);
        QWidget other;
        QWidget window;
        QWidget child(&window);
        other.show();
        window.show();
        window.activateWindow();
        QTRY_COMPARE(QApplication::activeWindow(), &window);
        PlayerState state;
        state.item.id = "audio";
        state.item.kind = Kind::Song;
        state.status = PlaybackStatus::Playing;
        state.seekable = true;
        state.positionMs = 20000;
        state.durationMs = 90000;
        app.updateState(state);
        QSignalSpy pause(&app, &App::pauseRequested);
        QSignalSpy seeks(&app, &App::seekRequested);
        QSignalSpy stopped(&app, &App::stopRequested);
        const auto mediaKey = [](QWidget *target, Qt::Key key,
                                 Qt::KeyboardModifiers modifiers = Qt::NoModifier) {
            QKeyEvent press(QEvent::KeyPress, key, modifiers);
            QKeyEvent release(QEvent::KeyRelease, key, modifiers);
            QCoreApplication::sendEvent(target, &press);
            QCoreApplication::sendEvent(target, &release);
        };
        mediaKey(&child, Qt::Key_MediaPause);
        QCOMPARE(pause.size(), 1);
        QVERIFY(pause.last().first().toBool());
        mediaKey(&child, Qt::Key_MediaPlay);
        mediaKey(&other, Qt::Key_MediaPause);
        mediaKey(&child, Qt::Key_MediaTogglePlayPause, Qt::ShiftModifier);
        QKeyEvent repeated(QEvent::KeyPress, Qt::Key_MediaTogglePlayPause, Qt::NoModifier, {}, true);
        QCoreApplication::sendEvent(&child, &repeated);
        QCOMPARE(pause.size(), 1);
        state.status = PlaybackStatus::Paused;
        app.updateState(state);
        mediaKey(&child, Qt::Key_MediaPlay);
        mediaKey(&child, Qt::Key_MediaTogglePlayPause);
        QCOMPARE(pause.size(), 3);
        QVERIFY(!pause.at(1).first().toBool());
        QVERIFY(!pause.at(2).first().toBool());
        mediaKey(&child, Qt::Key_AudioForward);
        mediaKey(&child, Qt::Key_AudioRewind);
        state.item.kind = Kind::Episode;
        app.updateState(state);
        mediaKey(&child, Qt::Key_MediaNext);
        mediaKey(&child, Qt::Key_MediaPrevious);
        QCOMPARE(seeks.size(), 4);
        QCOMPARE(seeks.at(0).first().toLongLong(), 30000);
        QCOMPARE(seeks.at(1).first().toLongLong(), 10000);
        QCOMPARE(seeks.at(2).first().toLongLong(), 50000);
        QCOMPARE(seeks.at(3).first().toLongLong(), 5000);
        mediaKey(&child, Qt::Key_AudioRepeat);
        QCOMPARE(app.repeat(), Repeat::All);
        mediaKey(&child, Qt::Key_AudioRandomPlay);
        QVERIFY(app.shuffled());
        mediaKey(&child, Qt::Key_MediaStop);
        QCOMPARE(stopped.size(), 1);
        QCOMPARE(app.state().status, PlaybackStatus::Stopped);
    }

    void videoMediaKeyJumps() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        DesktopServices desktop;
        QVERIFY(desktop.start({}));
        desktop.attach(app);
        QWindow canvas;
        canvas.show();
        canvas.requestActivate();
        QTRY_COMPARE(QApplication::focusWindow(), &canvas);
        PlayerState state;
        state.status = PlaybackStatus::Paused;
        state.item.kind = Kind::Video;
        state.item.id = "video";
        state.hasVideo = state.seekable = true;
        state.durationMs = 90000;
        state.positionMs = 20000;
        app.updateState(state);
        QSignalSpy seeks(&app, &App::seekRequested);
        const auto jump = [&](Qt::Key key, qint64 target) {
            QKeyEvent press(QEvent::KeyPress, key, Qt::NoModifier);
            QCoreApplication::sendEvent(&canvas, &press);
            QCOMPARE(seeks.size(), 1);
            QCOMPARE(seeks.takeFirst().first().toLongLong(), target);
        };
        jump(Qt::Key_AudioForward, 30000);
        jump(Qt::Key_AudioForward, 41000);
        emit qGuiApp->applicationStateChanged(Qt::ApplicationInactive);
        emit qGuiApp->applicationStateChanged(Qt::ApplicationActive);
        jump(Qt::Key_AudioForward, 30000);
        store.setSetting("skipStep", 15);
        store.setSetting("skipExponentially", false);
        state.item.kind = Kind::LocalVideo;
        state.item.id = "local";
        state.positionMs = 50000;
        app.updateState(state);
        jump(Qt::Key_AudioRewind, 35000);
        jump(Qt::Key_AudioRewind, 20000);
        state.seekable = false;
        app.updateState(state);
        QKeyEvent press(QEvent::KeyPress, Qt::Key_AudioForward, Qt::NoModifier);
        QCoreApplication::sendEvent(&canvas, &press);
        QVERIFY(seeks.isEmpty());
    }

    void focusedNativeVideoWindow() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        DesktopServices desktop;
        QVERIFY(desktop.start({}));
        desktop.attach(app);
        QWindow canvas;
        canvas.show();
        canvas.requestActivate();
        QTRY_COMPARE(QApplication::focusWindow(), &canvas);
        PlayerState state;
        state.status = PlaybackStatus::Playing;
        state.hasVideo = true;
        state.item.id = "video";
        app.updateState(state);
        QSignalSpy pause(&app, &App::pauseRequested);
        QKeyEvent key(QEvent::KeyPress, Qt::Key_MediaPause, Qt::NoModifier);
        QCoreApplication::sendEvent(&canvas, &key);
        QCOMPARE(pause.size(), 1);
        QVERIFY(pause.first().first().toBool());
    }

    void stopCancelsUnresolvedPlayback() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        DesktopServices desktop;
        QVERIFY(desktop.start({}));
        desktop.attach(app);
        QSignalSpy requests(&app, &App::resolveRequested);
        QSignalSpy cancelled(&app, &App::cancelRequested);
        QSignalSpy plays(&app, &App::playRequested);
        MediaItem item;
        item.id = "AbcDefGhIj0";
        app.play(item);
        QTRY_COMPARE(requests.size(), 1);
        const auto request = requests.first().first().toULongLong();
        QCOMPARE(property("CanPause").toBool(), false);
        QCOMPARE(property("CanPlay").toBool(), false);
        call(player, "Play");
        call(player, "PlayPause");
        call(player, "Pause");
        QCOMPARE(app.state().status, PlaybackStatus::Loading);
        QVERIFY(cancelled.isEmpty());
        call(player, "Stop");
        QTRY_COMPARE(cancelled.size(), 1);
        QCOMPARE(cancelled.first().first().toULongLong(), request);
        QCOMPARE(app.state().status, PlaybackStatus::Stopped);
        QCOMPARE(app.queue().size(), 1);
        Source stale;
        stale.item = item;
        stale.url = QUrl("https://example.invalid/stale");
        emit app.resolved(request, stale);
        QVERIFY(plays.isEmpty());
        call(player, "Play");
        QTRY_COMPARE(requests.size(), 2);
        QVERIFY(requests.last().first().toULongLong() != request);
    }

    void unavailableSessionBus() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QProcess child;
        auto env = QProcessEnvironment::systemEnvironment();
        env.insert("DBUS_SESSION_BUS_ADDRESS", "unix:path=" + dir.filePath("missing"));
        child.setProcessEnvironment(env);
        child.start(QCoreApplication::applicationFilePath(), {"--offline"});
        QVERIFY(child.waitForFinished());
        QCOMPARE(child.exitStatus(), QProcess::NormalExit);
        QCOMPARE(child.exitCode(), 0);
    }

    void screenSleepFollowsVisibleVideo() {
        ScreenSaver saver;
        ScreenSaver replacement;
        auto restarted = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "replacement");
        QVERIFY(restarted.registerObject("/org/freedesktop/ScreenSaver", &replacement,
                                         QDBusConnection::ExportAllSlots));
        QVERIFY(
            client_.registerObject("/org/freedesktop/ScreenSaver", &saver, QDBusConnection::ExportAllSlots));
        QVERIFY(client_.registerService("org.freedesktop.ScreenSaver"));
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        QWidget window;
        QWidget surface(&window);
        surface.setObjectName("videoSurface");
        window.show();
        {
            App app(store);
            DesktopServices desktop;
            QVERIFY(desktop.start({}));
            desktop.attach(app);
            PlayerState state;
            state.item.id = "watch";
            state.status = PlaybackStatus::Playing;
            app.updateState(state);
            state.hasVideo = true;
            app.updateState(state);
            QTRY_COMPARE(saver.grants, 1u);
            state.positionMs = 1000;
            app.updateState(state);
            window.showMinimized();
            QTRY_COMPARE(saver.released, QList<uint>{1});
            window.showNormal();
            QTRY_COMPARE(saver.grants, 2u);
            state.status = PlaybackStatus::Paused;
            app.updateState(state);
            QTRY_COMPARE(saver.released, QList<uint>({1, 2}));
            window.hide();
            QWidget detached(&surface, Qt::Window);
            detached.setObjectName("detachedVideo");
            detached.show();
            state.status = PlaybackStatus::Playing;
            app.updateState(state);
            QTRY_COMPARE(saver.grants, 3u);
            state.hasVideo = false;
            app.updateState(state);
            QTRY_COMPARE(saver.released, QList<uint>({1, 2, 3}));
            state.hasVideo = true;
            app.updateState(state);
            QTRY_COMPARE(saver.grants, 4u);
            state.casting = true;
            app.updateState(state);
            QTRY_COMPARE(saver.released, QList<uint>({1, 2, 3, 4}));
            state.casting = false;
            app.updateState(state);
            QTRY_COMPARE(saver.grants, 5u);
            QVERIFY(client_.unregisterService("org.freedesktop.ScreenSaver"));
            QVERIFY(restarted.registerService("org.freedesktop.ScreenSaver"));
            QTRY_COMPARE(saver.released, QList<uint>({1, 2, 3, 4, 5}));
            QTRY_COMPARE(replacement.grants, 1u);
            QVERIFY(replacement.released.isEmpty());
            window.showNormal();
            QVERIFY(surface.isVisible());
            detached.showMinimized();
            QTRY_COMPARE(replacement.released, QList<uint>{1});
            detached.showNormal();
            QTRY_COMPARE(replacement.grants, 2u);
        }
        QTRY_COMPARE(replacement.released, QList<uint>({1, 2}));
        restarted.unregisterService("org.freedesktop.ScreenSaver");
        restarted.unregisterObject("/org/freedesktop/ScreenSaver");
        client_.unregisterObject("/org/freedesktop/ScreenSaver");
    }

    void activeLyricsWithoutPlayback() {
        ScreenSaver saver;
        QVERIFY(
            client_.registerObject("/org/freedesktop/ScreenSaver", &saver, QDBusConnection::ExportAllSlots));
        QVERIFY(client_.registerService("org.freedesktop.ScreenSaver"));
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        DesktopServices desktop;
        QVERIFY(desktop.start({}));
        desktop.attach(app);
        QDialog reader;
        QWidget lyrics(&reader);
        lyrics.setObjectName("timedLyrics");
        QPlainTextEdit plain(&reader);
        plain.setObjectName("plainLyrics");
        plain.setReadOnly(true);
        plain.hide();
        reader.show();
        reader.activateWindow();
        QTRY_COMPARE(saver.grants, 1u);
        lyrics.hide();
        plain.show();
        QTRY_COMPARE(saver.released, QList<uint>{1});
        plain.setPlainText("Generated text");
        QTRY_COMPARE(saver.grants, 2u);
        plain.clear();
        QTRY_COMPARE(saver.released, QList<uint>({1, 2}));
        plain.setPlainText("Second selection");
        QTRY_COMPARE(saver.grants, 3u);
        plain.hide();
        QTRY_COMPARE(saver.released, QList<uint>({1, 2, 3}));
        lyrics.show();
        QTRY_COMPARE(saver.grants, 4u);
        QWidget other;
        other.show();
        other.activateWindow();
        QTRY_COMPARE(saver.released, QList<uint>({1, 2, 3, 4}));
        client_.unregisterService("org.freedesktop.ScreenSaver");
        client_.unregisterObject("/org/freedesktop/ScreenSaver");
    }

    void transferProgressAndRetry() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto other = store.addProfile("Other");
        App app(store);
        const QString path = "/org/freedesktop/Notifications";
        const QString service = "org.freedesktop.Notifications";
        Notifications notifications;
        QVERIFY(client_.registerObject(path, &notifications, QDBusConnection::ExportAllSlots));
        QVERIFY(client_.registerService(service));
        const auto retry = [&](uint id) {
            auto signal = QDBusMessage::createSignal(path, service, "ActionInvoked");
            signal << id << QStringLiteral("retry");
            QVERIFY(client_.send(signal));
        };
        DesktopServices::notifyTransfer(app, "Disabled", "Hidden");
        store.setSetting("downloadTransferNotifications", true);
        DesktopServices::notifyTransfer(app, "Downloading", "First");
        QTRY_COMPARE(notifications.serial, 1u);
        DesktopServices::notifyTransfer(app, "Downloading", "Half");
        QTRY_COMPARE(notifications.body, QString("Half"));
        QCOMPARE(notifications.serial, 1u);
        QCOMPARE(notifications.delivered.size(), 2);
        QVERIFY(!notifications.actions.contains("retry"));
        DesktopServices::dismissTransfer(app, DesktopServices::TransferAlert::Progress);
        QTRY_VERIFY(notifications.closed.contains(1));

        Downloads model(app);
        QSignalSpy requests(&app, &App::resolveRequested);
        MediaItem video;
        video.id = "abcdefghijk";
        video.title = "Fixture";
        model.enqueue(video);
        const auto fail = [&](qsizetype count, uint id) {
            QTRY_COMPARE(requests.size(), count);
            Source failure;
            failure.error = "Fixture failure";
            emit app.resolved(requests.last().first().toULongLong(), failure);
            QTRY_COMPARE(notifications.serial, id);
            QCOMPARE(model.state(0), Downloads::State::Failed);
            QVERIFY(notifications.actions.contains("retry"));
        };
        fail(1, 2);
        retry(2);
        retry(2);
        fail(2, 3);
        model.remove(0);
        QTRY_VERIFY(notifications.closed.contains(3));
        model.enqueue(video);
        fail(3, 4);
        retry(3);
        store.setSetting("downloadTransferNotifications", false);
        QTRY_VERIFY(notifications.closed.contains(4));
        retry(4);
        store.setSetting("downloadTransferNotifications", true);
        model.togglePaused(0);
        fail(4, 5);
        QVERIFY(store.switchProfile(other));
        QTRY_VERIFY(notifications.closed.contains(5));
        retry(5);
        store.setSetting("downloadTransferNotifications", true);
        store.setSetting("incognito", true);
        DesktopServices::notifyTransfer(app, "Private", "Hidden");
        store.setSetting("incognito", false);
        DesktopServices::notifyTransfer(app, "Visible", "Public update");
        QTRY_COMPARE(notifications.body, QString("Public update"));
        QCOMPARE(notifications.summary, QString("Visible"));
        QCOMPARE(notifications.serial, 6u);
        QCOMPARE(requests.size(), 4);
        QVERIFY(!notifications.delivered.contains("Private"));
        client_.unregisterService(service);
        client_.unregisterObject(path);
    }

    void notificationRevocation() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        store.setInstances({{"primary", "Fixture", QUrl("https://example.invalid"), {}}});
        store.setSetting("podcastNotifications", true);
        store.setSetting("feedNotifications", true);
        App app(store);
        QSignalSpy opened(&app, &App::navigationRequested);
        const QString path = "/org/freedesktop/Notifications";
        const QString service = "org.freedesktop.Notifications";
        Notifications notifications;
        QVERIFY(client_.registerObject(path, &notifications, QDBusConnection::ExportAllSlots));
        QVERIFY(client_.registerService(service));
        DesktopServices::notify(app, Page::Downloads, "Done", "File");
        QTRY_COMPARE(notifications.serial, 1u);
        DesktopServices::notify(app, Page::Subscriptions, "Feed", "Upload");
        QTRY_COMPARE(notifications.serial, 2u);
        DesktopServices::notify(app, Page::Podcasts, "RSS", "Episode");
        QTRY_COMPARE(notifications.serial, 3u);
        emit app.accountSessionChanged("primary", false);
        QTRY_COMPARE(notifications.closed, QList<uint>{2});
        store.setSetting("podcastNotifications", false);
        QTRY_COMPARE(notifications.closed, QList<uint>({2, 3}));
        emit app.accountSessionChanged("primary", true);
        DesktopServices::notify(app, Page::Subscriptions, "Pending", "In flight");
        DesktopServices::notify(app, Page::Subscriptions, "Queued", "Suppressed");
        store.setSetting("feedNotifications", false);
        QTRY_COMPARE(notifications.closed, QList<uint>({2, 3, 4}));
        for (uint id : {2u, 3u, 4u, 1u}) {
            auto signal = QDBusMessage::createSignal(path, service, "ActionInvoked");
            signal << id << QStringLiteral("default");
            QVERIFY(client_.send(signal));
        }
        QTRY_COMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().value<Page>(), Page::Downloads);
        QCOMPARE(notifications.serial, 4u);
        DesktopServices::notify(app, Page::Downloads, "Done again", "File");
        QTRY_COMPARE(notifications.serial, 5u);
        store.setSetting("downloadNotifications", false);
        QTRY_COMPARE(notifications.closed, QList<uint>({2, 3, 4, 5}));
        client_.unregisterService(service);
        client_.unregisterObject(path);
    }

    void targetNotificationActions() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const Instance selected{"primary", "Fixture", QUrl("https://feed.example"), {}};
        store.setInstances({selected});
        App app(store);
        QSignalSpy opened(&app, &App::navigationRequested);
        QSignalSpy windows(&app, &App::windowRequested);
        const QString path = "/org/freedesktop/Notifications";
        const QString service = "org.freedesktop.Notifications";
        Notifications notifications;
        QVERIFY(client_.registerObject(path, &notifications, QDBusConnection::ExportAllSlots));
        QVERIFY(client_.registerService(service));
        MediaItem channel;
        channel.id = "UCfixture";
        channel.title = "Test channel";
        channel.kind = Kind::Channel;
        channel.isPublic = true;
        channel.instanceId = selected.id;
        auto playlist = channel;
        playlist.kind = Kind::Playlist;
        playlist.id = "PLfixture";
        playlist.title = "Test playlist";
        QVERIFY(setNotificationEnabled(store, channel, true));
        QVERIFY(setNotificationEnabled(store, playlist, true));
        DesktopServices::notifyTarget(app, channel, "New upload");
        QTRY_COMPARE(notifications.serial, 1u);
        DesktopServices::notifyTarget(app, playlist, "New video");
        QTRY_COMPARE(notifications.serial, 2u);
        QVERIFY(setNotificationEnabled(store, channel, false));
        QTRY_COMPARE(notifications.closed, QList<uint>{1});
        DesktopServices::notifyTarget(app, channel, "No longer followed");
        for (uint id : {1u, 2u}) {
            auto signal = QDBusMessage::createSignal(path, service, "ActionInvoked");
            signal << id << QStringLiteral("default");
            QVERIFY(client_.send(signal));
        }
        QTRY_COMPARE(opened.size(), 1);
        QCOMPARE(opened.first().first().value<Page>(), Page::Details);
        const auto destination = opened.first().at(1).value<MediaItem>();
        QCOMPARE(destination.key(), playlist.key());
        QCOMPARE(destination.instanceId, selected.id);
        QCOMPARE(windows.size(), 1);
        DesktopServices::notifyTarget(app, playlist, "Another video");
        QTRY_COMPARE(notifications.serial, 3u);
        store.setInstances({});
        QTRY_COMPARE(notifications.closed, QList<uint>({1, 3}));
        client_.unregisterService(service);
        client_.unregisterObject(path);
    }

    void asynchronousNotification() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        QSignalSpy opened(&app, &App::navigationRequested);
        QSignalSpy windows(&app, &App::windowRequested);
        const QString path = "/org/freedesktop/Notifications";
        const QString service = "org.freedesktop.Notifications";
        Notifications notifications;
        QVERIFY(client_.registerObject(path, &notifications, QDBusConnection::ExportAllSlots));
        QVERIFY(client_.registerService(service));
        auto activate = [&](uint id) {
            auto signal = QDBusMessage::createSignal(path, service, "ActionInvoked");
            signal << id << QStringLiteral("default");
            return signal;
        };
        DesktopServices::notify(app, Page::Downloads, "Earlier", "Superseded before discovery");
        DesktopServices::notify(app, Page::Downloads, "Ready", "<b>Title</b> & song");
        QTRY_COMPARE(notifications.summary, "Ready");
        QCOMPARE(notifications.body, "&lt;b&gt;Title&lt;/b&gt; &amp; song");
        QCOMPARE(notifications.actions, QStringList({"default", "Open"}));
        DesktopServices::notify(app, Page::Podcasts, "First", "In flight");
        DesktopServices::notify(app, Page::Podcasts, "Second", "Superseded");
        DesktopServices::notify(app, Page::Podcasts, "Third", "Latest");
        QTRY_COMPARE(notifications.summary, "Third");
        QCOMPARE(notifications.delivered, QStringList({"Ready", "First", "Third"}));
        QCOMPARE(notifications.serial, 2u);
        DesktopServices::notify(app, Page::Podcasts, "New episode", "Episode");
        QTRY_COMPARE(notifications.summary, "New episode");
        QCOMPARE(notifications.serial, 2u);
        QVERIFY(QDBusConnection::sessionBus().send(activate(1)));
        QVERIFY(client_.send(activate(2)));
        QTRY_COMPARE(opened.size(), 1);
        QCOMPARE(opened.last().first().value<Page>(), Page::Podcasts);
        QCOMPARE(windows.last().first(), "raise");

        auto closed = QDBusMessage::createSignal(path, service, "NotificationClosed");
        closed << uint(1) << uint(2);
        QVERIFY(client_.send(closed));
        QVERIFY(client_.send(activate(1)));
        QVERIFY(client_.send(activate(2)));
        DesktopServices::notify(app, Page::Subscriptions, "Subscriptions", "New video");
        QTRY_COMPARE(notifications.serial, 3u);
        QVERIFY(store.switchProfile(store.addProfile("Other")));
        QTRY_COMPARE(notifications.closed, QList<uint>{3});
        QVERIFY(client_.send(activate(3)));
        DesktopServices::notify(app, Page::Downloads, "Done", "Video");
        QTRY_COMPARE(notifications.serial, 4u);
        QVERIFY(client_.send(activate(4)));
        QTRY_COMPARE(opened.size(), 2);
        QCOMPARE(opened.last().first().value<Page>(), Page::Downloads);
        QVERIFY(!opened.last().at(1).value<MediaItem>().extra.contains("openFeed"));

        DesktopServices::notify(app, Page::Subscriptions, "Live", "Stream");
        QTRY_COMPARE(notifications.serial, 5u);
        QDBusServiceWatcher owner(service, QDBusConnection::sessionBus(),
                                  QDBusServiceWatcher::WatchForOwnerChange);
        QSignalSpy changes(&owner, &QDBusServiceWatcher::serviceOwnerChanged);
        QVERIFY(client_.unregisterService(service));
        notifications.capabilities.clear();
        QVERIFY(client_.registerService(service));
        QTRY_COMPARE(changes.size(), 2);
        QVERIFY(client_.send(activate(5)));
        store.setSetting("incognito", true);
        DesktopServices::notify(app, Page::Podcasts, "Private", "Unpublished");
        store.setSetting("incognito", false);
        DesktopServices::notify(app, Page::Subscriptions, "Silent", "Plain & safe");
        QTRY_COMPARE(notifications.summary, "Silent");
        QCOMPARE(notifications.serial, 6u);
        QCOMPARE(notifications.body, "Plain & safe");
        QVERIFY(notifications.actions.isEmpty());
        QVERIFY(client_.send(activate(6)));
        QVERIFY(client_.unregisterService(service));
        QVERIFY(client_.registerService(service));
        QTRY_COMPARE(changes.size(), 4);
        notifications.capabilities = {"actions"};
        DesktopServices::notify(app, Page::Subscriptions, "Click", "Open subscriptions");
        QTRY_COMPARE(notifications.serial, 7u);
        QVERIFY(client_.send(activate(7)));
        QTRY_COMPARE(opened.size(), 3);
        QCOMPARE(opened.last().first().value<Page>(), Page::Subscriptions);
        QVERIFY(opened.last().at(1).value<MediaItem>().extra.value("openFeed").toBool());
        QCOMPARE(windows.size(), 3);
        client_.unregisterService(service);
        client_.unregisterObject(path);
    }
};

int main(int argc, char **argv) {
    if (argc > 1 && QByteArray(argv[1]) == "--isolated") {
        qputenv("QT_QPA_PLATFORM", "offscreen");
        QApplication app(argc, argv);
        DesktopServicesTest test;
        return QTest::qExec(&test, QStringList{app.applicationFilePath()} + app.arguments().mid(2));
    }
    QCoreApplication app(argc, argv);
    const auto args = app.arguments();
    if (args.value(1) == "--secondary") {
        DesktopServices services;
        try {
            return services.start(args.mid(2)) ? 1 : 0;
        } catch (const std::runtime_error &) {
            return 2;
        }
    }
    if (args.value(1) == "--offline") {
        QTemporaryDir dir;
        if (!dir.isValid())
            return 1;
        Store store(dir.path());
        App core(store);
        QSignalSpy opened(&core, &App::navigationRequested);
        DesktopServices services;
        if (!services.start({"--music-home"}))
            return 1;
        services.attach(core);
        if (opened.isEmpty() && !opened.wait())
            return 2;
        return opened.size() == 1 && opened.first().first().value<Page>() == Page::Music ? 0 : 3;
    }
    return QProcess::execute("dbus-run-session",
                             QStringList{"--", app.applicationFilePath(), "--isolated"} + args.mid(1));
}

#include "desktop_services_test.moc"
