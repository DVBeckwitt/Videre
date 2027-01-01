#include "video_surface.h"
#include "pip_platform.h"
#include "render_backend.h"
#include "transport_button.h"
#include "watch_scroll.h"

#include <QApplication>
#include <QBackingStore>
#include <QBoxLayout>
#include <QGridLayout>
#include <QKeyEvent>
#include <QLineF>
#include <QOffscreenSurface>
#include <QOpenGLContext>
#include <QOpenGLFunctions>
#include <QPainter>
#include <QPixmap>
#include <QPushButton>
#include <QScreen>
#include <QStyleHints>
#include <QTimer>
#include <QTouchEvent>
#include <QWindow>
#include <QtMath>
#include <QtOpenGL/QOpenGLPaintDevice>

#include <mpv/client.h>
#include <mpv/render_gl.h>

#include <atomic>
#include <memory>
#include <utility>

namespace videre {

namespace {
constexpr int cornerRadius = 13;
constexpr int volumeStep = 5;
constexpr int wheelStep = 120;
constexpr int controlsTimeoutMs = 2500;
constexpr int holdDelayMs = 200;
constexpr int repeatTapMs = 800;
constexpr qint64 dragSpanMs = 90000;
constexpr qreal fineSeekLift = 56;
constexpr qreal fineSeekScale = 0.25;
constexpr int rewindRate = 2;
constexpr int fullscreenSwipePx = 56;
constexpr int fastSwipePx = 32;
constexpr int fastSwipePxPerSecond = 650;
constexpr int chapterTapMs = 500;
constexpr int chapterDoubleTapMs = 300;
constexpr int chapterTapTravelPx = 18;
constexpr int chapterTapDistancePx = 100;

int seekZone(qreal x, int width)
{
    return x < width / 3.0 ? -1 : x > width * 2.0 / 3.0 ? 1 : 0;
}

void *resolveGl(void *context, const char *name)
{
    return reinterpret_cast<void *>(static_cast<QOpenGLContext *>(context)->getProcAddress(name));
}
}

class VideoSurface::DetachedWindow final : public QWidget {
public:
    using QWidget::QWidget;
    QSize restoreSize;

    void setPinned(bool pinned)
    {
        // QWidget::setWindowFlag hides and reparents the live video on X11.
        windowHandle()->setFlag(Qt::WindowStaysOnTopHint, pinned);
        overrideWindowFlags(windowFlags().setFlag(Qt::WindowStaysOnTopHint, pinned));
        pinChanged_ = true;
    }

    void prepareForVideo()
    {
        if (QGuiApplication::platformName() != "xcb")
            return;
        // XCB otherwise replaces the host on show, after its native children have moved in.
        if (std::exchange(pinChanged_, false))
            destroy();
        setAttribute(Qt::WA_DontCreateNativeAncestors);
        winId();
    }

protected:
    void paintEvent(QPaintEvent *event) override
    {
        QWidget::paintEvent(event);
        const int edge = layout()->contentsMargins().bottom();
        if (edge)
            QPainter(this).fillRect(0, height() - edge, width(), edge, Qt::black);
    }

private:
    bool pinChanged_ = false;
};

class VideoCanvas final : public QWindow {
public:
    VideoCanvas(VideoSurface *owner, bool ambient) : owner_(owner), ambient_(ambient)
    {
        setObjectName(QStringLiteral("videoCanvas"));
        setFlag(Qt::WindowTransparentForInput);
        if (owner_->parentWidget())
            owner_->parentWidget()->installEventFilter(this);
        if (QGuiApplication::platformName().startsWith(QStringLiteral("wayland"))) {
            if (auto *area = enclosingScrollArea(owner_)) {
                viewport_ = area->viewport();
                viewport_->installEventFilter(this);
            }
        }
    }

    bool clipsToViewport() const { return viewport_; }

    ~VideoCanvas() override
    {
        if (!renderer_)
            return;
        mpv_render_context_set_update_callback(renderer_, nullptr, nullptr);
        if (gl_)
            gl_->makeCurrent(&offscreen_);
        mpv_render_context_free(renderer_);
        if (gl_)
            gl_->doneCurrent();
    }

    int attach(mpv_handle *player, QPointer<QScreen> &softwareScreen)
    {
        if (!attachGl(player, softwareScreen)) {
            if (gl_)
                qWarning("OpenGL video output unavailable, using libmpv software rendering");
            gl_.reset();
            offscreen_.destroy();
            setSurfaceType(RasterSurface);
            if (QGuiApplication::platformName().startsWith(QStringLiteral("wayland"))) {
                // An opaque subsurface can suppress frame callbacks to its Wayland container.
                auto raster = format();
                raster.setAlphaBufferSize(8);
                setFormat(raster);
            }
            mpv_render_param params[] = {
                {MPV_RENDER_PARAM_API_TYPE, const_cast<char *>(MPV_RENDER_API_TYPE_SW)}, {}};
            const int result = mpv_render_context_create(&renderer_, player, params);
            if (result < 0)
                return result;
            backing_ = std::make_unique<QBackingStore>(this);
        }
        mpv_render_context_set_update_callback(renderer_, scheduleFrame, this);
        return 0;
    }

    void setControlsOverlay(const QPixmap &pixels, qreal opacity)
    {
        opacity = pixels.isNull() ? 0 : qBound<qreal>(0, opacity, 1);
        if (opacity == overlayOpacity_ && (!opacity || pixels.cacheKey() == overlay_.cacheKey()))
            return;
        const bool sameBand = opacity > 0 && overlay_.deviceIndependentSize() == pixels.deviceIndependentSize();
        overlay_ = opacity > 0 ? pixels : QPixmap();
        overlayOpacity_ = opacity;
        requestRedraw(sameBand);
    }

    void setSettingsOverlay(const QPixmap &pixmap, QPoint position)
    {
        if (settings_.cacheKey() == pixmap.cacheKey() && (pixmap.isNull() || position == settingsPosition_))
            return;
        settings_ = pixmap;
        settingsPosition_ = position;
        requestRedraw();
    }

    void setAmbientMode(bool enabled)
    {
        ambient_ = enabled;
        corners_ = {};
        if (embedded())
            requestRedraw();
    }

private:
    bool embedded() const { return !owner_->isFullscreen() && !owner_->isPictureInPicture(); }

    void requestRedraw(bool controlsOnly = false)
    {
        if (!controlsOnly)
            controlsBase_ = {};
        if (isExposed() && !fullyClipped_) {
            redrawPending_ = true;
            scheduleFrame(this);
        }
    }

protected:
    bool eventFilter(QObject *object, QEvent *event) override
    {
        if (object == viewport_ && event->type() == QEvent::Resize)
            updateClip();
        if (event->type() == QEvent::PaletteChange && object == owner_->parentWidget()) {
            corners_ = {};
            if (embedded())
                requestRedraw();
        }
        return QWindow::eventFilter(object, event);
    }

    void moveEvent(QMoveEvent *) override
    {
        updateClip();
    }

    void exposeEvent(QExposeEvent *) override
    {
        updateClip();
        if (isExposed())
            render(true);
    }

    void resizeEvent(QResizeEvent *) override
    {
        updateClip();
        requestRedraw();
    }

private:
    void updateClip()
    {
        if (!viewport_)
            return;
        const QRect bounds(QPoint(), size());
        const QRect viewport(mapFromGlobal(viewport_->mapToGlobal(QPoint())), viewport_->size());
        const auto outside = embedded() && !viewport.contains(bounds) ? QRegion(bounds).subtracted(viewport) : QRegion();
        const bool fullyClipped = embedded() && !bounds.intersects(viewport);
        if (outside == outside_ && fullyClipped == fullyClipped_)
            return;
        outside_ = outside;
        fullyClipped_ = fullyClipped;
        controlsBase_ = {};
        if (isExposed()) {
            redrawPending_ = true;
            scheduleFrame(this);
        }
    }

    bool attachGl(mpv_handle *player, QPointer<QScreen> &softwareScreen)
    {
        const auto platform = QGuiApplication::platformName();
        if (platform != QStringLiteral("xcb") && !platform.startsWith(QStringLiteral("wayland")))
            return false;
        if (render::softwareRequested(qgetenv("LIBGL_ALWAYS_SOFTWARE")))
            return false;
        gl_ = std::make_unique<QOpenGLContext>();
        if (softwareScreen && softwareScreen == gl_->screen() && softwareScreen == owner_->screen()) {
            gl_.reset();
            return false;
        }
        softwareScreen.clear();
        auto format = gl_->format();
        format.setSwapInterval(0);
        if (viewport_)
            format.setAlphaBufferSize(8);
        gl_->setFormat(format);
        if (!gl_->create() || (viewport_ && gl_->format().alphaBufferSize() <= 0))
            return false;
        offscreen_.setFormat(gl_->format());
        offscreen_.create();
        if (!offscreen_.isValid() || !gl_->makeCurrent(&offscreen_))
            return false;

        const auto *name = gl_->functions()->glGetString(GL_RENDERER);
        if (name && render::softwareRenderer(reinterpret_cast<const char *>(name))) {
            if (gl_->screen() == owner_->screen())
                softwareScreen = gl_->screen();
            gl_->doneCurrent();
            gl_.reset();
            return false;
        }

        mpv_opengl_init_params init{resolveGl, gl_.get()};
        mpv_render_param params[] = {
            {MPV_RENDER_PARAM_API_TYPE, const_cast<char *>(MPV_RENDER_API_TYPE_OPENGL)},
            {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &init}, {}, {}};
#if QT_CONFIG(xcb)
        if (auto *x11 = qGuiApp->nativeInterface<QNativeInterface::QX11Application>())
            params[2] = {MPV_RENDER_PARAM_X11_DISPLAY, x11->display()};
#endif
#if QT_VERSION >= QT_VERSION_CHECK(6, 7, 0) && QT_FEATURE_wayland == 1
        if (auto *wayland = qGuiApp->nativeInterface<QNativeInterface::QWaylandApplication>())
            params[2] = {MPV_RENDER_PARAM_WL_DISPLAY, wayland->display()};
#endif
        const int result = mpv_render_context_create(&renderer_, player, params);
        gl_->doneCurrent();
        if (result < 0)
            return false;
        setSurfaceType(OpenGLSurface);
        setFormat(gl_->format());
        return true;
    }

    static void scheduleFrame(void *context)
    {
        auto *canvas = static_cast<VideoCanvas *>(context);
        if (canvas->queued_.exchange(true))
            return;
        QMetaObject::invokeMethod(canvas, [canvas] {
            canvas->queued_ = false;
            canvas->render(false);
        }, Qt::QueuedConnection);
    }

    bool canPresent(bool redraw) const
    {
        if (viewport_)
            return !fullyClipped_ || redraw || redrawPending_;
        // On X11 the child window stays exposed when the watch page scrolls it out of view.
        return !embedded() || !owner_->visibleRegion().isEmpty();
    }

    void render(bool redraw)
    {
        const bool present = isExposed() && !size().isEmpty() && canPresent(redraw);
        if (gl_ && !gl_->makeCurrent(present ? static_cast<QSurface *>(this) : &offscreen_)) {
            fail(VideoSurface::tr("Could not activate the video display."));
            return;
        }
        const bool newFrame = mpv_render_context_update(renderer_) & MPV_RENDER_UPDATE_FRAME;
        const bool redrawRequested = std::exchange(redrawPending_, false);
        if (newFrame || redraw || !present)
            controlsBase_ = {};
        int result = 0;
        int block = 0;
        if (newFrame && (!present || fullyClipped_)) {
            int skip = 1;
            mpv_render_param params[] = {{MPV_RENDER_PARAM_SKIP_RENDERING, &skip},
                                         {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {}};
            result = mpv_render_context_render(renderer_, params);
        }
        if (present && result >= 0 && (redraw || redrawRequested || newFrame)) {
            const QSize pixels = size() * devicePixelRatio();
            if (gl_) {
                if (!fullyClipped_) {
                    mpv_opengl_fbo fbo{int(gl_->defaultFramebufferObject()), pixels.width(), pixels.height(), 0};
                    int flip = 1;
                    mpv_render_param params[] = {{MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
                                                 {MPV_RENDER_PARAM_FLIP_Y, &flip},
                                                 {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {}};
                    result = mpv_render_context_render(renderer_, params);
                }
                if (result >= 0 && needsOverlay())
                    result = paintGlOverlay(pixels);
                if (result >= 0)
                    gl_->swapBuffers(this);
            } else {
                result = renderRaster(pixels, block);
            }
        }
        if (gl_)
            gl_->doneCurrent();
        if (result < 0)
            fail(QString::fromUtf8(mpv_error_string(result)));
    }

    bool needsOverlay() const
    {
        return embedded() || !overlay_.isNull() || !settings_.isNull() || !outside_.isEmpty();
    }

    void paintFrame(QPainter &painter)
    {
        const int r = qRound(cornerRadius * devicePixelRatio());
        if (corners_.width() != 2 * r) {
            const auto palette = owner_->parentWidget() ? owner_->parentWidget()->palette() : QGuiApplication::palette();
            QImage mask(2 * r, 2 * r, QImage::Format_ARGB32_Premultiplied);
            mask.fill(palette.color(QPalette::Window));
            QPainter cutout(&mask);
            cutout.setRenderHint(QPainter::Antialiasing);
            cutout.setCompositionMode(QPainter::CompositionMode_Source);
            cutout.setPen(Qt::NoPen);
            if (ambient_) {
                auto accent = palette.color(QPalette::Highlight);
                accent.setAlphaF(.18);
                QRadialGradient glow(r, r, r);
                glow.setColorAt(0, Qt::transparent);
                glow.setColorAt(1, accent);
                cutout.setBrush(glow);
            } else {
                cutout.setBrush(Qt::transparent);
            }
            cutout.drawEllipse(QRectF(mask.rect()));
            cutout.end();
            corners_ = QPixmap::fromImage(std::move(mask));
        }
        const int right = width() - cornerRadius;
        const int bottom = height() - cornerRadius;
        for (int y : {0, 1}) {
            for (int x : {0, 1}) {
                painter.drawPixmap(QRect(x * right, y * bottom, cornerRadius, cornerRadius),
                                   corners_, QRect(x * r, y * r, r, r));
            }
        }
        if (ambient_) {
            for (int side : {0, 1}) {
                painter.drawPixmap(QRect(cornerRadius, side * bottom, right - cornerRadius, cornerRadius),
                                   corners_, QRect(r, side * r, 1, r));
                painter.drawPixmap(QRect(side * right, cornerRadius, cornerRadius, bottom - cornerRadius),
                                   corners_, QRect(side * r, r, r, 1));
            }
        }
    }

    void paintOverlay(QPainter &painter)
    {
        if (fullyClipped_) {
            painter.setCompositionMode(QPainter::CompositionMode_Source);
            painter.fillRect(QRect(QPoint(), size()), Qt::transparent);
            return;
        }
        if (!overlay_.isNull()) {
            const qreal band = overlay_.deviceIndependentSize().height();
            painter.setOpacity(overlayOpacity_);
            painter.drawPixmap(QRectF(0, height() - band, width(), band), overlay_, overlay_.rect());
            painter.setOpacity(1);
        }
        if (!settings_.isNull())
            painter.drawPixmap(settingsPosition_, settings_);
        if (embedded() && qMin(width(), height()) >= 2 * cornerRadius)
            paintFrame(painter);
        if (!outside_.isEmpty()) {
            painter.setCompositionMode(QPainter::CompositionMode_Source);
            for (const auto &rect : outside_)
                painter.fillRect(rect, Qt::transparent);
        }
    }

    int paintGlOverlay(QSize pixels)
    {
        auto *functions = gl_->functions();
        functions->glBindFramebuffer(GL_FRAMEBUFFER, gl_->defaultFramebufferObject());
        QOpenGLPaintDevice device(pixels);
        device.setDevicePixelRatio(devicePixelRatio());
        QPainter painter(&device);
        if (!painter.isActive())
            return MPV_ERROR_VO_INIT_FAILED;
        paintOverlay(painter);
        // Hand the context back to libmpv with Qt's native painting defaults.
        painter.beginNativePainting();
        functions->glBindTexture(GL_TEXTURE_2D, 0);
        functions->glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
        painter.endNativePainting();
        return 0;
    }

    int renderPixels(QImage &target, int block)
    {
        int dimensions[] = {target.width(), target.height()};
        const char *format = Q_BYTE_ORDER == Q_LITTLE_ENDIAN ? "bgr0" : "0rgb";
        size_t stride = target.bytesPerLine();
        auto *bits = target.bits();
        if (!bits)
            return MPV_ERROR_NOMEM;
        mpv_render_param params[] = {{MPV_RENDER_PARAM_SW_SIZE, dimensions},
                                     {MPV_RENDER_PARAM_SW_FORMAT, const_cast<char *>(format)},
                                     {MPV_RENDER_PARAM_SW_STRIDE, &stride},
                                     {MPV_RENDER_PARAM_SW_POINTER, bits},
                                     {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {}};
        const int result = mpv_render_context_render(renderer_, params);
        if (result >= 0) {
            // libmpv leaves the unused byte of bgr0 and 0rgb unspecified.
            auto *data = reinterpret_cast<QRgb *>(bits);
            const auto count = target.sizeInBytes() / sizeof(QRgb);
            for (size_t i = 0; i < count; ++i)
                data[i] |= 0xff000000u;
        }
        return result;
    }

    int renderRaster(QSize pixels, int block)
    {
        const QRect bounds{QPoint(), size()};
        backing_->resize(size());
        const int band = qMin(height(), qCeil(overlay_.deviceIndependentSize().height()));
        const QRect controls(0, height() - band, width(), band);
        const int top = qFloor(controls.top() * devicePixelRatio());
        const QRect strip(0, top, pixels.width(), pixels.height() - top);
        const bool reuse = !controlsBase_.isNull() && controlsBase_.size() == strip.size();
        const QRect dirty = reuse ? controls : bounds;
        backing_->beginPaint(dirty);
        auto *device = backing_->paintDevice();
        auto *target = fullyClipped_ || reuse ? nullptr : render::rasterTarget(device, pixels);
        int result = 0;
        if (target) {
            if (!image_.isNull())
                image_ = {};
            result = renderPixels(*target, block);
        } else if (!fullyClipped_ && !reuse) {
            if (image_.size() != pixels)
                image_ = QImage(pixels, QImage::Format_RGB32);
            result = image_.isNull() ? MPV_ERROR_NOMEM : renderPixels(image_, block);
        }
        // Keep only the clean video under the controls, so progress updates need no second scale.
        if (result >= 0 && band && !fullyClipped_ && !reuse) {
            controlsBase_ = (target ? *target : image_).copy(strip);
            controlsBase_.setDevicePixelRatio(devicePixelRatio());
        }
        if (result >= 0 && (!target || needsOverlay())) {
            QPainter painter(device);
            if (painter.isActive()) {
                if (reuse) {
                    painter.setClipRect(controls);
                    painter.drawImage(QPointF(0, top / devicePixelRatio()), controlsBase_);
                } else if (!target && !fullyClipped_) {
                    painter.drawImage(bounds, image_);
                }
                paintOverlay(painter);
            } else
                result = MPV_ERROR_VO_INIT_FAILED;
        }
        backing_->endPaint();
        if (result >= 0)
            backing_->flush(dirty);
        return result;
    }

    void fail(const QString &message)
    {
        if (!failed_) {
            failed_ = true;
            emit owner_->renderingFailed(message);
        }
    }

    VideoSurface *owner_;
    std::atomic_bool queued_ = false;
    bool failed_ = false;
    mpv_render_context *renderer_ = nullptr;
    QOffscreenSurface offscreen_;
    std::unique_ptr<QOpenGLContext> gl_;
    std::unique_ptr<QBackingStore> backing_;
    QImage image_;
    QImage controlsBase_;
    QPointer<QWidget> viewport_;
    QRegion outside_;
    bool fullyClipped_ = false;
    bool ambient_;
    QPixmap corners_;
    QPixmap settings_;
    QPoint settingsPosition_;
    QPixmap overlay_;
    qreal overlayOpacity_ = 0;
    bool redrawPending_ = false;
};

void VideoSurface::setControlsOverlay(const QPixmap &pixels, qreal opacity)
{
    if (canvas_)
        canvas_->setControlsOverlay(pixels, opacity);
}

void VideoSurface::setSettingsOverlay(const QPixmap &pixmap, QPoint position)
{
    if (canvas_)
        canvas_->setSettingsOverlay(pixmap, position);
}

void VideoSurface::setAmbientMode(bool enabled)
{
    if (ambientMode_ == enabled)
        return;
    ambientMode_ = enabled;
    if (canvas_)
        canvas_->setAmbientMode(enabled);
}

VideoSurface::VideoSurface(QWidget *parent)
    : QWidget(parent), hold_(new QTimer(this)), singleClick_(new QTimer(this)),
      hideControls_(new QTimer(this))
{
    setObjectName(QStringLiteral("videoSurface"));
    setAttribute(Qt::WA_AcceptTouchEvents);
    setMouseTracking(true);
    setAccessibleName(tr("Video"));
    setAccessibleDescription(tr("Click, tap or press Space to play or pause. Double-click or double-tap either side to seek, or the center for fullscreen. J and L seek. F toggles fullscreen."));
    setFocusPolicy(Qt::StrongFocus);
    setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Expanding);
    setAutoFillBackground(true);
    auto black = palette();
    black.setColor(QPalette::Window, Qt::black);
    setPalette(black);
    (new QVBoxLayout(this))->setContentsMargins(0, 0, 0, 0);
    installEventFilter(this);
    hold_->setSingleShot(true);
    hold_->setTimerType(Qt::PreciseTimer);
    connect(hold_, &QTimer::timeout, this, [this] {
        if (touch_ != TouchAction::Press || !canBoost_)
            return;
        lastTap_.invalidate();
        if (touchZone_ < 0) {
            touch_ = TouchAction::Rewind;
            emit seekPreviewChanged(rewindTarget());
        } else {
            touch_ = TouchAction::Boost;
            emit speedBoostRequested(true);
        }
    });
    singleClick_->setSingleShot(true);
    singleClick_->setTimerType(Qt::PreciseTimer);
    connect(singleClick_, &QTimer::timeout, this, &VideoSurface::clicked);
    connect(qApp, &QApplication::focusChanged, this, [this](QWidget *before, QWidget *) {
        if (isFullscreen() && activeControls() && activeControls()->isAncestorOf(before))
            showControls();
    });
    hideControls_->setSingleShot(true);
    connect(hideControls_, &QTimer::timeout, this, [this] {
        if (property("videoSettingsOpen").toBool())
            return;
        auto *controls = activeControls();
        if (isFullscreen() && controls && touch_ == TouchAction::Idle && !controls->underMouse() &&
            !controls->isAncestorOf(QApplication::focusWidget())) {
            controls->hide();
            if (canvas_)
                container_->setCursor(Qt::BlankCursor);
        }
    });
}

VideoSurface::~VideoSurface()
{
    mode_ = Mode::Embedded;
    restoreControls();
    delete container_;
}

void VideoSurface::setFullscreenControls(QWidget *controls)
{
    if (controls == fullscreenControls_)
        return;
    if (isFullscreen())
        exitDetached();
    restoreControls();
    if (fullscreenControls_)
        fullscreenControls_->removeEventFilter(this);
    fullscreenControls_ = controls;
    if (controls) {
        controls->installEventFilter(this);
        mountControls();
    }
}

QWidget *VideoSurface::activeControls() const
{
    return controlsIndex_ >= 0 ? fullscreenControls_.data() : controls_;
}

void VideoSurface::mountControls()
{
    if (!container_ || !fullscreenControls_ || isPictureInPicture() || controlsHome_ ||
        !fullscreenControls_->parentWidget())
        return;
    auto *home = fullscreenControls_->parentWidget()->layout();
    if (!home || home->indexOf(fullscreenControls_) < 0)
        return;
    auto *grid = qobject_cast<QGridLayout *>(home);
    if (!grid && (!isFullscreen() || !qobject_cast<QBoxLayout *>(home)))
        return;
    controlsHome_ = home;
    controlsIndex_ = home->indexOf(fullscreenControls_);
    if (grid) {
        // Keep the controls inside the native scroll clip without creating an opaque sibling window.
        auto *overlay = static_cast<QGridLayout *>(container_->layout());
        if (!overlay) {
            overlay = new QGridLayout(container_);
            overlay->setContentsMargins(0, 0, 0, 0);
        }
        overlay->addWidget(fullscreenControls_, 0, 0, Qt::AlignBottom);
        fullscreenControls_->show();
    }
}

void VideoSurface::restoreControls()
{
    if (controlsIndex_ < 0)
        return;
    if (controlsHome_ && fullscreenControls_) {
        if (auto *box = qobject_cast<QBoxLayout *>(controlsHome_))
            box->insertWidget(controlsIndex_, fullscreenControls_);
        else if (auto *grid = qobject_cast<QGridLayout *>(controlsHome_))
            grid->addWidget(fullscreenControls_, 0, 0, Qt::AlignBottom);
        fullscreenControls_->show();
    }
    controlsIndex_ = -1;
    controlsHome_.clear();
}

bool VideoSurface::setPlayer(mpv_handle *player)
{
    if (player == player_)
        return true;
    cancelGestures();
    restoreControls();
    delete container_;
    container_ = nullptr;
    canvas_ = nullptr;
    player_ = nullptr;
    if (!player) {
        exitDetached();
        return true;
    }
    auto canvas = std::make_unique<VideoCanvas>(this, ambientMode_);
    const int result = canvas->attach(player, softwareScreen_);
    if (result < 0) {
        exitDetached();
        emit renderingFailed(QString::fromUtf8(mpv_error_string(result)));
        return false;
    }
    player_ = player;
    canvas_ = canvas.release();
    canvas_->installEventFilter(this);
    container_ = QWidget::createWindowContainer(canvas_, this);
    // Native scroll ancestors can block Wayland frame callbacks even while the video is visible.
    if (canvas_->clipsToViewport())
        container_->setAttribute(Qt::WA_DontCreateNativeAncestors);
    container_->setFocusPolicy(Qt::StrongFocus);
    container_->setMouseTracking(true);
    container_->setAccessibleName(accessibleName());
    container_->setAccessibleDescription(accessibleDescription());
    container_->setAttribute(Qt::WA_AcceptTouchEvents);
    container_->installEventFilter(this);
    if (mode_ == Mode::Embedded)
        layout()->addWidget(container_);
    else
        static_cast<QVBoxLayout *>(detached_->layout())->insertWidget(0, container_, 1);
    mountControls();
    container_->show();
    return true;
}

bool VideoSurface::isFullscreen() const
{
    return mode_ == Mode::Fullscreen;
}

bool VideoSurface::isPictureInPicture() const
{
    return mode_ == Mode::PictureInPicture;
}

void VideoSurface::toggleFullscreen()
{
    setMode(isFullscreen() ? Mode::Embedded : Mode::Fullscreen);
}

void VideoSurface::togglePictureInPicture()
{
    setMode(isPictureInPicture() ? Mode::Embedded : Mode::PictureInPicture);
}

void VideoSurface::exitDetached()
{
    setMode(Mode::Embedded);
}

void VideoSurface::setPlaying(bool playing)
{
    playing_ = playing;
    if (play_) {
        play_->setActionIcon(playing ? TransportButton::Pause : TransportButton::Play,
                             playing ? tr("Pause") : tr("Play"));
    }
}

void VideoSurface::setVolumeLevel(double level)
{
    volumePercent_ = 100 * qBound(0., level, 1.);
}

void VideoSurface::setSeekStepSeconds(int backward, int forward)
{
    if (backward == backwardSeconds_ && forward == forwardSeconds_)
        return;
    backwardSeconds_ = backward;
    forwardSeconds_ = forward;
    if (back_) {
        back_->setSeekSeconds(backward);
        forward_->setSeekSeconds(forward);
    }
}

void VideoSurface::createDetachedWindow()
{
    auto *&window = isFullscreen() ? fullscreen_ : pip_;
    if (window) {
        detached_ = window;
        return;
    }
    const auto flags = isFullscreen() || hyprlandPip() ? Qt::Window : Qt::Window | Qt::WindowStaysOnTopHint;
    detached_ = window = new DetachedWindow(this, flags);
    detached_->setWindowTitle(isFullscreen() ? tr("Videre") : QStringLiteral("Videre — Picture in Picture"));
    detached_->setAttribute(Qt::WA_QuitOnClose, false);
    detached_->setFocusPolicy(Qt::StrongFocus);
    detached_->installEventFilter(this);
    auto *column = new QVBoxLayout(detached_);
    // Wayland may suppress frame callbacks when video fully covers its parent.
    const bool keepEdge = isFullscreen()
        && QGuiApplication::platformName().startsWith(QStringLiteral("wayland"));
    column->setContentsMargins(0, 0, 0, keepEdge ? 1 : 0);
    column->setSpacing(0);
    if (controls_)
        return;
    auto *restore = new QPushButton(tr("Return video here"), this);
    restore->setObjectName(QStringLiteral("restoreVideo"));
    restore->setCursor(Qt::PointingHandCursor);
    connect(restore, &QPushButton::clicked, this, &VideoSurface::exitDetached);
    layout()->addWidget(restore);
    layout()->setAlignment(restore, Qt::AlignCenter);
    restore_ = restore;
    controls_ = new QWidget(this);
    controls_->hide();
    controls_->installEventFilter(this);
    controls_->setAutoFillBackground(true);
    auto palette = controls_->palette();
    palette.setColor(QPalette::Window, QColor(22, 20, 29));
    palette.setColor(QPalette::WindowText, Qt::white);
    controls_->setPalette(palette);
    auto *row = new QHBoxLayout(controls_);
    row->setContentsMargins(6, 4, 6, 4);
    auto addButton = [this, row](QString title, TransportButton::Icon icon, auto handler) {
        auto *button = new TransportButton(icon, title, controls_);
        connect(button, &QToolButton::clicked, this, handler);
        row->addWidget(button);
        return button;
    };
    const auto pinLabel = hyprlandPip() ? tr("Stay on top across workspaces") : tr("Stay on top");
    pipPin_ = addButton(pinLabel, TransportButton::Pin, [this](bool pinned) {
        if (hyprlandPip())
            setHyprlandPipPinned(pipPin_, pinned);
        else
            pip_->setPinned(pinned);
    });
    pipPin_->setObjectName(QStringLiteral("pipPin"));
    pipPin_->setCheckable(true);
    row->addStretch();
    back_ = addButton({}, TransportButton::Rewind, [this] { emit seekStepRequested(false); });
    back_->setSeekSeconds(backwardSeconds_);
    back_->setEnabled(seekable_);
    play_ = addButton(tr("Play"), TransportButton::Play, &VideoSurface::clicked);
    play_->setObjectName(QStringLiteral("detachedPlay"));
    play_->setEmphasized(true);
    setPlaying(playing_);
    forward_ = addButton({}, TransportButton::Forward, [this] { emit seekStepRequested(true); });
    forward_->setSeekSeconds(forwardSeconds_);
    forward_->setEnabled(seekable_);
    row->addStretch();
    pipMaximize_ = addButton(tr("Maximize"), TransportButton::Maximize, [this](bool maximize) {
        if (hyprlandPip()) {
            const auto available = pip_->screen()->availableGeometry().size();
            if (maximize)
                pip_->restoreSize = pip_->size();
            setHyprlandPipSize(pipMaximize_, maximize, maximize ? available : pip_->restoreSize.boundedTo(available));
        } else if (pip_->isMaximized())
            pip_->showNormal();
        else
            pip_->showMaximized();
    });
    pipMaximize_->setObjectName(QStringLiteral("pipMaximize"));
    pipMaximize_->setCheckable(true);
    exitDetached_ = addButton({}, TransportButton::Collapse, &VideoSurface::exitDetached);
    exitDetached_->setObjectName(QStringLiteral("exitDetached"));
}

void VideoSurface::updatePipMaximize()
{
    const bool maximized = hyprlandPip()
        ? pip_->restoreSize.isValid() && pip_->size() == pip_->screen()->availableGeometry().size()
        : pip_->isMaximized();
    pipMaximize_->setChecked(maximized);
    pipMaximize_->setActionIcon(maximized ? TransportButton::Restore : TransportButton::Maximize,
                                maximized ? tr("Restore") : tr("Maximize"));
}

void VideoSurface::setPointerHovered(bool hovered)
{
    hovered = hovered && mode_ == Mode::Embedded;
    if (pointerHovered_ == hovered)
        return;
    pointerHovered_ = hovered;
    emit pointerHovered(hovered);
}

void VideoSurface::showControls()
{
    if (mode_ == Mode::Embedded) {
        emit controlsRequested();
        return;
    }
    auto *controls = activeControls();
    if (!isFullscreen() || !controls)
        return;
    controls->show();
    if (canvas_)
        container_->unsetCursor();
    hideControls_->start(controlsTimeoutMs);
}

void VideoSurface::setMode(Mode mode)
{
    if (mode_ == mode || (!container_ && mode != Mode::Embedded))
        return;
    cancelGestures();
    setControlsOverlay({}, 0);
    setSettingsOverlay({}, {});
    hideControls_->stop();
    if (canvas_)
        container_->unsetCursor();
    auto *previous = detached_;
    if (previous)
        previous->setObjectName(QString());
    mode_ = mode;
    setPointerHovered(false);
    if (isPictureInPicture() || qobject_cast<QBoxLayout *>(controlsHome_))
        restoreControls();
    mountControls();
    if (mode == Mode::Embedded) {
        detached_ = nullptr;
        restore_->hide();
        if (container_) {
            layout()->addWidget(container_);
            container_->show();
            if (controlsHome_ && fullscreenControls_)
                fullscreenControls_->show();
            setFocus();
        }
    } else {
        const bool firstPip = isPictureInPicture() && !pip_;
        createDetachedWindow();
        restore_->show();
        detached_->setObjectName(QStringLiteral("detachedVideo"));
        pipPin_->setVisible(isPictureInPicture());
        pipMaximize_->setVisible(isPictureInPicture());
        if (isPictureInPicture())
            exitDetached_->setActionIcon(TransportButton::Close, tr("Close picture in picture"));
        else
            exitDetached_->setActionIcon(TransportButton::Collapse, tr("Return to player"));
        if (isFullscreen() || firstPip)
            detached_->setScreen(screen());
        if (isPictureInPicture())
            pipPin_->setChecked(pip_->windowFlags().testFlag(Qt::WindowStaysOnTopHint));
        detached_->prepareForVideo();
        auto *layout = static_cast<QVBoxLayout *>(detached_->layout());
        layout->insertWidget(0, container_, 1);
        auto *controls = activeControls();
        if (controls != controls_)
            controls_->hide();
        if (controls->parentWidget() != container_ && layout->indexOf(controls) < 0)
            layout->addWidget(controls);
        container_->show();
        controls->show();
        controls->raise();
        if (isFullscreen()) {
            detached_->setGeometry(screen()->geometry());
            detached_->showFullScreen();
            showControls();
        } else {
            if (firstPip) {
                const QRect desktop = screen()->availableGeometry().intersected(screen()->geometry());
                const QSize size = QSize(400, 225 + controls_->sizeHint().height()).boundedTo(desktop.size());
                QRect pip(QPoint(), size);
                pip.moveBottomRight(desktop.bottomRight());
                detached_->setGeometry(pip);
            }
            detached_->show();
            updatePipMaximize();
        }
        detached_->setFocus();
    }
    if (previous)
        previous->hide();
    emit modeChanged();
}

void VideoSurface::setGestureContext(bool seekable, bool canBoost, qint64 positionMs,
                                     qint64 durationMs)
{
    durationMs_ = qMax<qint64>(0, durationMs);
    positionMs_ = qBound<qint64>(0, positionMs, durationMs_);
    const bool wasSeekable = seekable_;
    const bool couldBoost = canBoost_;
    seekable_ = seekable && durationMs_ > 0;
    canBoost_ = seekable_ && canBoost;
    if (wasSeekable != seekable_ && back_) {
        back_->setEnabled(seekable_);
        forward_->setEnabled(seekable_);
    }
    if (wasSeekable != seekable_ || (couldBoost && !canBoost_ && touch_ != TouchAction::Idle))
        cancelGestures();
    else if (touch_ == TouchAction::Rewind)
        emit seekPreviewChanged(rewindTarget());
}

qint64 VideoSurface::rewindTarget() const
{
    return qMax<qint64>(0, originMs_ - rewindRate * rewind_.elapsed());
}

void VideoSurface::cancelGestures()
{
    hold_->stop();
    singleClick_->stop();
    lastTap_.invalidate();
    chapterTap_.invalidate();
    const auto previous = touch_;
    touch_ = TouchAction::Idle;
    if (previous != TouchAction::Idle && isFullscreen() && !hideControls_->isActive())
        hideControls_->start(controlsTimeoutMs);
    if (previous == TouchAction::Boost)
        emit speedBoostRequested(false);
    else if (previous == TouchAction::Drag || previous == TouchAction::Rewind)
        emit seekPreviewChanged(-1);
}

void VideoSurface::tap(int zone, Tap input)
{
    singleClick_->stop();
    chapterTap_.invalidate();
    const int window = repeating_ ? repeatTapMs : QApplication::doubleClickInterval();
    const bool touch = input == Tap::Touch;
    const bool repeat = lastTap_.isValid() && touch == lastTapWasTouch_ &&
                        lastTapZone_ == zone && lastTap_.elapsed() <= window;
    lastTapWasTouch_ = touch;
    const bool activate = input == Tap::DoubleClick || (repeat && (repeating_ || touch));
    lastTapZone_ = zone;
    repeating_ = activate && zone != 0 && seekable_;
    if (repeating_) {
        lastTap_.start();
        emit seekStepRequested(zone > 0);
    } else if (activate) {
        lastTap_.invalidate();
        if (zone == 0)
            toggleFullscreen();
    } else {
        if (touch)
            lastTap_.start();
        else
            lastTap_.invalidate();
        singleClick_->start(QApplication::doubleClickInterval());
    }
}

void VideoSurface::handleChapterTap(QTouchEvent *event, int width)
{
    const bool paired = touch_ == TouchAction::Chapter;
    if (!seekable_ || isPictureInPicture() || event->pointCount() > 2 ||
        (!paired && touch_ != TouchAction::Press && event->type() != QEvent::TouchBegin) ||
        !touchTime_.isValid() || touchTime_.elapsed() > chapterTapMs) {
        cancelGestures();
        return;
    }
    for (const auto &point : event->points()) {
        if ((paired && point.state() == QEventPoint::State::Pressed) ||
            QLineF(point.pressPosition(), point.position()).length() > chapterTapTravelPx) {
            cancelGestures();
            return;
        }
    }
    if (event->pointCount() == 2) {
        const auto &a = event->point(0);
        const auto &b = event->point(1);
        const auto span = QLineF(a.position(), b.position()).length();
        const auto startSpan = QLineF(a.pressPosition(), b.pressPosition()).length();
        if (qAbs(span - startSpan) > chapterTapTravelPx) {
            cancelGestures();
            return;
        }
        hold_->stop();
        singleClick_->stop();
        lastTap_.invalidate();
        touch_ = TouchAction::Chapter;
        chapterCenter_ = (a.position() + b.position()) / 2;
    }
    if (event->type() != QEvent::TouchEnd)
        return;
    touch_ = TouchAction::Idle;
    if (chapterTap_.isValid() && QLineF(lastChapterCenter_, chapterCenter_).length() <= chapterTapDistancePx) {
        chapterTap_.invalidate();
        emit chapterStepRequested(chapterCenter_.x() >= width / 2.0);
    } else {
        lastChapterCenter_ = chapterCenter_;
        chapterTap_.start();
    }
}

void VideoSurface::handleTouch(QTouchEvent *event, QSize area)
{
    if (event->type() == QEvent::TouchCancel || event->pointCount() == 0 || area.isEmpty()) {
        cancelGestures();
        return;
    }
    if (event->type() == QEvent::TouchBegin) {
        setPointerHovered(false);
        if (touch_ != TouchAction::Idle)
            cancelGestures();
        touchTime_.start();
        if (chapterTap_.isValid() && chapterTap_.elapsed() > chapterDoubleTapMs)
            chapterTap_.invalidate();
    }
    const int width = area.width();
    if (event->pointCount() != 1 || touch_ == TouchAction::Chapter) {
        handleChapterTap(event, width);
        return;
    }
    const auto point = event->point(0).position();
    if (event->type() == QEvent::TouchBegin) {
        singleClick_->stop();
        touch_ = TouchAction::Press;
        touchStart_ = point;
        touchHeight_ = area.height();
        showControls();
        touchZone_ = seekZone(point.x(), width);
        originMs_ = positionMs_;
        if (touchZone_ && canBoost_) {
            if (touchZone_ < 0)
                rewind_.start();
            hold_->start(holdDelayMs);
        }
        return;
    }
    if (touch_ == TouchAction::Idle)
        return;
    const auto shift = point - touchStart_;
    if (touch_ == TouchAction::Press && shift.manhattanLength() >= QApplication::startDragDistance()) {
        hold_->stop();
        lastTap_.invalidate();
        chapterTap_.invalidate();
        if (qAbs(shift.y()) > qAbs(shift.x())) {
            if (isFullscreen() && touchZone_ > 0) {
                touch_ = TouchAction::Volume;
                volumeOrigin_ = volumePercent_;
                adjustingVolume_ = false;
            } else if (mode_ == Mode::Embedded || (isFullscreen() && touchZone_ == 0)) {
                touch_ = TouchAction::Swipe;
            } else {
                touch_ = TouchAction::Idle;
            }
        } else if (seekable_) {
            touch_ = TouchAction::Drag;
            dragX_ = touchStart_.x();
            targetMs_ = originMs_;
        } else {
            touch_ = TouchAction::Idle;
        }
    }
    if (touch_ == TouchAction::Idle)
        return;
    if (touch_ == TouchAction::Volume) {
        const auto shiftPercent = -100.0 * shift.y() / touchHeight_;
        if (qAbs(shiftPercent) > volumeStep)
            adjustingVolume_ = true;
        const auto target = qBound(0.0, volumeOrigin_ + shiftPercent, 100.0);
        const auto change = target - volumePercent_;
        const int delta = target == 0 ? qFloor(change) : target == 100 ? qCeil(change) : qFloor(change + 0.5);
        if (adjustingVolume_ && delta != 0) {
            volumePercent_ = qBound(0.0, volumePercent_ + delta, 100.0);
            emit volumeRequested(delta);
        }
    }
    if (touch_ == TouchAction::Drag) {
        const auto scale = shift.y() <= -fineSeekLift ? fineSeekScale : 1.0;
        const auto delta = (point.x() - dragX_) / width * qMin(durationMs_, dragSpanMs) * scale;
        const auto previousMs = qRound64(targetMs_);
        targetMs_ = qBound(0.0, targetMs_ + delta, double(durationMs_));
        dragX_ = point.x();
        if (event->type() == QEvent::TouchUpdate && previousMs != qRound64(targetMs_))
            emit seekPreviewChanged(qRound64(targetMs_));
    }
    if (event->type() != QEvent::TouchEnd)
        return;
    hold_->stop();
    const auto previous = touch_;
    touch_ = TouchAction::Idle;
    showControls();
    if (previous == TouchAction::Swipe) {
        const bool fastUp = -shift.y() >= fastSwipePx &&
                            event->point(0).velocity().y() < -fastSwipePxPerSecond;
        if (isFullscreen() && shift.y() >= fullscreenSwipePx)
            exitDetached();
        else if (mode_ == Mode::Embedded && -shift.y() > qAbs(shift.x()) &&
                 (-shift.y() >= fullscreenSwipePx || fastUp))
            toggleFullscreen();
    } else if (previous == TouchAction::Volume) {
        return;
    } else if (previous == TouchAction::Press) {
        tap(touchZone_, Tap::Touch);
    } else if (previous == TouchAction::Boost) {
        emit speedBoostRequested(false);
    } else {
        const auto target = previous == TouchAction::Drag ? qRound64(targetMs_) : rewindTarget();
        emit seekPreviewChanged(-1);
        if (target != originMs_ && target != positionMs_)
            emit seekRequested(target - positionMs_);
    }
}

bool VideoSurface::eventFilter(QObject *object, QEvent *event)
{
    if (object == fullscreenControls_) {
        if (event->type() == QEvent::Leave && isFullscreen())
            showControls();
        return false;
    }
    const bool surface = object == canvas_ || object == container_ || object == this;
    switch (event->type()) {
    case QEvent::TouchBegin:
    case QEvent::TouchUpdate:
    case QEvent::TouchEnd:
    case QEvent::TouchCancel:
        if (surface) {
            event->accept();
            handleTouch(static_cast<QTouchEvent *>(event), object == this ? size() : container_->size());
            return true;
        }
        break;
    case QEvent::Resize:
        if (object == pip_ && hyprlandPip())
            updatePipMaximize();
        break;
    case QEvent::WindowStateChange:
        if (object == pip_)
            updatePipMaximize();
        break;
    case QEvent::WindowDeactivate:
        if (object == this && detached_)
            break;
        // Qt can hand focus from the native canvas back to its own active host on click.
        if (object == canvas_ && container_ && QGuiApplication::focusWindow() == container_->window()->windowHandle())
            break;
        [[fallthrough]];
    case QEvent::Hide:
        if (surface && event->type() == QEvent::Hide)
            setPointerHovered(false);
        if (surface || object == detached_)
            cancelGestures();
        break;
    case QEvent::Enter:
        if (surface) {
            setPointerHovered(true);
            showControls();
        }
        break;
    case QEvent::FocusIn:
        if (surface && static_cast<QFocusEvent *>(event)->reason() != Qt::ActiveWindowFocusReason)
            showControls();
        break;
    case QEvent::Leave:
        if (object == controls_)
            showControls();
        else if (surface && mode_ == Mode::Embedded) {
            setPointerHovered(false);
            emit controlsLeft();
        }
        break;
    case QEvent::Close:
        if (object == detached_) {
            event->ignore();
            exitDetached();
            return true;
        }
        break;
    case QEvent::MouseMove:
        if (surface && static_cast<QMouseEvent *>(event)->source() == Qt::MouseEventNotSynthesized)
            setPointerHovered(true);
        if (surface || object == detached_)
            showControls();
        break;
    case QEvent::MouseButtonDblClick:
    case QEvent::MouseButtonPress:
        if (surface && static_cast<QMouseEvent *>(event)->button() == Qt::LeftButton) {
            const auto *mouse = static_cast<QMouseEvent *>(event);
            if (event->type() == QEvent::MouseButtonPress &&
                mouse->flags().testFlag(Qt::MouseEventCreatedDoubleClick))
                return true;
            if (touch_ != TouchAction::Idle)
                cancelGestures();
            if (container_)
                container_->setFocus(Qt::MouseFocusReason);
            showControls();
            const int zone = seekZone(mouse->position().x(), object == this ? width() : container_->width());
            tap(zone, event->type() == QEvent::MouseButtonDblClick ? Tap::DoubleClick : Tap::Click);
            return true;
        }
        break;
    case QEvent::Wheel: {
        auto *wheel = static_cast<QWheelEvent *>(event);
        if (mode_ == Mode::Embedded && scrollWatchPage(this, wheel))
            return true;
        wheelRemainder_ += wheel->angleDelta().y();
        const int steps = wheelRemainder_ / wheelStep;
        wheelRemainder_ %= wheelStep;
        if (steps != 0) {
            showControls();
            emit volumeRequested(steps * volumeStep);
        }
        return true;
    }
    case QEvent::KeyPress: {
        auto *key = static_cast<QKeyEvent *>(event);
        if (key->modifiers() == (Qt::ControlModifier | Qt::ShiftModifier) &&
            key->key() == Qt::Key_P && mode_ != Mode::Embedded) {
            if (!key->isAutoRepeat())
                togglePictureInPicture();
            return true;
        }
        if (key->modifiers() != Qt::NoModifier)
            break;
        switch (key->key()) {
        case Qt::Key_Space:
        case Qt::Key_K:
            showControls();
            if (!key->isAutoRepeat())
                emit clicked();
            return true;
        case Qt::Key_Escape:
            if (mode_ == Mode::Embedded)
                break;
            exitDetached();
            return true;
        case Qt::Key_F11:
            if (mode_ == Mode::Embedded)
                break;
            [[fallthrough]];
        case Qt::Key_F:
            if (!key->isAutoRepeat())
                toggleFullscreen();
            return true;
        case Qt::Key_Left:
        case Qt::Key_Right:
        case Qt::Key_J:
        case Qt::Key_L:
            if (seekable_) {
                showControls();
                emit seekStepRequested(key->key() == Qt::Key_Right || key->key() == Qt::Key_L);
            }
            return true;
        case Qt::Key_Up:
        case Qt::Key_Down:
            showControls();
            emit volumeRequested(key->key() == Qt::Key_Up ? volumeStep : -volumeStep);
            return true;
        }
        break;
    }
    default:
        break;
    }
    return QWidget::eventFilter(object, event);
}

}
