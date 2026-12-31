#include "playback/video_surface.h"
#include "playback/render_backend.h"

#include <QApplication>
#include <QScreen>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>
#include <QToolButton>
#include <QVBoxLayout>
#include <QWheelEvent>
#include <QWindow>

#include <mpv/client.h>

#include <clocale>
#include <memory>

using namespace videre;

namespace {
struct GestureFixture {
    QWidget window;
    VideoSurface surface{&window};

    GestureFixture() {
        surface.setFixedSize(600, 300);
        window.resize(surface.size());
        window.show();
    }
};
}

class VideoSurfaceTest : public QObject {
    Q_OBJECT

private slots:
    void initTestCase()
    {
        std::setlocale(LC_NUMERIC, "C");
    }

    void rendererSelection()
    {
        for (const auto *value : {"1", "true", "YES", "on", "  True "})
            QVERIFY(render::softwareRequested(value));
        for (const auto *value : {"0", "false", "off", ""})
            QVERIFY(!render::softwareRequested(value));
        for (const auto *name : {"llvmpipe (LLVM 23.1.7, 256 bits)", "softpipe", "swrast",
                                 "Software Rasterizer", "ANGLE (SwiftShader Device)", "lavapipe"})
            QVERIFY(render::softwareRenderer(name));
        for (const auto *name : {"Mesa Intel UHD Graphics", "AMD Radeon (radeonsi, LLVM 23.1)",
                                 "NVIDIA GeForce", "virgl", "ANGLE", ""})
            QVERIFY(!render::softwareRenderer(name));
    }

    void controls()
    {
        VideoSurface surface;
        QSignalSpy play(&surface, &VideoSurface::clicked);
        QSignalSpy seek(&surface, &VideoSurface::seekRequested);
        QSignalSpy volume(&surface, &VideoSurface::volumeRequested);
        QTest::keyClick(&surface, Qt::Key_Space);
        QTest::keyClick(&surface, Qt::Key_Left);
        QTest::keyClick(&surface, Qt::Key_Right);
        QTest::keyClick(&surface, Qt::Key_Down);
        QTest::keyClick(&surface, Qt::Key_Up);
        QCOMPARE(play.size(), 1);
        QCOMPARE(seek.at(0).at(0).toLongLong(), -10000);
        QCOMPARE(seek.at(1).at(0).toLongLong(), 10000);
        QCOMPARE(volume.at(0).at(0).toInt(), -5);
        QCOMPARE(volume.at(1).at(0).toInt(), 5);
        auto scroll = [&surface] {
            QWheelEvent event({}, {}, {}, QPoint(0, 60), Qt::NoButton, Qt::NoModifier,
                              Qt::ScrollUpdate, false);
            QApplication::sendEvent(&surface, &event);
        };
        scroll();
        QCOMPARE(volume.count(), 2);
        scroll();
        QCOMPARE(volume.count(), 3);
        QCOMPARE(volume.at(2).at(0).toInt(), 5);
    }

    void tapZonesAndRepeat()
    {
        GestureFixture fixture;
        QVERIFY(QTest::qWaitForWindowExposed(&fixture.window));
        auto &surface = fixture.surface;
        surface.setGestureContext(true, true, 40000, 120000);
        QSignalSpy play(&surface, &VideoSurface::clicked);
        QSignalSpy seek(&surface, &VideoSurface::seekRequested);
        auto touch = QTest::touchEvent(&surface, QTest::createTouchDevice(), false);
        const auto tap = [&](int x) {
            touch.press(0, {x, 120}, &surface).commit();
            touch.release(0, {x, 120}, &surface).commit();
        };
        tap(500);
        QCOMPARE(seek.size(), 0);
        tap(500);
        surface.setGestureContext(true, true, 50000, 120000);
        tap(500);
        tap(100);
        tap(100);
        QCOMPARE(seek.size(), 3);
        QCOMPARE(seek.at(0).at(0).toLongLong(), 10000);
        QCOMPARE(seek.at(1).at(0).toLongLong(), 10000);
        QCOMPARE(seek.at(2).at(0).toLongLong(), -10000);
        QCOMPARE(play.size(), 0);
        tap(300);
        tap(300);
        QCOMPARE(play.size(), 1);
        surface.setGestureContext(false, false, 0, 0);
        tap(100);
        tap(100);
        QCOMPARE(seek.size(), 3);
        QCOMPARE(play.size(), 1);
        for (auto *timer : surface.findChildren<QTimer *>())
            QVERIFY(!timer->isActive());
    }

    void repeatedTapAccumulatesBeforeDecoderAcknowledgesSeek()
    {
        GestureFixture fixture;
        QVERIFY(QTest::qWaitForWindowExposed(&fixture.window));
        auto &surface = fixture.surface;
        surface.setGestureContext(true, false, 40000, 65000);
        QSignalSpy seek(&surface, &VideoSurface::seekRequested);
        auto touch = QTest::touchEvent(&surface, QTest::createTouchDevice(), false);
        for (int i = 0; i < 5; ++i) {
            touch.press(0, {500, 120}, &surface).commit();
            touch.release(0, {500, 120}, &surface).commit();
        }
        QCOMPARE(seek.size(), 3);
        QCOMPARE(seek.at(0).at(0).toLongLong(), 10000);
        QCOMPARE(seek.at(1).at(0).toLongLong(), 20000);
        QCOMPARE(seek.at(2).at(0).toLongLong(), 25000);
    }

    void dragAndCancel()
    {
        GestureFixture fixture;
        QVERIFY(QTest::qWaitForWindowExposed(&fixture.window));
        auto &surface = fixture.surface;
        surface.setGestureContext(true, false, 40000, 120000);
        QSignalSpy seek(&surface, &VideoSurface::seekRequested);
        QSignalSpy preview(&surface, &VideoSurface::seekPreviewChanged);
        auto touch = QTest::touchEvent(&surface, QTest::createTouchDevice(), false);
        touch.press(0, {300, 180}, &surface).commit();
        touch.move(0, {400, 180}, &surface).commit();
        QCOMPARE(preview.size(), 1);
        QCOMPARE(preview.last().at(0).toLongLong(), 55000);
        surface.setGestureContext(true, false, 41000, 120000);
        touch.move(0, {480, 100}, &surface).commit();
        QCOMPARE(preview.last().at(0).toLongLong(), 58000);
        QCOMPARE(seek.size(), 0);
        touch.release(0, {480, 100}, &surface).commit();
        QCOMPARE(preview.last().at(0).toLongLong(), -1);
        QCOMPARE(seek.size(), 1);
        QCOMPARE(seek.last().at(0).toLongLong(), 17000);
        touch.press(0, {300, 180}, &surface).commit();
        touch.move(0, {100, 180}, &surface).commit();
        QCOMPARE(preview.last().at(0).toLongLong(), 11000);
        surface.cancelGestures();
        QCOMPARE(preview.last().at(0).toLongLong(), -1);
        touch.release(0, {100, 180}, &surface).commit();
        QCOMPARE(seek.size(), 1);
        touch.press(0, {100, 120}, &surface).commit();
        touch.move(0, {110, 250}, &surface).commit();
        touch.release(0, {110, 250}, &surface).commit();
        QCOMPARE(seek.size(), 1);
    }

    void holdAndCancel()
    {
        GestureFixture fixture;
        QVERIFY(QTest::qWaitForWindowExposed(&fixture.window));
        auto &surface = fixture.surface;
        surface.setGestureContext(true, true, 40000, 120000);
        QSignalSpy seek(&surface, &VideoSurface::seekRequested);
        QSignalSpy boost(&surface, &VideoSurface::speedBoostRequested);
        auto touch = QTest::touchEvent(&surface, QTest::createTouchDevice(), false);
        touch.press(0, {500, 120}, &surface).commit();
        QTRY_COMPARE(boost.size(), 1);
        QVERIFY(boost.first().at(0).toBool());
        touch.release(0, {500, 120}, &surface).commit();
        QCOMPARE(boost.size(), 2);
        QVERIFY(!boost.last().at(0).toBool());
        touch.press(0, {500, 120}, &surface).commit();
        QTRY_COMPARE(boost.size(), 3);
        surface.setGestureContext(true, false, 41000, 120000);
        QCOMPARE(boost.size(), 4);
        QVERIFY(!boost.last().at(0).toBool());
        touch.release(0, {500, 120}, &surface).commit();
        QCOMPARE(boost.size(), 4);
        QCOMPARE(seek.size(), 0);
        surface.setGestureContext(true, true, 41000, 120000);
        touch.press(0, {500, 120}, &surface).commit();
        QTRY_COMPARE(boost.size(), 5);
        touch.stationary(0).press(1, {100, 120}, &surface).commit();
        QCOMPARE(boost.size(), 6);
        QVERIFY(!boost.last().at(0).toBool());
        touch.release(0, {500, 120}, &surface).release(1, {100, 120}, &surface).commit();
        QCOMPARE(seek.size(), 0);
        for (auto *timer : surface.findChildren<QTimer *>())
            QVERIFY(!timer->isActive());
    }

    void rewindUsesClockWithoutRepeatedSeeks()
    {
        GestureFixture fixture;
        QVERIFY(QTest::qWaitForWindowExposed(&fixture.window));
        auto &surface = fixture.surface;
        surface.setGestureContext(true, true, 40000, 120000);
        QSignalSpy seek(&surface, &VideoSurface::seekRequested);
        QSignalSpy preview(&surface, &VideoSurface::seekPreviewChanged);
        auto touch = QTest::touchEvent(&surface, QTest::createTouchDevice(), false);
        touch.press(0, {100, 120}, &surface).commit();
        QTRY_COMPARE(preview.size(), 1);
        const auto first = preview.first().at(0).toLongLong();
        QVERIFY(first >= 0 && first < 40000);
        surface.setGestureContext(true, true, 41000, 120000);
        QVERIFY(preview.last().at(0).toLongLong() <= first);
        QCOMPARE(seek.size(), 0);
        touch.release(0, {100, 120}, &surface).commit();
        QCOMPARE(preview.last().at(0).toLongLong(), -1);
        QCOMPARE(seek.size(), 1);
        QVERIFY(seek.first().at(0).toLongLong() <= first - 41000);
        preview.clear();
        surface.setGestureContext(true, true, 200, 120000);
        touch.press(0, {100, 120}, &surface).commit();
        QTRY_COMPARE(preview.size(), 1);
        QCOMPARE(preview.first().at(0).toLongLong(), 0);
        surface.cancelGestures();
        QCOMPARE(preview.last().at(0).toLongLong(), -1);
        touch.release(0, {100, 120}, &surface).commit();
        QCOMPARE(seek.size(), 1);
    }

    void renderWithWindowChanges()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QFile video(dir.filePath("bars.y4m"));
        QVERIFY(video.open(QIODevice::WriteOnly));
        video.write("YUV4MPEG2 W160 H90 F25:1 Ip A1:1 C420jpeg\n");
        for (int i = 0; i < 25; ++i) {
            video.write("FRAME\n");
            video.write(QByteArray(160 * 45, char(i < 12 ? 235 : 16)));
            video.write(QByteArray(160 * 45, char(i < 12 ? 16 : 235)));
            video.write(QByteArray(160 * 45, char(128)));
        }
        video.close();
        std::unique_ptr<mpv_handle, decltype(&mpv_terminate_destroy)> player(mpv_create(), mpv_terminate_destroy);
        QVERIFY(player);
        QCOMPARE(mpv_set_option_string(player.get(), "vo", "libmpv"), 0);
        QCOMPARE(mpv_set_option_string(player.get(), "ao", "null"), 0);
        QCOMPARE(mpv_set_option_string(player.get(), "pause", "yes"), 0);
        QCOMPARE(mpv_set_option_string(player.get(), "keep-open", "yes"), 0);
        QCOMPARE(mpv_initialize(player.get()), 0);
        VideoSurface surface;
        QSignalSpy failures(&surface, &VideoSurface::renderingFailed);
        QSignalSpy modes(&surface, &VideoSurface::modeChanged);
        surface.resize(480, 270);
        QVERIFY(surface.setPlayer(player.get()));
        const QByteArray file = QFile::encodeName(video.fileName());
        const char *load[] = {"loadfile", file.constData(), nullptr};
        QCOMPARE(mpv_command_async(player.get(), 0, load), 0);
        bool started = false;
        auto drain = [&] {
            while (const auto *event = mpv_wait_event(player.get(), 0)) {
                if (event->event_id == MPV_EVENT_NONE)
                    break;
                if (event->event_id == MPV_EVENT_PLAYBACK_RESTART)
                    started = true;
            }
            return started;
        };
        QTRY_VERIFY(drain());
        surface.show();
        QWindow *canvas = nullptr;
        for (auto *window : QApplication::allWindows()) {
            if (window->objectName() == "videoCanvas")
                canvas = window;
        }
        QVERIFY(canvas);
        if (render::softwareRequested(qgetenv("LIBGL_ALWAYS_SOFTWARE")))
            QCOMPARE(canvas->surfaceType(), QSurface::RasterSurface);
        bool inverted = false;
        auto visible = [&] {
            if (!canvas->isExposed())
                return false;
            if (QGuiApplication::platformName() != "xcb")
                return true;
            const auto image = canvas->screen()->grabWindow(canvas->winId()).toImage();
            if (image.isNull())
                return false;
            const int x = image.width() / 2;
            const int y = image.height() / 2;
            const int offset = (inverted ? -1 : 1) * qMin(image.height(), image.width()) / 8;
            return image.pixelColor(x, y - offset).red() > 200 &&
                   image.pixelColor(x, y + offset).red() < 45;
        };
        QTRY_VERIFY(visible());
        surface.setGestureContext(true, false, 0, 1000);
        QSignalSpy seek(&surface, &VideoSurface::seekRequested);
        auto touch = QTest::touchEvent(canvas, QTest::createTouchDevice(), false);
        const QPoint right(canvas->width() * 5 / 6, canvas->height() / 2);
        for (int i = 0; i < 2; ++i) {
            touch.press(0, right, canvas).commit();
            touch.release(0, right, canvas).commit();
        }
        QCOMPARE(seek.size(), 1);
        QCOMPARE(seek.first().at(0).toLongLong(), 1000);
        surface.toggleFullscreen();
        QVERIFY(surface.isFullscreen());
        QTRY_VERIFY(visible());
        surface.togglePictureInPicture();
        QVERIFY(surface.isPictureInPicture());
        QTRY_VERIFY(visible());
        auto *detached = surface.findChild<QWidget *>("detachedVideo");
        QVERIFY(detached);
        QVERIFY(detached->windowFlags().testFlag(Qt::WindowStaysOnTopHint));
        surface.setPlaying(true);
        auto *pause = detached->findChild<QToolButton *>("detachedPlay");
        QVERIFY(pause);
        QCOMPARE(pause->accessibleName(), VideoSurface::tr("Pause"));
        QSignalSpy play(&surface, &VideoSurface::clicked);
        pause->click();
        QCOMPARE(play.count(), 1);
        detached->close();
        QVERIFY(!surface.isPictureInPicture());
        QTRY_VERIFY(visible());
        surface.toggleFullscreen();
        QTest::keyClick(surface.findChild<QWidget *>("detachedVideo"), Qt::Key_Escape);
        QVERIFY(!surface.isFullscreen());
        QTRY_VERIFY(visible());
        surface.togglePictureInPicture();
        QVERIFY(surface.isPictureInPicture());
        QTRY_VERIFY(visible());
        surface.toggleFullscreen();
        QVERIFY(surface.isFullscreen());
        QTRY_VERIFY(visible());
        surface.exitDetached();
        QTRY_VERIFY(visible());
        QCOMPARE(modes.count(), 8);
        QWidget host;
        QVBoxLayout home(&host);
        QWidget toolbar;
        home.addWidget(&toolbar);
        surface.setFullscreenControls(&toolbar);
        surface.toggleFullscreen();
        QVERIFY(surface.isFullscreen());
        QCOMPARE(home.indexOf(&toolbar), -1);
        QCOMPARE(toolbar.window(), surface.findChild<QWidget *>("detachedVideo"));
        QVERIFY(!pause->isVisible());
        QTRY_VERIFY(visible());
        surface.togglePictureInPicture();
        QCOMPARE(home.indexOf(&toolbar), 0);
        QCOMPARE(toolbar.parentWidget(), &host);
        surface.toggleFullscreen();
        QCOMPARE(home.indexOf(&toolbar), -1);
        QCOMPARE(mpv_observe_property(player.get(), 1, "eof-reached", MPV_FORMAT_FLAG), 0);
        const char *playVideo[] = {"set", "pause", "no", nullptr};
        QCOMPARE(mpv_command_async(player.get(), 0, playVideo), 0);
        bool ended = false;
        auto atEnd = [&] {
            while (const auto *event = mpv_wait_event(player.get(), 0)) {
                if (event->event_id == MPV_EVENT_NONE)
                    break;
                if (event->event_id != MPV_EVENT_PROPERTY_CHANGE || event->reply_userdata != 1)
                    continue;
                const auto *property = static_cast<const mpv_event_property *>(event->data);
                if (property->format == MPV_FORMAT_FLAG && *static_cast<const int *>(property->data))
                    ended = true;
            }
            return ended;
        };
        QTRY_VERIFY(atEnd());
        inverted = true;
        QTRY_VERIFY(visible());
        QVERIFY(surface.setPlayer(nullptr));
        QCOMPARE(home.indexOf(&toolbar), 0);
        QVERIFY(!surface.isFullscreen());
        QCOMPARE(failures.count(), 0);
        QVERIFY(surface.setPlayer(player.get()));
    }
};

QTEST_MAIN(VideoSurfaceTest)
#include "video_surface_test.moc"
