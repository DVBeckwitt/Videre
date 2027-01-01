#include "playback/video_surface.h"
#include "core/seek_step.h"
#include "playback/render_backend.h"

#include <QApplication>
#include <QGridLayout>
#include <QPainter>
#include <QScreen>
#include <QScrollArea>
#include <QScrollBar>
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
struct StepPlayer {
    QTemporaryDir dir;
    Store store{dir.path()};
    App app{store};
    QSignalSpy requests{&app, &App::seekRequested};

    StepPlayer(VideoSurface &surface, qint64 position, qint64 duration) {
        PlayerState state;
        state.status = PlaybackStatus::Paused;
        state.seekable = state.hasVideo = true;
        state.positionMs = position;
        state.durationMs = duration;
        app.updateState(state);
        surface.setGestureContext(true, false, position, duration);
        QObject::connect(&surface, &VideoSurface::seekStepRequested, &app,
                         [this](bool forward) { seekStep(app, forward); });
    }
};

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

    void rasterBackingCompatibility()
    {
        const QSize pixels(7, 3);
        for (auto format : {QImage::Format_RGB32, QImage::Format_ARGB32, QImage::Format_ARGB32_Premultiplied}) {
            QImage image(pixels, format);
            QCOMPARE(render::rasterTarget(&image, pixels), &image);
            QVERIFY(!render::rasterTarget(&image, pixels.transposed()));
            {
                QImage shared = image;
                QVERIFY(!render::rasterTarget(&image, pixels));
                QCOMPARE(shared.constBits(), image.constBits());
            }
            QPainter painter(&image);
            QVERIFY(!render::rasterTarget(&image, pixels));
        }
        QImage rgba(pixels, QImage::Format_RGBA8888);
        QVERIFY(!render::rasterTarget(&rgba, pixels));
        QImage storage(8, 3, QImage::Format_RGB32);
        QImage padded(storage.bits(), pixels.width(), pixels.height(), storage.bytesPerLine(), storage.format());
        QVERIFY(!padded.isNull());
        QVERIFY(!render::rasterTarget(&padded, pixels));
    }

    void controls()
    {
        VideoSurface surface;
        QSignalSpy play(&surface, &VideoSurface::clicked);
        StepPlayer player(surface, 40000, 120000);
        auto &seek = player.requests;
        QSignalSpy volume(&surface, &VideoSurface::volumeRequested);
        QTest::keyClick(&surface, Qt::Key_Space);
        QTest::keyClick(&surface, Qt::Key_Left);
        QTest::keyClick(&surface, Qt::Key_Right);
        QTest::keyClick(&surface, Qt::Key_Down);
        QTest::keyClick(&surface, Qt::Key_Up);
        QCOMPARE(play.size(), 1);
        QCOMPARE(seek.size(), 2);
        QCOMPARE(seek.at(0).at(0).toLongLong(), 30000);
        QCOMPARE(seek.at(1).at(0).toLongLong(), 40000);
        QTest::keyClick(&surface, Qt::Key_L);
        QTest::keyClick(&surface, Qt::Key_J);
        QCOMPARE(seek.size(), 4);
        QCOMPARE(seek.at(2).at(0).toLongLong(), 51000);
        QCOMPARE(seek.at(3).at(0).toLongLong(), 40000);
        QTest::keyClick(&surface, Qt::Key_L, Qt::ControlModifier);
        QTest::keyClick(&surface, Qt::Key_J, Qt::ControlModifier);
        QCOMPARE(seek.size(), 4);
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

    void wheelOverEmbeddedVideoScrollsPage()
    {
        QScrollArea page;
        page.resize(640, 360);
        page.setVerticalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        auto *body = new QWidget;
        body->resize(600, 1200);
        auto *video = new VideoSurface(body);
        video->resize(600, 500);
        page.setWidget(body);
        page.show();
        QTRY_VERIFY(video->isVisible());
        auto *bar = page.verticalScrollBar();
        QVERIFY(bar->maximum() > 0);
        QSignalSpy volume(video, &VideoSurface::volumeRequested);
        const auto scroll = [video](int angle, int pixels = 0) {
            const auto pos = video->rect().center();
            QWheelEvent event(pos, video->mapToGlobal(pos), {0, pixels}, {0, angle},
                              Qt::NoButton, Qt::NoModifier, Qt::NoScrollPhase, false);
            QApplication::sendEvent(video, &event);
        };
        scroll(-120);
        QVERIFY(bar->value() > 0);
        const int step = bar->value();
        scroll(120);
        QCOMPARE(bar->value(), 0);
        scroll(-120, -10);
        QCOMPARE(bar->value(), step);
        scroll(120, 10);
        QCOMPARE(bar->value(), 0);
        scroll(120);
        QCOMPARE(bar->value(), 0);
        scroll(0, -17);
        QCOMPARE(bar->value(), 17);
        scroll(0, 17);
        QCOMPARE(bar->value(), 0);
        QVERIFY(volume.isEmpty());
        body->resize(600, 300);
        QTRY_COMPARE(bar->maximum(), 0);
        scroll(-120);
        QCOMPARE(volume.size(), 1);
        QCOMPARE(volume.first().first().toInt(), -5);
    }

    void mouseSeekAndRepeat_data()
    {
        QTest::addColumn<int>("direction");
        QTest::newRow("back") << -1;
        QTest::newRow("forward") << 1;
    }

    void mouseSeekAndRepeat()
    {
        QFETCH(int, direction);
        GestureFixture fixture;
        QVERIFY(QTest::qWaitForWindowExposed(&fixture.window));
        auto &surface = fixture.surface;
        StepPlayer player(surface, 25000, 50000);
        auto &seek = player.requests;
        QSignalSpy play(&surface, &VideoSurface::clicked);
        QSignalSpy steps(&surface, &VideoSurface::seekStepRequested);
        const QPoint side(direction < 0 ? 100 : 500, 150);
        auto *window = fixture.window.windowHandle();
        QTest::mouseDClick(window, Qt::LeftButton, {}, side);
        QCOMPARE(seek.size(), 1);
        QCOMPARE(seek.at(0).at(0).toLongLong(), 25000 + direction * 10000);
        QTest::mouseClick(window, Qt::LeftButton, {}, side);
        QCOMPARE(seek.size(), 2);
        QCOMPARE(seek.at(1).at(0).toLongLong(), 25000 + direction * 21000);
        QTest::mouseDClick(window, Qt::LeftButton, {}, side);
        QCOMPARE(seek.size(), 3);
        QCOMPARE(seek.at(2).at(0).toLongLong(), 25000 + direction * 25000);
        QCOMPARE(steps.size(), 4);
        QCOMPARE(play.size(), 0);
        for (auto *timer : surface.findChildren<QTimer *>())
            QVERIFY(!timer->isActive());
        surface.cancelGestures();
        QTest::mouseClick(window, Qt::LeftButton, {}, side);
        QTRY_COMPARE(play.size(), 1);
        QCOMPARE(seek.size(), 3);
    }

    void tapZonesAndRepeat()
    {
        GestureFixture fixture;
        QVERIFY(QTest::qWaitForWindowExposed(&fixture.window));
        auto &surface = fixture.surface;
        StepPlayer player(surface, 40000, 120000);
        auto &seek = player.requests;
        QSignalSpy play(&surface, &VideoSurface::clicked);
        auto touch = QTest::touchEvent(&surface, QTest::createTouchDevice(), false);
        const auto tap = [&](int x) {
            touch.press(0, {x, 120}, &surface).commit();
            touch.release(0, {x, 120}, &surface).commit();
        };
        tap(500);
        QCOMPARE(seek.size(), 0);
        tap(500);
        auto state = player.app.state();
        state.positionMs = 50000;
        player.app.updateState(state);
        surface.setGestureContext(true, true, 50000, 120000);
        tap(500);
        tap(100);
        tap(100);
        QCOMPARE(seek.size(), 3);
        QCOMPARE(seek.at(0).at(0).toLongLong(), 50000);
        QCOMPARE(seek.at(1).at(0).toLongLong(), 61000);
        QCOMPARE(seek.at(2).at(0).toLongLong(), 51000);
        QCOMPARE(play.size(), 0);
        tap(300);
        QCOMPARE(play.size(), 0);
        QTRY_COMPARE(play.size(), 1);
        surface.setGestureContext(false, false, 0, 0);
        tap(100);
        tap(100);
        QCOMPARE(seek.size(), 3);
        QCOMPARE(play.size(), 1);
        for (auto *timer : surface.findChildren<QTimer *>())
            QVERIFY(!timer->isActive());
    }

    void embeddedControlsFollowInput()
    {
        GestureFixture fixture;
        QVERIFY(QTest::qWaitForWindowExposed(&fixture.window));
        auto &surface = fixture.surface;
        QSignalSpy show(&surface, &VideoSurface::controlsRequested);
        QSignalSpy hide(&surface, &VideoSurface::controlsLeft);
        QSignalSpy hover(&surface, &VideoSurface::pointerHovered);
        QSignalSpy play(&surface, &VideoSurface::clicked);
        QEvent leave(QEvent::Leave);
        QApplication::sendEvent(&surface, &leave);
        hide.clear();
        hover.clear();
        QEnterEvent enter({15, 10}, {15, 10}, {15, 10});
        QApplication::sendEvent(&surface, &enter);
        QCOMPARE(show.size(), 1);
        QCOMPARE(hover.size(), 1);
        QVERIFY(hover.takeFirst().first().toBool());
        QApplication::sendEvent(&surface, &leave);
        QCOMPARE(hide.size(), 1);
        QCOMPARE(hover.size(), 1);
        QVERIFY(!hover.takeFirst().first().toBool());
        QFocusEvent focus(QEvent::FocusIn, Qt::TabFocusReason);
        QApplication::sendEvent(&surface, &focus);
        QCOMPARE(show.size(), 2);
        QMouseEvent move(QEvent::MouseMove, {15, 10}, {15, 10}, Qt::NoButton, {}, {});
        QApplication::sendEvent(&surface, &move);
        QApplication::sendEvent(&surface, &move);
        QCOMPARE(hover.size(), 1);
        QVERIFY(hover.takeFirst().first().toBool());
        const auto beforeTouch = show.size();
        auto touch = QTest::touchEvent(&surface, QTest::createTouchDevice(), false);
        touch.press(0, {200, 120}, &surface).commit();
        QVERIFY(show.size() > beforeTouch);
        QCOMPARE(hover.size(), 1);
        QVERIFY(!hover.takeFirst().first().toBool());
        touch.release(0, {200, 120}, &surface).commit();
        QVERIFY(play.isEmpty());
        surface.cancelGestures();
        for (auto *timer : surface.findChildren<QTimer *>())
            QVERIFY(!timer->isActive());
    }

    void repeatedTapAccumulatesBeforeDecoderAcknowledgesSeek()
    {
        GestureFixture fixture;
        QVERIFY(QTest::qWaitForWindowExposed(&fixture.window));
        auto &surface = fixture.surface;
        StepPlayer player(surface, 40000, 65000);
        player.store.setSetting("skipExponentially", false);
        auto &seek = player.requests;
        auto touch = QTest::touchEvent(&surface, QTest::createTouchDevice(), false);
        for (int i = 0; i < 5; ++i) {
            touch.press(0, {500, 120}, &surface).commit();
            touch.release(0, {500, 120}, &surface).commit();
        }
        QCOMPARE(seek.size(), 3);
        QCOMPARE(seek.at(0).at(0).toLongLong(), 50000);
        QCOMPARE(seek.at(1).at(0).toLongLong(), 60000);
        QCOMPARE(seek.at(2).at(0).toLongLong(), 65000);
    }

    void twoFingerChapterSteps()
    {
        GestureFixture fixture;
        QVERIFY(QTest::qWaitForWindowExposed(&fixture.window));
        auto &surface = fixture.surface;
        surface.setGestureContext(true, false, 40000, 120000);
        QSignalSpy chapters(&surface, &VideoSurface::chapterStepRequested);
        QSignalSpy play(&surface, &VideoSurface::clicked);
        QSignalSpy steps(&surface, &VideoSurface::seekStepRequested);
        QSignalSpy seeks(&surface, &VideoSurface::seekRequested);
        auto touch = QTest::touchEvent(&surface, QTest::createTouchDevice(), false);
        const auto press = [&](int x) {
            touch.press(0, {x, 120}, &surface).press(1, {x + 24, 120}, &surface).commit();
        };
        const auto release = [&](int x) {
            touch.release(0, {x, 120}, &surface).release(1, {x + 24, 120}, &surface).commit();
        };
        for (int x : {100, 480}) {
            press(x);
            release(x);
            QVERIFY(chapters.isEmpty());
            touch.press(0, {x, 120}, &surface).commit();
            touch.stationary(0).press(1, {x + 24, 120}, &surface).commit();
            QVERIFY(chapters.isEmpty());
            touch.release(0, {x, 120}, &surface).stationary(1).commit();
            QVERIFY(chapters.isEmpty());
            touch.release(1, {x + 24, 120}, &surface).commit();
            QCOMPARE(chapters.size(), 1);
            QCOMPARE(chapters.takeFirst().first().toBool(), x > surface.width() / 2);
        }

        press(100);
        release(100);
        press(100);
        touch.move(0, {180, 120}, &surface).move(1, {204, 120}, &surface).commit();
        release(180);
        press(480);
        release(480);
        press(480);
        surface.cancelGestures();
        release(480);
        press(100);
        release(100);
        touch.press(0, {100, 120}, &surface).commit();
        touch.release(0, {100, 120}, &surface).commit();
        surface.setGestureContext(false, false, 0, 0);
        for (int i = 0; i < 2; ++i) {
            press(480);
            release(480);
        }
        QVERIFY(chapters.isEmpty() && play.isEmpty() && steps.isEmpty() && seeks.isEmpty());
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

    void renderWithWindowChanges_data()
    {
        QTest::addColumn<bool>("gestures");
        QTest::newRow("detached-controls") << false;
        QTest::newRow("fullscreen-input") << true;
    }

    void renderWithWindowChanges()
    {
        QFETCH(bool, gestures);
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
        QWidget window;
        QVBoxLayout layout(&window);
        const bool wayland = QGuiApplication::platformName().startsWith("wayland");
        layout.setContentsMargins(0, 0, 0, wayland ? 1 : 0);
        VideoSurface surface(&window);
        layout.addWidget(&surface);
        QSignalSpy failures(&surface, &VideoSurface::renderingFailed);
        QSignalSpy modes(&surface, &VideoSurface::modeChanged);
        window.resize(480, 270);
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
        window.show();
        const auto videoWindow = []() -> QWindow * {
            for (auto *candidate : QApplication::allWindows()) {
                if (candidate->objectName() == "videoCanvas")
                    return candidate;
            }
            return nullptr;
        };
        auto *canvas = videoWindow();
        QVERIFY(canvas);
        if (render::softwareRequested(qgetenv("LIBGL_ALWAYS_SOFTWARE")))
            QCOMPARE(canvas->surfaceType(), QSurface::RasterSurface);
        const auto canvasType = canvas->surfaceType();
        const bool offscreen = QGuiApplication::platformName() == "offscreen";
        bool inverted = false;
        auto visible = [&] {
            auto *host = surface.isFullscreen() || surface.isPictureInPicture()
                             ? surface.findChild<QWidget *>("detachedVideo") : &window;
            if (!host || !host->windowHandle() || !host->windowHandle()->isExposed() ||
                !host->windowHandle()->isAncestorOf(canvas) || !canvas->isExposed())
                return false;
            if (wayland && (!host->isActiveWindow() || canvas->size() != host->layout()->itemAt(0)->widget()->size()))
                return false;
            if (!offscreen && QGuiApplication::platformName() != "xcb")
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
        const bool checkPixels = !gestures && (offscreen || QGuiApplication::platformName() == "xcb");
        const auto frame = [&] { return canvas->screen()->grabWindow(canvas->winId()).toImage(); };
        const auto pixel = [&](QPoint point) {
            const auto image = frame();
            const auto position = point * canvas->devicePixelRatio();
            return image.rect().contains(position) ? image.pixelColor(position) : QColor();
        };
        if (checkPixels) {
            const auto normal = frame();
            const auto theme = window.palette().color(QPalette::Window);
            const auto corners = normal.rect().adjusted(1, 1, -1, -1);
            for (const auto point : {corners.topLeft(), corners.topRight(), corners.bottomLeft(), corners.bottomRight()})
                QCOMPARE(normal.pixelColor(point), theme);
            const auto size = canvas->size();
            surface.setAmbientMode(true);
            QImage ambient;
            QTRY_VERIFY((ambient = frame()).size() == normal.size() && ambient != normal);
            const QRect center(normal.width() / 4, normal.height() / 4, normal.width() / 2, normal.height() / 2);
            QCOMPARE(ambient.copy(center), normal.copy(center));
            QCOMPARE(canvas->size(), size);
            surface.setAmbientMode(false);
            QTRY_COMPARE(frame(), normal);
            const auto bandLight = [&] {
                const auto image = frame();
                return image.isNull() ? -1 : image.pixelColor(image.width() / 2, image.height() - 4).green();
            };
            const int background = bandLight();
            QVERIFY(background >= 0 && background < 20);
            QPixmap band(canvas->width(), 41);
            band.fill(Qt::green);
            surface.setControlsOverlay(band, 1);
            QTRY_VERIFY(bandLight() > 245);
            constexpr int radius = 13;
            QCOMPARE(pixel({1, canvas->height() - 2}), theme);
            QCOMPARE(pixel({radius, canvas->height() - 2}), QColor(Qt::green));
            QPixmap settings(32, 24);
            settings.fill(Qt::magenta);
            const QPoint origin(32, canvas->height() - 32);
            const auto sample = origin + settings.rect().center();
            surface.setSettingsOverlay(settings, origin);
            QTRY_COMPARE(pixel(sample), QColor(Qt::magenta));
            QCOMPARE(pixel(origin - QPoint(1, 0)), QColor(Qt::green));
            const QPoint shift(settings.width(), 0);
            surface.setSettingsOverlay(settings, origin + shift);
            QTRY_COMPARE(pixel(sample + shift), QColor(Qt::magenta));
            QCOMPARE(pixel(sample), QColor(Qt::green));
            settings.fill(QColor(0, 0, 0, 128));
            surface.setSettingsOverlay(settings, origin);
            QTRY_VERIFY(qAbs(pixel(sample).green() - 127) <= 1);
            QCOMPARE(pixel(sample + shift), QColor(Qt::green));
            surface.setSettingsOverlay({}, {});
            QTRY_COMPARE(pixel(sample), QColor(Qt::green));
            QVERIFY(visible());
            surface.setControlsOverlay(band, .5);
            QTRY_VERIFY(qAbs(bandLight() - (255 + background) / 2) <= 2);
            const QImage halfGreen = frame();
            band.fill(Qt::red);
            surface.setControlsOverlay(band, .5);
            const auto original = normal.pixelColor(sample * canvas->devicePixelRatio());
            QTRY_VERIFY(qAbs(pixel(sample).red() - (255 + original.red()) / 2) <= 2);
            QVERIFY(qAbs(pixel(sample).green() - original.green() / 2) <= 2);
            band.fill(Qt::green);
            surface.setControlsOverlay(band, .5);
            QTRY_COMPARE(frame(), halfGreen);
            QPixmap compact(canvas->width(), 17);
            compact.fill(Qt::blue);
            surface.setControlsOverlay(compact, 1);
            QTRY_COMPARE(pixel(sample), original);
            QCOMPARE(pixel({canvas->width() / 2, canvas->height() - 4}), QColor(Qt::blue));
            surface.setControlsOverlay({}, 0);
            QTRY_COMPARE(bandLight(), background);
            QTRY_COMPARE(frame(), normal);
            QVERIFY(visible());
        }
        auto *canvasParent = canvas->parent();
        const QSize embeddedSize = surface.size();
        window.showFullScreen();
        if (offscreen)
            QTRY_COMPARE(canvas->size(), surface.screen()->geometry().size());
        QTRY_VERIFY(window.isFullScreen() && canvas->size() == surface.size() && visible());
        QCOMPARE(canvas->parent(), canvasParent);
        window.showNormal();
        if (offscreen)
            QTRY_COMPARE(canvas->size(), embeddedSize);
        QTRY_VERIFY(!window.isFullScreen() && canvas->size() == surface.size() && visible());
        QCOMPARE(canvas->parent(), canvasParent);
        QCOMPARE(modes.count(), 0);
        QCOMPARE(failures.count(), 0);
        StepPlayer steps(surface, 0, 1000);
        auto &seek = steps.requests;
        const QPoint right(canvas->width() * 5 / 6, canvas->height() / 2);
        auto touch = QTest::touchEvent(canvas, QTest::createTouchDevice(), false);
        if (gestures) {
            QSignalSpy play(&surface, &VideoSurface::clicked);
            QSignalSpy controls(&surface, &VideoSurface::controlsRequested);
            QTest::mouseMove(canvas, right);
            QTRY_VERIFY(!controls.isEmpty());
            surface.setGestureContext(false, false, 0, 0);
            QTest::mouseDClick(canvas, Qt::LeftButton, {}, right);
            QVERIFY(!surface.isFullscreen());
            QVERIFY(seek.isEmpty());
            surface.setGestureContext(true, false, 0, 1000);
            QTest::mouseDClick(canvas, Qt::LeftButton, {}, right);
            QCOMPARE(modes.count(), 0);
            QCOMPARE(seek.size(), 1);
            QCOMPARE(seek.takeFirst().first().toLongLong(), 1000);
            surface.cancelGestures();
            QTest::mouseDClick(canvas, Qt::LeftButton);
            QVERIFY(surface.isFullscreen());
            QTRY_VERIFY(visible());
            surface.exitDetached();
            QTRY_VERIFY(visible());
            QTest::keyClick(canvas, Qt::Key_F);
            QVERIFY(surface.isFullscreen());
            QTRY_VERIFY(visible());
            QTest::keyClick(canvas, Qt::Key_F);
            QVERIFY(!surface.isFullscreen());
            QTRY_VERIFY(visible());
            const auto swipe = [&](QPoint start, QPoint end) {
                touch.press(0, start, canvas).commit();
                touch.move(0, end, canvas).commit();
                touch.release(0, end, canvas).commit();
            };
            auto center = QRect(QPoint(), canvas->size()).center();
            swipe(center, center - QPoint(0, 20));
            QVERIFY(!surface.isFullscreen());
            touch.press(0, center, canvas).commit();
            touch.move(0, center - QPoint(0, 80), canvas).commit();
            QVERIFY(!surface.isFullscreen());
            surface.cancelGestures();
            touch.release(0, center - QPoint(0, 80), canvas).commit();
            QVERIFY(!surface.isFullscreen());
            swipe(center, center - QPoint(0, 80));
            QVERIFY(surface.isFullscreen());
            QTRY_VERIFY(visible());
            center = QRect(QPoint(), canvas->size()).center();
            QSignalSpy volume(&surface, &VideoSurface::volumeRequested);
            const QPoint edge(canvas->width() * 5 / 6, center.y());
            const auto lift = canvas->height() / 4;
            surface.setVolumeLevel(0.5);
            const auto swipeDuringDeactivation = [&](QWidget *owner) {
                touch.press(0, edge, canvas).commit();
                QEvent deactivation(QEvent::WindowDeactivate);
                QApplication::sendEvent(owner, &deactivation);
                touch.move(0, edge - QPoint(0, lift), canvas).commit();
                touch.release(0, edge - QPoint(0, lift), canvas).commit();
            };
            swipeDuringDeactivation(&surface);
            QCOMPARE(volume.size(), 1);
            QCOMPARE(volume.first().first().toInt(), qRound(100.0 * lift / canvas->height()));
            auto *fullscreen = surface.findChild<QWidget *>("detachedVideo");
            QVERIFY(fullscreen);
            swipeDuringDeactivation(fullscreen);
            QCOMPARE(volume.size(), 1);
            surface.setVolumeLevel(0.9);
            touch.press(0, edge, canvas).commit();
            touch.move(0, edge - QPoint(0, lift), canvas).commit();
            touch.move(0, edge, canvas).commit();
            touch.release(0, edge, canvas).commit();
            QCOMPARE(volume.size(), 3);
            QCOMPARE(volume.at(1).first().toInt(), 10);
            QCOMPARE(volume.at(2).first().toInt(), -10);
            surface.setVolumeLevel(0.204);
            swipe(edge, edge + QPoint(0, lift));
            QCOMPARE(volume.size(), 4);
            QCOMPARE(volume.last().first().toInt(), -21);
            QVERIFY(surface.isFullscreen());
            swipe(center, center + QPoint(0, 80));
            QVERIFY(!surface.isFullscreen());
            QTRY_VERIFY(visible());
            QCOMPARE(modes.count(), 6);
            QVERIFY(play.isEmpty());
            center = QRect(QPoint(), canvas->size()).center();
            for (int i = 0; i < 2; ++i) {
                touch.press(0, center, canvas).commit();
                touch.release(0, center, canvas).commit();
            }
            QVERIFY(surface.isFullscreen());
            QTRY_VERIFY(visible());
            QVERIFY(play.isEmpty());
            surface.exitDetached();
            QTRY_VERIFY(visible());
            if (!wayland)
                window.activateWindow();
            QVERIFY(QTest::qWaitForWindowActive(&window));
            const QPoint left(canvas->width() / 6, canvas->height() / 2);
            QTest::mouseMove(canvas, left);
            controls.clear();
            QTest::mouseClick(canvas, Qt::LeftButton, {}, left);
            QVERIFY(!controls.isEmpty());
            QVERIFY(!surface.isFullscreen());
            QVERIFY(seek.isEmpty());
            QTRY_COMPARE(play.size(), 1);
            surface.setPlaying(true);
            touch.press(0, center, canvas).commit();
            touch.release(0, center, canvas).commit();
            QTRY_COMPARE(play.size(), 2);
            QVERIFY(seek.isEmpty());
            QVERIFY(surface.setPlayer(nullptr));
            QCOMPARE(failures.count(), 0);
            return;
        }
        for (int i = 0; i < 2; ++i) {
            touch.press(0, right, canvas).commit();
            touch.release(0, right, canvas).commit();
        }
        QCOMPARE(seek.size(), 1);
        QCOMPARE(seek.first().at(0).toLongLong(), 1000);
        const QPoint marker(64, 64);
        if (checkPixels) {
            QPixmap settings(24, 24);
            settings.fill(Qt::magenta);
            surface.setSettingsOverlay(settings, marker - QPoint(12, 12));
            QTRY_COMPARE(pixel(marker), QColor(Qt::magenta));
        }
        surface.toggleFullscreen();
        QVERIFY(surface.isFullscreen());
        QTRY_VERIFY(visible());
        if (checkPixels) {
            const auto restored = pixel(marker);
            QVERIFY(restored.isValid() && restored.red() == restored.green());
            QCOMPARE(pixel({1, 1}), pixel({13, 1}));
        }
        surface.togglePictureInPicture();
        QVERIFY(surface.isPictureInPicture());
        QTRY_VERIFY(visible());
        auto *detached = surface.findChild<QWidget *>("detachedVideo");
        QVERIFY(detached);
        QVERIFY(detached->windowFlags().testFlag(Qt::WindowStaysOnTopHint));
        auto *pin = detached->findChild<QToolButton *>("pipPin");
        auto *maximize = detached->findChild<QToolButton *>("pipMaximize");
        auto *exit = detached->findChild<QToolButton *>("exitDetached");
        QVERIFY(exit && exit->isVisible());
        QCOMPARE(exit->accessibleName(), VideoSurface::tr("Close picture in picture"));
        QVERIFY(pin && pin->isVisible() && pin->isCheckable() && pin->isChecked());
        QVERIFY(maximize && maximize->isVisible() && maximize->isCheckable());
        QCOMPARE(maximize->isChecked(), detached->isMaximized());
        if (!wayland) {
            QRect resized(QPoint(), QSize(512, 320));
            resized.moveCenter(detached->screen()->availableGeometry().center());
            detached->setGeometry(resized);
            QTRY_VERIFY(detached->size() == resized.size() && visible());
        }
        const auto pipGeometry = detached->geometry();
        const auto geometryRestored = [&] {
            return wayland ? detached->size() == pipGeometry.size() : detached->geometry() == pipGeometry;
        };
        pin->click();
        QVERIFY(!pin->isChecked());
        QVERIFY(!detached->windowFlags().testFlag(Qt::WindowStaysOnTopHint));
        QTRY_VERIFY(visible());
        QTRY_VERIFY(geometryRestored());
        if (!wayland) {
            QVERIFY(!detached->isMaximized());
            maximize->click();
            QTRY_VERIFY(detached->isMaximized() && maximize->isChecked() && visible());
            for (const bool pinned : {true, false}) {
                pin->click();
                QCOMPARE(pin->isChecked(), pinned);
                QCOMPARE(detached->windowFlags().testFlag(Qt::WindowStaysOnTopHint), pinned);
                QTRY_VERIFY(detached->isMaximized() && maximize->isChecked() && visible());
            }
            maximize->click();
            QTRY_VERIFY(!detached->isMaximized() && !maximize->isChecked() && visible());
            QTRY_COMPARE(detached->geometry(), pipGeometry);
        }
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
        QVERIFY(!pin->isVisible() && !maximize->isVisible());
        QVERIFY(!window.windowFlags().testFlag(Qt::WindowStaysOnTopHint));
        surface.toggleFullscreen();
        QTRY_VERIFY(visible());
        auto *fullscreen = surface.findChild<QWidget *>("detachedVideo");
        QVERIFY(fullscreen && fullscreen != detached);
        QCOMPARE(exit->accessibleName(), VideoSurface::tr("Return to player"));
        QVERIFY(!fullscreen->windowFlags().testFlag(Qt::WindowStaysOnTopHint));
        QVERIFY(!pin->isVisible() && !maximize->isVisible());
        QTest::keyClick(fullscreen, Qt::Key_Escape);
        QVERIFY(!surface.isFullscreen());
        QTRY_VERIFY(visible());
        surface.togglePictureInPicture();
        QVERIFY(surface.isPictureInPicture());
        QTRY_VERIFY(visible());
        QCOMPARE(surface.findChild<QWidget *>("detachedVideo"), detached);
        QCOMPARE(exit->accessibleName(), VideoSurface::tr("Close picture in picture"));
        QTRY_VERIFY(geometryRestored());
        QVERIFY(pin->isVisible() && !pin->isChecked());
        QVERIFY(!detached->windowFlags().testFlag(Qt::WindowStaysOnTopHint));
        QCOMPARE(maximize->isChecked(), detached->isMaximized());
        pin->click();
        QVERIFY(pin->isChecked());
        QVERIFY(detached->windowFlags().testFlag(Qt::WindowStaysOnTopHint));
        QTRY_VERIFY(visible());
        QTRY_VERIFY(geometryRestored());
        surface.toggleFullscreen();
        QVERIFY(surface.isFullscreen());
        QTRY_VERIFY(visible());
        surface.exitDetached();
        QTRY_VERIFY(visible());
        QCOMPARE(modes.count(), 8);
        QToolButton toolbar;
        toolbar.setText("Playback");
        layout.addWidget(&toolbar);
        QTRY_VERIFY(toolbar.isVisible());
        surface.setFullscreenControls(&toolbar);
        surface.toggleFullscreen();
        QVERIFY(surface.isFullscreen());
        QCOMPARE(layout.indexOf(&toolbar), -1);
        QCOMPARE(toolbar.window(), surface.findChild<QWidget *>("detachedVideo"));
        QVERIFY(!pause->isVisible());
        QTRY_VERIFY(visible());
        surface.togglePictureInPicture();
        QCOMPARE(layout.indexOf(&toolbar), 1);
        QCOMPARE(toolbar.parentWidget(), &window);
        QTRY_VERIFY(visible());
        surface.toggleFullscreen();
        QCOMPARE(layout.indexOf(&toolbar), -1);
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
        QCOMPARE(layout.indexOf(&toolbar), 1);
        QVERIFY(!surface.isFullscreen());
        QCOMPARE(failures.count(), 0);
        const char *pauseVideo[] = {"set", "pause", "yes", nullptr};
        QCOMPARE(mpv_command(player.get(), pauseVideo), 0);
        QVERIFY(surface.setPlayer(player.get()));
        canvas = videoWindow();
        QVERIFY(canvas);
        QCOMPARE(canvas->surfaceType(), canvasType);
        started = false;
        inverted = false;
        QCOMPARE(mpv_command_async(player.get(), 0, load), 0);
        QTRY_VERIFY(drain());
        QTRY_VERIFY(visible());
        QWidget panel;
        QGridLayout home(&panel);
        QToolButton overlay;
        home.addWidget(&overlay, 0, 0, Qt::AlignBottom);
        surface.setFullscreenControls(&overlay);
        QTRY_VERIFY(overlay.isVisible() && surface.isAncestorOf(&overlay));
        QTRY_COMPARE(overlay.mapTo(&surface, QPoint(0, overlay.height())).y(), surface.height());
        surface.toggleFullscreen();
        QTRY_VERIFY(visible() && overlay.isVisible());
        QCOMPARE(overlay.window(), surface.findChild<QWidget *>("detachedVideo"));
        surface.togglePictureInPicture();
        QTRY_VERIFY(visible());
        QCOMPARE(overlay.parentWidget(), &panel);
        surface.exitDetached();
        QTRY_VERIFY(visible() && overlay.isVisible() && surface.isAncestorOf(&overlay));
        QVERIFY(surface.setPlayer(nullptr));
        QCOMPARE(overlay.parentWidget(), &panel);
        window.hide();
        QCOMPARE(failures.count(), 0);
    }
};

QTEST_MAIN(VideoSurfaceTest)
#include "video_surface_test.moc"
