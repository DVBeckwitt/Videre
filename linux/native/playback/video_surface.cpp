#include "video_surface.h"
#include "render_backend.h"
#include "transport_button.h"

#include <QApplication>
#include <QBackingStore>
#include <QBoxLayout>
#include <QKeyEvent>
#include <QOffscreenSurface>
#include <QOpenGLContext>
#include <QOpenGLFunctions>
#include <QPainter>
#include <QPushButton>
#include <QScreen>
#include <QStyleHints>
#include <QTimer>
#include <QTouchEvent>
#include <QWindow>

#include <mpv/client.h>
#include <mpv/render_gl.h>

#include <atomic>
#include <memory>

namespace videre {

namespace {
constexpr qint64 seekStepMs = 10000;
constexpr int volumeStep = 5;
constexpr int wheelStep = 120;
constexpr int controlsTimeoutMs = 2500;
constexpr int holdDelayMs = 200;
constexpr int repeatTapMs = 800;
constexpr qint64 dragSpanMs = 90000;
constexpr qreal fineSeekLift = 56;
constexpr qreal fineSeekScale = 0.25;
constexpr int rewindRate = 2;

class DetachedWindow final : public QWidget {
public:
    using QWidget::QWidget;

protected:
    void paintEvent(QPaintEvent *event) override
    {
        QWidget::paintEvent(event);
        const int edge = layout()->contentsMargins().bottom();
        if (edge)
            QPainter(this).fillRect(0, height() - edge, width(), edge, Qt::black);
    }
};

void *resolveGl(void *context, const char *name)
{
    return reinterpret_cast<void *>(static_cast<QOpenGLContext *>(context)->getProcAddress(name));
}
}

class VideoCanvas final : public QWindow {
public:
    explicit VideoCanvas(VideoSurface *owner) : owner_(owner)
    {
        setObjectName(QStringLiteral("videoCanvas"));
    }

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

    int attach(mpv_handle *player)
    {
        if (!attachGl(player)) {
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

protected:
    void exposeEvent(QExposeEvent *) override
    {
        if (isExposed())
            render(true);
    }

    void resizeEvent(QResizeEvent *) override
    {
        if (isExposed())
            render(true);
    }

private:
    bool attachGl(mpv_handle *player)
    {
        const auto platform = QGuiApplication::platformName();
        if (platform != QStringLiteral("xcb") && !platform.startsWith(QStringLiteral("wayland")))
            return false;
        if (render::softwareRequested(qgetenv("LIBGL_ALWAYS_SOFTWARE")))
            return false;
        gl_ = std::make_unique<QOpenGLContext>();
        auto format = gl_->format();
        format.setSwapInterval(0);
        gl_->setFormat(format);
        if (!gl_->create())
            return false;
        offscreen_.setFormat(gl_->format());
        offscreen_.create();
        if (!offscreen_.isValid() || !gl_->makeCurrent(&offscreen_))
            return false;

        const auto *name = gl_->functions()->glGetString(GL_RENDERER);
        if (name && render::softwareRenderer(reinterpret_cast<const char *>(name))) {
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

    void render(bool redraw)
    {
        const bool visible = isExposed() && !size().isEmpty();
        if (gl_ && !gl_->makeCurrent(visible ? static_cast<QSurface *>(this) : &offscreen_)) {
            fail(VideoSurface::tr("Could not activate the video display."));
            return;
        }
        const auto updates = mpv_render_context_update(renderer_);
        int result = 0;
        if (redraw || (updates & MPV_RENDER_UPDATE_FRAME)) {
            int block = 0;
            if (!visible) {
                int skip = 1;
                mpv_render_param params[] = {{MPV_RENDER_PARAM_SKIP_RENDERING, &skip},
                                             {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {}};
                result = mpv_render_context_render(renderer_, params);
            } else {
                const QSize pixels = size() * devicePixelRatio();
                if (gl_) {
                    mpv_opengl_fbo fbo{int(gl_->defaultFramebufferObject()), pixels.width(), pixels.height(), 0};
                    int flip = 1;
                    mpv_render_param params[] = {{MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
                                                 {MPV_RENDER_PARAM_FLIP_Y, &flip},
                                                 {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {}};
                    result = mpv_render_context_render(renderer_, params);
                    if (result >= 0)
                        gl_->swapBuffers(this);
                } else {
                    result = renderRaster(pixels, block);
                }
            }
        }
        if (gl_)
            gl_->doneCurrent();
        if (result < 0)
            fail(QString::fromUtf8(mpv_error_string(result)));
    }

    int renderRaster(QSize pixels, int block)
    {
        if (image_.size() != pixels) {
            image_ = QImage(pixels, QImage::Format_RGB32);
            if (image_.isNull())
                return MPV_ERROR_NOMEM;
        }
        int dimensions[] = {pixels.width(), pixels.height()};
        const char *format = Q_BYTE_ORDER == Q_LITTLE_ENDIAN ? "bgr0" : "0rgb";
        size_t stride = image_.bytesPerLine();
        mpv_render_param params[] = {{MPV_RENDER_PARAM_SW_SIZE, dimensions},
                                     {MPV_RENDER_PARAM_SW_FORMAT, const_cast<char *>(format)},
                                     {MPV_RENDER_PARAM_SW_STRIDE, &stride},
                                     {MPV_RENDER_PARAM_SW_POINTER, image_.bits()},
                                     {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {}};
        const int result = mpv_render_context_render(renderer_, params);
        if (result < 0)
            return result;
        if (requestedFormat().hasAlpha()) {
            // libmpv leaves the unused byte of bgr0 and 0rgb unspecified.
            auto *data = reinterpret_cast<QRgb *>(image_.bits());
            const auto count = image_.sizeInBytes() / sizeof(QRgb);
            for (size_t i = 0; i < count; ++i)
                data[i] |= 0xff000000u;
        }
        const QRect bounds{QPoint(), size()};
        backing_->resize(size());
        backing_->beginPaint(bounds);
        QPainter painter(backing_->paintDevice());
        painter.drawImage(bounds, image_);
        painter.end();
        backing_->endPaint();
        backing_->flush(bounds);
        return 0;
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
};

VideoSurface::VideoSurface(QWidget *parent)
    : QWidget(parent), hold_(new QTimer(this)), singleClick_(new QTimer(this)),
      hideControls_(new QTimer(this))
{
    setObjectName(QStringLiteral("videoSurface"));
    setAttribute(Qt::WA_AcceptTouchEvents);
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
    connect(singleClick_, &QTimer::timeout, this, &VideoSurface::clicked);
    connect(qApp, &QApplication::focusChanged, this, [this](QWidget *before, QWidget *) {
        if (isFullscreen() && activeControls() && activeControls()->isAncestorOf(before))
            showControls();
    });
    hideControls_->setSingleShot(true);
    connect(hideControls_, &QTimer::timeout, this, [this] {
        auto *controls = activeControls();
        if (isFullscreen() && controls && touch_ == TouchAction::Idle && !controls->underMouse() &&
            !controls->isAncestorOf(QApplication::focusWidget())) {
            controls->hide();
            if (canvas_)
                canvas_->setCursor(Qt::BlankCursor);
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
    if (fullscreenControls_)
        fullscreenControls_->removeEventFilter(this);
    fullscreenControls_ = controls;
    if (controls)
        controls->installEventFilter(this);
}

QWidget *VideoSurface::activeControls() const
{
    return controlsIndex_ >= 0 ? fullscreenControls_.data() : controls_;
}

void VideoSurface::restoreControls()
{
    if (controlsIndex_ < 0)
        return;
    if (controlsHome_ && fullscreenControls_) {
        controlsHome_->insertWidget(controlsIndex_, fullscreenControls_);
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
    delete container_;
    container_ = nullptr;
    canvas_ = nullptr;
    player_ = nullptr;
    if (!player) {
        exitDetached();
        return true;
    }
    auto canvas = std::make_unique<VideoCanvas>(this);
    const int result = canvas->attach(player);
    if (result < 0) {
        exitDetached();
        emit renderingFailed(QString::fromUtf8(mpv_error_string(result)));
        return false;
    }
    player_ = player;
    canvas_ = canvas.release();
    canvas_->installEventFilter(this);
    container_ = QWidget::createWindowContainer(canvas_, this);
    container_->setFocusPolicy(Qt::StrongFocus);
    container_->setAttribute(Qt::WA_AcceptTouchEvents);
    container_->installEventFilter(this);
    if (mode_ == Mode::Embedded)
        layout()->addWidget(container_);
    else
        static_cast<QVBoxLayout *>(detached_->layout())->insertWidget(0, container_, 1);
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

void VideoSurface::createDetachedWindow()
{
    auto *&window = isFullscreen() ? fullscreen_ : pip_;
    if (window) {
        detached_ = window;
        return;
    }
    const auto flags = isFullscreen() ? Qt::Window : Qt::Window | Qt::WindowStaysOnTopHint;
    detached_ = window = new DetachedWindow(this, flags);
    detached_->setWindowTitle(tr("Videre"));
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
    row->addStretch();
    addButton(tr("Back 10 seconds"), TransportButton::Rewind, [this] { emit seekRequested(-seekStepMs); });
    play_ = addButton(tr("Play"), TransportButton::Play, &VideoSurface::clicked);
    play_->setObjectName(QStringLiteral("detachedPlay"));
    play_->setEmphasized(true);
    setPlaying(playing_);
    addButton(tr("Forward 10 seconds"), TransportButton::Forward, [this] { emit seekRequested(seekStepMs); });
    row->addStretch();
    addButton(tr("Return to player"), TransportButton::Collapse, &VideoSurface::exitDetached);
}

void VideoSurface::showControls()
{
    auto *controls = activeControls();
    if (!isFullscreen() || !controls)
        return;
    controls->show();
    if (canvas_)
        canvas_->unsetCursor();
    hideControls_->start(controlsTimeoutMs);
}

void VideoSurface::setMode(Mode mode)
{
    if (mode_ == mode || (!container_ && mode != Mode::Embedded))
        return;
    cancelGestures();
    hideControls_->stop();
    if (canvas_)
        canvas_->unsetCursor();
    auto *previous = detached_;
    if (previous)
        previous->setObjectName(QString());
    mode_ = mode;
    restoreControls();
    if (mode == Mode::Embedded) {
        detached_ = nullptr;
        restore_->hide();
        if (container_) {
            layout()->addWidget(container_);
            container_->show();
            container_->setFocus();
        }
    } else {
        createDetachedWindow();
        restore_->show();
        detached_->setObjectName(QStringLiteral("detachedVideo"));
        detached_->setScreen(screen());
        // X11 needs the destination window to exist before moving its native video child.
        detached_->winId();
        auto *layout = static_cast<QVBoxLayout *>(detached_->layout());
        layout->insertWidget(0, container_, 1);
        if (isFullscreen() && fullscreenControls_ && fullscreenControls_->parentWidget()) {
            auto *home = qobject_cast<QBoxLayout *>(fullscreenControls_->parentWidget()->layout());
            if (home && home->indexOf(fullscreenControls_) >= 0) {
                controlsHome_ = home;
                controlsIndex_ = home->indexOf(fullscreenControls_);
            }
        }
        auto *controls = activeControls();
        if (controls != controls_)
            controls_->hide();
        if (layout->indexOf(controls) < 0)
            layout->addWidget(controls);
        container_->show();
        controls->show();
        if (isFullscreen()) {
            detached_->setGeometry(screen()->geometry());
            detached_->showFullScreen();
            showControls();
        } else {
            const QRect desktop = screen()->availableGeometry().intersected(screen()->geometry());
            const QSize size = QSize(400, 225 + controls_->sizeHint().height()).boundedTo(desktop.size());
            QRect pip(QPoint(), size);
            pip.moveBottomRight(desktop.bottomRight());
            detached_->setGeometry(pip);
            detached_->show();
        }
        container_->setFocus();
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
    const auto previous = touch_;
    touch_ = TouchAction::Idle;
    if (previous != TouchAction::Idle && isFullscreen() && !hideControls_->isActive())
        hideControls_->start(controlsTimeoutMs);
    if (previous == TouchAction::Boost)
        emit speedBoostRequested(false);
    else if (previous == TouchAction::Drag || previous == TouchAction::Rewind)
        emit seekPreviewChanged(-1);
}

void VideoSurface::tap(int zone)
{
    const int window = repeating_ ? repeatTapMs : QApplication::doubleClickInterval();
    const bool repeat = lastTap_.isValid() && lastTap_.elapsed() <= window && lastTapZone_ == zone;
    const bool continuing = repeat && repeating_;
    lastTapZone_ = zone;
    repeating_ = repeat && zone != 0 && seekable_;
    if (repeat && zone == 0) {
        lastTap_.invalidate();
        emit clicked();
        return;
    }
    lastTap_.start();
    if (!repeating_)
        return;
    auto base = positionMs_;
    if (continuing)
        base = zone > 0 ? qMax(base, repeatTargetMs_) : qMin(base, repeatTargetMs_);
    repeatTargetMs_ = qBound<qint64>(0, base + zone * seekStepMs, durationMs_);
    if (repeatTargetMs_ != base)
        emit seekRequested(repeatTargetMs_ - positionMs_);
}

void VideoSurface::handleTouch(QTouchEvent *event, int width)
{
    if (event->type() == QEvent::TouchCancel || event->pointCount() != 1 || width <= 0) {
        cancelGestures();
        return;
    }
    const auto point = event->point(0).position();
    if (event->type() == QEvent::TouchBegin) {
        if (touch_ != TouchAction::Idle)
            cancelGestures();
        singleClick_->stop();
        showControls();
        touch_ = TouchAction::Press;
        touchStart_ = point;
        touchZone_ = point.x() < width / 3.0 ? -1 : point.x() > width * 2.0 / 3.0 ? 1 : 0;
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
        if (!seekable_ || qAbs(shift.x()) <= qAbs(shift.y())) {
            touch_ = TouchAction::Idle;
            showControls();
            return;
        }
        touch_ = TouchAction::Drag;
        dragX_ = touchStart_.x();
        targetMs_ = originMs_;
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
    if (previous == TouchAction::Press) {
        tap(touchZone_);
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
            handleTouch(static_cast<QTouchEvent *>(event), object == this ? width() : container_->width());
            return true;
        }
        break;
    case QEvent::Hide:
    case QEvent::WindowDeactivate:
        if (surface || object == detached_)
            cancelGestures();
        break;
    case QEvent::Leave:
        if (object == controls_)
            showControls();
        break;
    case QEvent::Close:
        if (object == detached_) {
            event->ignore();
            exitDetached();
            return true;
        }
        break;
    case QEvent::MouseMove:
        showControls();
        break;
    case QEvent::MouseButtonDblClick:
    case QEvent::MouseButtonPress:
        if (surface && static_cast<QMouseEvent *>(event)->button() == Qt::LeftButton) {
            cancelGestures();
            if (event->type() == QEvent::MouseButtonDblClick) {
                toggleFullscreen();
            } else {
                if (container_)
                    container_->setFocus(Qt::MouseFocusReason);
                showControls();
                singleClick_->start(QApplication::doubleClickInterval());
            }
            return true;
        }
        break;
    case QEvent::Wheel: {
        const auto *wheel = static_cast<QWheelEvent *>(event);
        wheelRemainder_ += wheel->angleDelta().y();
        const int steps = wheelRemainder_ / wheelStep;
        wheelRemainder_ %= wheelStep;
        if (steps != 0)
            emit volumeRequested(steps * volumeStep);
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
            emit seekRequested(key->key() == Qt::Key_Left ? -seekStepMs : seekStepMs);
            return true;
        case Qt::Key_Up:
        case Qt::Key_Down:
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
