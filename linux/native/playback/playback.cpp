#include "core/modules.h"
#include "core/sources.h"
#include "captions.h"
#include "core/seek_step.h"
#include "crossfade.h"
#include "engine.h"
#include "paired_video.h"
#include "performance.h"
#include "prefetch.h"
#include "queue.h"
#include "sleep_dialog.h"
#include "sleep_timer.h"
#include "sound_panel.h"
#include "sponsor_dialog.h"
#include "sponsor_notice.h"
#include "transport.h"
#include "transport_button.h"
#include "video_surface.h"
#include "video_menu.h"

#include <QAbstractButton>
#include <QApplication>
#include <QBoxLayout>
#include <QChildEvent>
#include <QFileDialog>
#include <QFileInfo>
#include <QFocusEvent>
#include <QGraphicsOpacityEffect>
#include <QGridLayout>
#include <QJsonArray>
#include <QLabel>
#include <QLocale>
#include <QMenu>
#include <QPainter>
#include <QPainterPath>
#include <QPointer>
#include <QPropertyAnimation>
#include <QPushButton>
#include <QRegularExpression>
#include <QScopedValueRollback>
#include <QStackedWidget>
#include <QStyle>
#include <QStyleHints>
#include <QTextDocument>
#include <QTimeLine>
#include <QTimer>
#if QT_VERSION >= QT_VERSION_CHECK(6, 12, 0)
#include <QAccessibilityHints>
#endif
#include <algorithm>

#include <cmath>
#include <memory>
#include <optional>
#include <utility>

namespace videre {
namespace {

bool approvedMedia(const Source &source) {
    if (!source.lease)
        return source.url.isLocalFile() && source.audioUrl.isEmpty() && source.formats.isEmpty() &&
               source.subtitles.isEmpty() && source.headers.isEmpty();
    const auto relay = [&source](const QUrl &url) {
        static const QRegularExpression path(QStringLiteral(R"(^/[a-zA-Z0-9_-]+(?:\.(?:m3u8|vtt))?$)"));
        return url.scheme() == "http" && url.host() == "127.0.0.1" && url.port() > 0 &&
               url.port() == source.url.port() && !url.authority().contains('@') && !url.hasQuery() &&
               !url.hasFragment() && path.match(url.path(QUrl::FullyEncoded)).hasMatch();
    };
    const auto approved = [&relay](const Stream &format) {
        return relay(format.url) && format.headers.isEmpty();
    };
    return source.headers.isEmpty() && relay(source.url) &&
           (source.audioUrl.isEmpty() || relay(source.audioUrl)) &&
           std::all_of(source.formats.cbegin(), source.formats.cend(), approved) &&
           std::all_of(source.subtitles.cbegin(), source.subtitles.cend(), approved);
}

class Artwork final : public QWidget {
public:
    explicit Artwork(QWidget *parent) : QWidget(parent) {
        setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Ignored);
    }

    void setImage(const QImage &image) {
        cover_ = image;
        scaled_ = {};
        update();
    }

protected:
    void paintEvent(QPaintEvent *) override {
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        const int side = qMin(width(), height()) * 0.86;
        if (side < 1)
            return;
        const QPoint origin((width() - side) / 2, (height() - side) / 2);
        const QRect card(origin, QSize(side, side));
        auto accent = palette().highlight().color();
        QRadialGradient ambient(rect().center(), qMax(width(), height()) * .6);
        accent.setAlpha(82);
        ambient.setColorAt(0, accent);
        accent.setAlpha(0);
        ambient.setColorAt(1, accent);
        painter.fillRect(rect(), ambient);
        QPainterPath path;
        const int radius = qMin(side / 12, 18);
        path.addRoundedRect(card, radius, radius);
        painter.setClipPath(path);
        if (!cover_.isNull()) {
            const int pixels = qRound(side * devicePixelRatioF());
            if (scaled_.width() != pixels) {
                const int crop = qMin(cover_.width(), cover_.height());
                auto square =
                    cover_.copy((cover_.width() - crop) / 2, (cover_.height() - crop) / 2, crop, crop);
                scaled_ = square.scaled(pixels, pixels, Qt::KeepAspectRatio, Qt::SmoothTransformation);
            }
            painter.drawImage(card, scaled_);
            return;
        }
        QLinearGradient field(card.topLeft(), card.bottomRight());
        field.setColorAt(0, palette().highlight().color());
        field.setColorAt(1, palette().alternateBase().color());
        painter.fillRect(card, field);
        painter.translate(card.center());
        painter.scale(side / 100., side / 100.);
        painter.setBrush(QColor(20, 16, 31, 215));
        painter.setPen(Qt::NoPen);
        painter.drawEllipse(QPointF(), 39., 39.);
        painter.setPen(QPen(QColor(255, 255, 255, 44), .45));
        painter.setBrush(Qt::NoBrush);
        for (double r = 19; r < 38; r += 3)
            painter.drawEllipse(QPointF(), r, r);
        painter.setBrush(palette().highlight());
        painter.drawEllipse(QPointF(), 15., 15.);
        painter.setBrush(palette().highlightedText());
        painter.drawEllipse(QPointF(), 2.5, 2.5);
    }

private:
    QImage cover_;
    QImage scaled_;
};

class VideoLoading final : public QAbstractButton {
public:
    VideoLoading(Store &store, QWidget *parent) : QAbstractButton(parent), store_(store) {
        setObjectName("videoLoading");
        setAccessibleName(tr("Stop loading"));
        setToolTip(accessibleName());
        setCursor(Qt::PointingHandCursor);
        setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Expanding);
        rotation_.setFrameRange(0, 360);
        rotation_.setLoopCount(0);
        rotation_.setEasingCurve(QEasingCurve::Linear);
        rotation_.setUpdateInterval(1000 / 30);
        connect(&rotation_, &QTimeLine::frameChanged, this, [this] {
            update(ring().adjusted(-3, -3, 3, 3));
        });
        connect(&store_, &Store::settingChanged, this, [this](const QString &key) {
            if (key == "reduceMotion")
                updateMotion();
        });
#if QT_VERSION >= QT_VERSION_CHECK(6, 12, 0)
        connect(qApp->styleHints()->accessibility(), &QAccessibilityHints::motionPreferenceChanged,
                this, &VideoLoading::updateMotion);
#endif
    }

private:
    void showEvent(QShowEvent *) override { updateMotion(); }
    void hideEvent(QHideEvent *) override { rotation_.stop(); }

    void updateMotion() {
        bool animate = isVisible() && !store_.setting("reduceMotion", false).toBool();
#if QT_VERSION >= QT_VERSION_CHECK(6, 12, 0)
        if (qApp->styleHints()->accessibility()->motionPreference() == Qt::MotionPreference::ReducedMotion)
            animate = false;
#endif
        if (!animate)
            rotation_.stop();
        else if (rotation_.state() != QTimeLine::Running)
            rotation_.start();
    }

    QRect ring() const {
        constexpr int diameter = 36;
        return {(width() - diameter) / 2, (height() - diameter) / 2, diameter, diameter};
    }

    void paintEvent(QPaintEvent *) override {
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        painter.setBrush(Qt::black);
        painter.setPen(Qt::NoPen);
        painter.drawRoundedRect(rect(), 13, 13);
        painter.setBrush(Qt::NoBrush);
        const auto accent = palette().highlight().color();
        auto track = accent;
        track.setAlphaF(.2);
        painter.setPen(QPen(track, 3));
        painter.drawEllipse(ring());
        painter.setPen(QPen(accent, 3, Qt::SolidLine, Qt::RoundCap));
        painter.drawArc(ring(), (90 - rotation_.currentFrame()) * 16, -105 * 16);
        if (hasFocus()) {
            painter.setPen(QPen(accent, 1));
            painter.drawRoundedRect(rect().adjusted(2, 2, -2, -2), 6, 6);
        }
    }

    Store &store_;
    QTimeLine rotation_{1000, this};
};

class VideoControlsEffect final : public QGraphicsOpacityEffect {
public:
    VideoControlsEffect(VideoSurface *video, QWidget *transport) : video_(video), transport_(transport) {}

protected:
    void draw(QPainter *painter) override {
        if (!video_ || qFuzzyIsNull(opacity()))
            return;
        if (video_->isFullscreen() || video_->isAncestorOf(transport_)) {
            video_->setControlsOverlay(sourcePixmap(Qt::LogicalCoordinates, nullptr, NoPad), opacity());
            return;
        }
        QGraphicsOpacityEffect::draw(painter);
    }

private:
    QPointer<VideoSurface> video_;
    QWidget *transport_;
};

class VideoControlsReveal final : public QObject {
public:
    VideoControlsReveal(VideoSurface *video, PlaybackTransport *transport)
        : QObject(transport), frame_(transport->parentWidget()), video_(video), transport_(transport) {
        frame_->installEventFilter(this);
        for (auto *widget : transport_->findChildren<QWidget *>())
            if (!widget->isWindow())
                widget->installEventFilter(this);
        transport_->installEventFilter(this);
        idle_.setSingleShot(true);
        idle_.setInterval(2500);
        fade_.setPropertyName("opacity");
        fade_.setEasingCurve(QEasingCurve::OutQuad);
        connect(&idle_, &QTimer::timeout, this, &VideoControlsReveal::refresh);
        connect(video, &VideoSurface::pointerHovered, this, [this](bool hovered) {
            hovered_ = hovered;
            if (hovered)
                idle_.stop();
            QMetaObject::invokeMethod(this, &VideoControlsReveal::refresh, Qt::QueuedConnection);
        });
        connect(video, &VideoSurface::controlsRequested, this, &VideoControlsReveal::reveal);
        connect(video, &VideoSurface::controlsLeft, this, [this] {
            idle_.stop();
            QMetaObject::invokeMethod(this, &VideoControlsReveal::refresh, Qt::QueuedConnection);
        });
        connect(video, &VideoSurface::seekPreviewChanged, this, [this](qint64 position) {
            seeking_ = position >= 0;
            refresh();
        });
        connect(qApp, &QApplication::focusChanged, this, &VideoControlsReveal::refresh);
    }

    void setEnabled(bool enabled) {
        if (enabled == bool(effect_)) {
            if (enabled)
                refresh();
            return;
        }
        frame_->update();
        if (!enabled) {
            idle_.stop();
            fade_.stop();
            fade_.setTargetObject(nullptr);
            effect_ = nullptr;
            transport_->setGraphicsEffect(nullptr);
            transport_->setTimelineUpdatesEnabled(true);
            transport_->setAttribute(Qt::WA_TransparentForMouseEvents, false);
            video_->setControlsOverlay({}, 0);
            seeking_ = false;
            pressed_ = nullptr;
            pointerFocus_ = false;
            return;
        }
        effect_ = new VideoControlsEffect(video_, transport_);
        transport_->setGraphicsEffect(effect_);
        fade_.setTargetObject(effect_);
        connect(effect_, &QGraphicsOpacityEffect::opacityChanged, this, [this](qreal opacity) {
            const bool hidden = qFuzzyIsNull(opacity);
            transport_->setTimelineUpdatesEnabled(!hidden);
            transport_->setAttribute(Qt::WA_TransparentForMouseEvents, hidden);
            if (hidden && video_)
                video_->setControlsOverlay({}, 0);
        });
        effect_->setOpacity(0);
        refresh();
    }

private:
    void reveal() {
        if (!effect_ || !video_ || !transport_->isVisible())
            return;
        if (!hovered_)
            idle_.start();
        refresh();
    }

    bool eventFilter(QObject *object, QEvent *event) override {
        if (object != frame_ && event->type() == QEvent::ChildPolished) {
            auto *widget = qobject_cast<QWidget *>(static_cast<QChildEvent *>(event)->child());
            if (widget && !widget->isWindow())
                widget->installEventFilter(this);
        }
        if (!effect_)
            return false;
        if (object == frame_) {
            if (event->type() == QEvent::Paint) {
                QPainter painter(frame_);
                painter.setRenderHint(QPainter::Antialiasing);
                painter.setBrush(Qt::black);
                painter.setPen(Qt::NoPen);
                painter.drawRoundedRect(frame_->rect(), 13, 13);
                return true;
            }
            if (event->type() == QEvent::Enter || event->type() == QEvent::Leave)
                refresh();
        } else if (object == transport_) {
            switch (event->type()) {
            case QEvent::Paint: {
                QLinearGradient shade(0, 0, 0, transport_->height());
                shade.setColorAt(0, Qt::transparent);
                shade.setColorAt(1, QColor(0, 0, 0, 94));
                QPainter(transport_).fillRect(transport_->rect(), shade);
                break;
            }
            case QEvent::Hide:
                pressed_ = nullptr;
                idle_.stop();
                fade_.stop();
                effect_->setOpacity(0);
                break;
            case QEvent::Show:
            case QEvent::Enter:
            case QEvent::Leave:
                refresh();
                break;
            default:
                break;
            }
        } else if (event->type() == QEvent::Hide && qobject_cast<QMenu *>(object)) {
            QMetaObject::invokeMethod(this, &VideoControlsReveal::refresh, Qt::QueuedConnection);
        } else {
            switch (event->type()) {
            case QEvent::FocusIn: {
                const auto reason = static_cast<QFocusEvent *>(event)->reason();
                if (reason != Qt::PopupFocusReason && reason != Qt::ActiveWindowFocusReason)
                    pointerFocus_ = reason == Qt::MouseFocusReason;
                break;
            }
            case QEvent::KeyPress:
                pointerFocus_ = false;
                refresh();
                break;
            case QEvent::MouseButtonPress:
            case QEvent::TabletPress:
            case QEvent::TouchBegin:
                pointerFocus_ = true;
                pressed_ = object;
                refresh();
                break;
            case QEvent::MouseButtonRelease:
            case QEvent::TabletRelease:
            case QEvent::TouchEnd:
            case QEvent::TouchCancel:
            case QEvent::UngrabMouse:
            case QEvent::WindowDeactivate:
            case QEvent::Hide:
                if (object == pressed_) {
                    pressed_ = nullptr;
                    QMetaObject::invokeMethod(this, &VideoControlsReveal::refresh, Qt::QueuedConnection);
                }
                break;
            default:
                break;
            }
        }
        return false;
    }

    bool menuOpen() {
        if (video_->property("videoSettingsOpen").toBool())
            return true;
        if (!QApplication::activePopupWidget())
            return false;
        for (auto *menu : transport_->findChildren<QMenu *>()) {
            if (menu->isVisible()) {
                menu->installEventFilter(this);
                return true;
            }
        }
        return false;
    }

    void refresh() {
        if (!effect_ || !video_ || !transport_->isVisible())
            return;
        const bool keyboardFocus = !pointerFocus_ && transport_->isAncestorOf(QApplication::focusWidget());
        const bool overPicture = hovered_ || (!video_->isVisible() && frame_->underMouse());
        const bool visible = video_->isFullscreen() || idle_.isActive() || seeking_ || pressed_ || overPicture ||
                             transport_->underMouse() || keyboardFocus || menuOpen();
        const qreal target = visible ? 1.0 : 0.0;
        if (fade_.state() == QAbstractAnimation::Running && fade_.endValue().toReal() == target)
            return;
        fade_.stop();
        if (effect_->opacity() == target)
            return;
        bool reduced = qApp->property("reduceMotion").toBool();
#if QT_VERSION >= QT_VERSION_CHECK(6, 12, 0)
        reduced |= qApp->styleHints()->accessibility()->motionPreference() == Qt::MotionPreference::ReducedMotion;
#endif
        constexpr int maxFadeMs = 160;
        const int duration = qBound(0, transport_->style()->styleHint(QStyle::SH_Widget_Animation_Duration),
                                    maxFadeMs);
        if (reduced || !duration) {
            effect_->setOpacity(target);
            return;
        }
        fade_.setDuration(duration);
        fade_.setStartValue(effect_->opacity());
        fade_.setEndValue(target);
        fade_.start();
    }

    QWidget *frame_;
    QPointer<VideoSurface> video_;
    PlaybackTransport *transport_;
    QGraphicsOpacityEffect *effect_ = nullptr;
    QPropertyAnimation fade_;
    QTimer idle_;
    QPointer<QObject> pressed_;
    bool pointerFocus_ = false;
    bool hovered_ = false;
    bool seeking_ = false;
};

class PlaybackPage final : public QWidget {
public:
    PlaybackPage(App &app, PlaybackTransport &bar, bool headless) : app_(app), headless_(headless) {
        setObjectName("playerPage");
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(14, 8, 14, 10);
        auto *heading = new QHBoxLayout;
        back_ = new TransportButton(TransportButton::Collapse, tr("Back"), this);
        back_->setObjectName("collapsePlayer");
        back_->hide();
        heading->addWidget(back_);
        mode_ = new QLabel(tr("Now playing"), this);
        mode_->setObjectName("playerMode");
        heading->addWidget(mode_);
        heading->addStretch();
        status_ = new QLabel(this);
        status_->setTextFormat(Qt::PlainText);
        status_->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        status_->setAlignment(Qt::AlignRight | Qt::AlignVCenter);
        heading->addWidget(status_, 1);
        timer_ = new TransportButton(TransportButton::Clock, tr("Sleep timer"), this);
        timer_->setObjectName("sleepTimer");
        heading->addWidget(timer_);
        layout->addLayout(heading);
        frame_ = new QWidget(this);
        frame_->setObjectName("videoBox");
        auto *frameLayout = new QGridLayout(frame_);
        frameLayout->setContentsMargins(0, 0, 0, 0);
        layout->addWidget(frame_, 1);
        stage_ = new QStackedWidget(frame_);
        stage_->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Expanding);
        stage_->setMinimumHeight(60);
        artwork_ = new Artwork(stage_);
        loading_ = new VideoLoading(app.store(), stage_);
        connect(loading_, &QAbstractButton::clicked, this, [this] {
            if (app_.state().status == PlaybackStatus::Loading)
                app_.stop();
        });
        video_ = new VideoSurface(stage_);
        stage_->addWidget(artwork_);
        stage_->addWidget(loading_);
        stage_->addWidget(video_);
        paired_ = new PairedVideo(app_, stage_);
        stage_->addWidget(paired_);
        connect(paired_, &PairedVideo::showingChanged, this, &PlaybackPage::updateStage);
        frameLayout->addWidget(stage_, 0, 0);
        frameLayout->setRowStretch(0, 1);
        metadata_ = new QHBoxLayout;
        metadataLabels_ = new QWidget(frame_);
        auto *labels = new QVBoxLayout(metadataLabels_);
        labels->setContentsMargins(0, 0, 0, 0);
        labels->setSpacing(2);
        title_ = new QLabel(this);
        author_ = new QLabel(this);
        for (auto *label : {title_, author_}) {
            label->setTextFormat(Qt::PlainText);
            label->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
            label->setTextInteractionFlags(Qt::TextSelectableByMouse);
            labels->addWidget(label);
        }
        auto font = title_->font();
        font.setPixelSize(21);
        font.setWeight(QFont::DemiBold);
        title_->setFont(font);
        metadata_->addWidget(metadataLabels_, 1);
        retry_ = new QPushButton(tr("Retry"), frame_);
        retry_->hide();
        metadata_->addWidget(retry_);
        frameLayout->addLayout(metadata_, 1, 0);
        transport_ = new PlaybackTransport(app, true, frame_);
        frameLayout->addWidget(transport_, 2, 0);
        reveal_ = new VideoControlsReveal(video_, transport_);
        connect(video_, &VideoSurface::modeChanged, this, &PlaybackPage::updateStage);
        connect(video_, &VideoSurface::chapterStepRequested, this, &PlaybackPage::stepChapter);
        connect(video_, &VideoSurface::seekPreviewChanged, transport_, &PlaybackTransport::setSeekPreview);
        connect(paired_, &PairedVideo::seekPreviewChanged, transport_, &PlaybackTransport::setSeekPreview);
        connect(video_, &VideoSurface::speedBoostRequested, this, [this](bool boost) {
            const auto &state = app_.state();
            if (engine_ && active_ && !state.casting && state.hasVideo)
                engine_->setSpeed(boost ? 2.0 : state.rate);
        });
        wireControls(bar);
        wireControls(*transport_);
        connect(&sponsors_, &SponsorNotice::changed, this, [this](const QString &action) {
            if (!action.isEmpty())
                video_->showControls();
        });
        connect(back_, &QToolButton::clicked, this, [this] { emit app_.windowRequested("back"); });
        connect(retry_, &QPushButton::clicked, this, [this] {
            if (app_.currentIndex() >= 0)
                app_.playIndex(app_.currentIndex());
            else
                app_.play(app_.state().item, app_.state().positionMs);
        });
        connect(timer_, &QToolButton::clicked, this, [this] { sleepMenu(timer_); });
        songPause_.setSingleShot(true);
        connect(&songPause_, &QTimer::timeout, this, &PlaybackPage::finishTrack);
        connect(&sleep_, &PlaybackSleepTimer::endArmed, this, [this] {
            crossfade_.cancel();
            loopA_ = loopB_ = -1;
        });
        connect(&sleep_, &PlaybackSleepTimer::gainChanged, this,
                [this] { applyVolume(app_.state()); });
        connect(&sleep_, &PlaybackSleepTimer::expired, this, [this](bool stopPlayback) {
            if (stopPlayback || (!active_ && app_.state().status == PlaybackStatus::Loading))
                app_.stop();
            else if (active_ || songPause_.isActive() || app_.state().casting)
                emit app_.pauseRequested(true);
            app_.notice(tr("Sleep timer ended"));
        });
        connect(video_, &VideoSurface::clicked, &app, &App::toggle);
        connect(video_, &VideoSurface::seekStepRequested, this, [this](bool forward) { seekStep(app_, forward); });
        connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "skipStep")
                video_->setSeekStepSeconds(seekStepSeconds(app_, false), seekStepSeconds(app_, true));
            if (key == "showThumbnails" || key == "localMusicArtwork")
                refreshArtworkSettings();
        });
        connect(video_, &VideoSurface::renderingFailed, &app, &App::notice);
        connect(video_, &VideoSurface::seekRequested, this,
                [this](qint64 delta) { emit app_.seekRequested(app_.state().positionMs + delta); });
        connect(video_, &VideoSurface::volumeRequested, this, [this](int delta) {
            const auto &s = app_.state();
            if (s.casting)
                return;
            emit app_.volumeRequested(qBound(0., (s.muted ? 0 : s.volume) + delta / 100., 1.));
        });
        connect(&app, &App::windowRequested, this, [this](const QString &action) {
            if (action == "playback-performance")
                openPerformanceSettings(window(), app_.store());
            if (action == "sponsor-settings")
                openSponsorDialog(window(), app_);
            if (action == "pip" && app_.state().hasVideo && !app_.state().casting)
                video_->togglePictureInPicture();
            if (action == "fullscreen-video" && app_.state().hasVideo && !app_.state().casting)
                video_->toggleFullscreen();
            if (action == "theater" || (action == "queue" && video_->isFullscreen()))
                video_->exitDetached();
        });
        connect(&app, &App::navigationRequested, this, [this](Page page) {
            if (page != Page::Player && video_->isFullscreen())
                video_->exitDetached();
        });
        connect(&app, &App::imageReady, this, [this](quint64 id, const QImage &image) {
            if (id == imageId_ && imageId_)
                artwork_->setImage(image);
        });
        connect(&app, &App::stateChanged, this, &PlaybackPage::stateChanged);
        connect(&app, &App::playRequested, this, &PlaybackPage::play);
        connect(&app, &App::stopRequested, this, &PlaybackPage::stop);
        connect(&app, &App::seekRequested, this, &PlaybackPage::seek);
        connect(&app, &App::pauseRequested, this, &PlaybackPage::pause);
        connect(&app, &App::volumeRequested, this, [this](double level) {
            if (!std::isfinite(level))
                return;
            setVolume(qBound(0., level, 1.), level <= 0);
        });
        connect(&app, &App::muteRequested, this, [this](bool muted) {
            const auto volume = app_.state().volume;
            setVolume(volume > 0 ? volume : audible_, muted);
        });
        connect(&app, &App::rateRequested, this, [this](double value) {
            if (!std::isfinite(value) || value < .1 || value > 6.)
                return;
            video_->cancelGestures();
            auto state = app_.state();
            state.rate = value;
            if (engine_)
                engine_->setSpeed(value);
            crossfade_.setSpeed(value);
            app_.updateState(state);
            saveTimer_.start();
        });
        saveTimer_.setSingleShot(true);
        saveTimer_.setInterval(300);
        connect(&saveTimer_, &QTimer::timeout, this, &PlaybackPage::saveVolume);
        connect(&app.store(), &Store::profileAboutToChange, this, [this] {
            flush();
            sleep_.cancel();
            stop();
            restoreMode_ = Mode::Embedded;
            if (sound_)
                sound_->hide();
        });
        connect(&app.store(), &Store::profileChanged, this, [this] {
            audible_ = 1;
            refreshArtworkSettings();
            if (sound_)
                sound_->refreshProfile();
        });
        refreshArtworkSettings();
        stateChanged(app.state());
    }

    QWidget *metadataLabels() const { return metadataLabels_; }

    ~PlaybackPage() override {
        if (settings_)
            settings_->hide();
        disconnect(paired_, &PairedVideo::showingChanged, this, &PlaybackPage::updateStage);
        paired_->hide();
        video_->exitDetached();
        flush();
        crossfade_.cancel();
        sound_.reset();
        delete reveal_;
        // Reparenting the video controls during engine teardown can recreate a closing native window.
        delete transport_;
        if (engine_) {
            engine_->disconnect();
            engine_->stop();
            Engine::retireAudio(std::move(engine_));
        }
    }

private:
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        updateArtwork();
    }

    void refreshArtworkSettings() {
        video_->setAmbientMode(app_.store().setting("ambientMode", true).toBool());
        showArtwork_ = app_.store().setting("showThumbnails", true).toBool();
        showLocalArtwork_ = app_.store().setting("localMusicArtwork", true).toBool();
        updateArtwork();
    }

    void updateArtwork() {
        if (!artworkItem_ || !showArtwork_ ||
            (!showLocalArtwork_ && artworkItem_->extra.value("libraryPath").toBool())) {
            if (imageId_) {
                app_.cancel(std::exchange(imageId_, 0));
                artwork_->setImage({});
            }
            return;
        }
        if (isVisible() && !imageId_)
            imageId_ = app_.image(*artworkItem_, QSize(900, 900));
    }

    void clearArtwork() {
        artworkItem_.reset();
        updateArtwork();
    }

    QList<Chapter> chapters() const {
        auto entries = engine_->chapters();
        if (entries.isEmpty()) {
            const auto data = app_.state().item.extra.value("chapters").toArray();
            for (const auto &value : data) {
                const auto chapter = value.toObject();
                entries.append(Chapter{chapter["title"].toString(), chapter["startMs"].toInteger(-1)});
            }
        }
        const auto duration = app_.state().durationMs;
        entries.removeIf([&](const Chapter &chapter) {
            return chapter.positionMs < start_ || (end_ > 0 && chapter.positionMs >= end_)
                || (duration > 0 && chapter.positionMs - start_ >= duration);
        });
        for (auto &chapter : entries)
            chapter.positionMs -= start_;
        std::sort(entries.begin(), entries.end(), [](const Chapter &a, const Chapter &b) {
            return a.positionMs < b.positionMs;
        });
        return entries;
    }

    void stepChapter(bool forward) {
        const auto &state = app_.state();
        if (!active_ || !engine_ || !state.hasVideo || !state.seekable || state.casting || state.item.live)
            return;
        const auto entries = chapters();
        auto target = std::upper_bound(entries.cbegin(), entries.cend(), state.positionMs,
                                       [](qint64 time, const Chapter &chapter) { return time < chapter.positionMs; });
        if (!forward) {
            if (target == entries.cbegin())
                return;
            --target;
            constexpr qint64 restartChapterAfterMs = 3000;
            if (target != entries.cbegin() && state.positionMs - target->positionMs <= restartChapterAfterMs)
                --target;
        }
        if (target != entries.cend())
            emit app_.seekRequested(target->positionMs);
    }

    void wireControls(PlaybackTransport &controls) {
        connect(&controls, &PlaybackTransport::fullscreenRequested, video_, &VideoSurface::toggleFullscreen);
        connect(&controls, &PlaybackTransport::pipRequested, video_, &VideoSurface::togglePictureInPicture);
        connect(&controls, &PlaybackTransport::captionsRequested, this, &PlaybackPage::captionsMenu);
        connect(&controls, &PlaybackTransport::copyTranscriptRequested, this,
                [this] { emit app_.windowRequested("copy-transcript"); });
        connect(&controls, &PlaybackTransport::optionsRequested, this, &PlaybackPage::optionsMenu);
        connect(&controls, &PlaybackTransport::soundRequested, this, &PlaybackPage::showSound);
        connect(&controls, &PlaybackTransport::sponsorActionRequested, &sponsors_, &SponsorNotice::trigger);
        connect(&sponsors_, &SponsorNotice::changed, &controls, &PlaybackTransport::setSponsorAction);
    }

    void applyVolume(const PlayerState &state) {
        if (!engine_)
            return;
        const int level = sleep_.mpvVolume(state);
        if (level != appliedVolume_) {
            appliedVolume_ = level;
            engine_->setVolume(level);
            crossfade_.setVolume(level);
        }
    }

    void setVolume(double volume, bool muted) {
        auto s = app_.state();
        const bool wasMuted = s.muted || s.volume <= 0;
        if (!wasMuted)
            audible_ = s.volume;
        s.volume = volume;
        s.muted = muted;
        applyVolume(s);
        app_.updateState(s);
        saveTimer_.start();
        if (!s.casting && s.item.isAudio() && s.item.kind != Kind::Episode && wasMuted != muted) {
            if (muted && s.status == PlaybackStatus::Playing &&
                app_.store().setting("pauseAtZero", false).toBool()) {
                pause(true);
                resumeOnRise_ = app_.store().setting("resumeOnRise", false).toBool();
            } else if (!muted && resumeOnRise_) {
                if (s.status == PlaybackStatus::Paused &&
                    app_.store().setting("pauseAtZero", false).toBool() &&
                    app_.store().setting("resumeOnRise", false).toBool())
                    pause(false);
                resumeOnRise_ = false;
            }
        }
    }

    void saveVolume() {
        const auto state = app_.state();
        app_.store().setSetting("volume", state.volume);
        app_.store().setSetting("muted", state.muted);
        app_.store().setSetting("rate", state.rate);
    }

    void flush() {
        if (saveTimer_.isActive()) {
            saveTimer_.stop();
            saveVolume();
        }
        if (sound_)
            sound_->save();
    }

    bool canLoop() const {
        return active_ && !casting_ && !sleep_.endsHere() && sleep_.tracks() == 0;
    }

    void ensureEngine(std::unique_ptr<Engine> prepared = {}) {
        if (prepared) {
            sound_->attachEngine(*prepared);
            Engine::retireAudio(std::move(engine_));
            engine_ = std::move(prepared);
        } else if (engine_) {
            return;
        } else {
            engine_ = std::make_unique<Engine>(headless_ ? nullptr : video_);
        }
        auto *engine = engine_.get();
        connect(engine, &Engine::warning, &app_, &App::notice);
        connect(engine, &Engine::error, this, &PlaybackPage::fail);
        connect(engine, &Engine::fileLoaded, this, [this] {
            if (!active_ || app_.state().casting)
                return;
            loaded_ = true;
            captions_.loaded(*engine_);
            if (app_.state().hasVideo && !app_.state().item.live)
                transport_->setChapters(chapters());
            publishStatus();
        });
        connect(engine, &Engine::playingChanged, this, [this](bool playing) {
            if (!playing)
                sleep_.acknowledgePause();
            if (!active_ || app_.state().casting)
                return;
            if (loaded_ && !buffering_)
                paused_ = !playing;
            publishStatus();
        });
        connect(engine, &Engine::bufferingChanged, this, [this](bool value) {
            if (!active_ || app_.state().casting)
                return;
            buffering_ = value;
            publishStatus();
        });
        connect(engine, &Engine::positionChanged, this, [this](qint64 absolute) {
            if (!active_ || app_.state().casting)
                return;
            const auto position = relative(absolute);
            if (loopA_ >= 0 && !canLoop())
                loopA_ = loopB_ = -1;
            if (loopB_ >= 0 && position >= loopB_) {
                emit app_.seekRequested(loopA_);
                return;
            }
            auto s = app_.state();
            if (s.seekable && !paused_ && loopB_ < 0 && sponsors_.update(position, s.durationMs))
                return;
            if (position != s.positionMs) {
                s.positionMs = position;
                app_.updateState(s);
                if (active_ && !paused_ && !sleep_.endsHere() && loopB_ < 0 && source_.url.isLocalFile() &&
                    (s.item.kind == Kind::LocalAudio || s.item.kind == Kind::Song))
                    crossfade_.update(s, *sound_, headless_ ? nullptr : video_, *engine_);
            }
        });
        connect(engine, &Engine::bufferedChanged, this, [this](qint64 absolute) {
            const auto &current = app_.state();
            if (!active_ || current.casting)
                return;
            const auto position = relative(absolute);
            if (position == current.bufferedMs ||
                (position / 1000 == current.bufferedMs / 1000 && position != current.durationMs))
                return;
            auto s = current;
            s.bufferedMs = position;
            app_.updateState(s);
        });
        connect(engine, &Engine::durationChanged, this, [this](qint64 absolute) {
            if (!active_ || app_.state().casting || (absolute <= 0 && !app_.state().item.live))
                return;
            const auto duration = relative(absolute);
            if (duration == app_.state().durationMs)
                return;
            auto s = app_.state();
            s.durationMs = duration;
            app_.updateState(s);
        });
        connect(engine, &Engine::seekableChanged, this, [this](bool seekable) {
            if (!active_ || app_.state().casting || seekable == app_.state().seekable)
                return;
            auto s = app_.state();
            s.seekable = seekable;
            app_.updateState(s);
        });
        connect(engine, &Engine::ended, this, [this] {
            if (!active_ || app_.state().casting)
                return;
            if (source_.retryable && source_.retryable()) {
                fail(tr("The stream was interrupted before playback finished."));
                return;
            }
            if (loopB_ > loopA_ && canLoop()) {
                startSource(loopA_, true);
                return;
            }
            loaded_ = false;
            active_ = false;
            sponsors_.resetPosition();
            const bool sleepHere = sleep_.finished(source_.item);
            completion_ = sleepHere ? Completion::Replay : Completion::Advance;
            auto s = app_.state();
            s.status = PlaybackStatus::Paused;
            s.positionMs = s.durationMs;
            s.seekable = sleepHere && s.seekable;
            app_.updateState(s);
            if (sleepHere) {
                app_.finished(false);
                app_.notice(tr("Sleep timer ended"));
            } else {
                const auto delay = sound_->pauseAfterMs();
                if (delay > 0 && app_.store().setting("autoplayNext", true).toBool() &&
                    (app_.repeat() == Repeat::One || app_.canGoNext())) {
                    songPause_.start(delay);
                    status_->setText(tr("Between songs"));
                } else {
                    finishTrack();
                }
            }
        });
        if (!sound_) {
            sound_ = std::make_unique<SoundPanel>(app_, *engine, this);
            connect(sound_.get(), &SoundPanel::soundChanged, &crossfade_, &Crossfade::refreshSound);
        }
    }

    void finishTrack() {
        songPause_.stop();
        sponsors_.clear();
        source_ = {};
        completion_ = Completion::None;
        crossfade_.advance();
    }

    void fail(const QString &reason) {
        if (!active_ || app_.state().casting)
            return;
        active_ = false;
        auto state = app_.state();
        state.status = PlaybackStatus::Error;
        state.error = reason;
        state.seekable = false;
        captions_.clear();
        sponsors_.clear();
        source_ = {};
        QScopedValueRollback<bool> recovering(recovering_, true);
        app_.updateState(state);
    }

    void publishStatus() {
        if (!active_ || app_.state().casting)
            return;
        auto state = app_.state();
        const auto next =
            paused_ ? PlaybackStatus::Paused
                    : (!loaded_ || buffering_ ? PlaybackStatus::Loading : PlaybackStatus::Playing);
        if (state.status != next) {
            state.status = next;
            app_.updateState(state);
        }
    }

    qint64 relative(qint64 absolute) const {
        return qMax<qint64>(0, (end_ > start_ ? qMin(absolute, end_) : absolute) - start_);
    }

    void play(const Source &source, qint64 position) {
        video_->setSeekStepSeconds(seekStepSeconds(app_, false), seekStepSeconds(app_, true));
        if (!approvedMedia(source)) {
            auto state = app_.state();
            state.status = PlaybackStatus::Error;
            state.error = tr("The media source is unavailable or outside the playback session.");
            app_.updateState(state);
            return;
        }
        if (pauseNext_)
            crossfade_.cancel();
        auto prepared = crossfade_.take(source, position);
        const bool continuing = bool(prepared.engine);
        ensureEngine(std::move(prepared.engine));
        clearArtwork();
        source_ = source;
        captions_.begin(source_);
        ++revision_;
        loopA_ = loopB_ = -1;
        resumeOnRise_ = false;
        const auto &item = source.item;
        const auto local = source.extra.value("localTrack").toObject();
        const auto track = local.isEmpty() ? item : MediaItem::fromJson(local);
        start_ = item.live ? 0 : qMax<qint64>(0, track.extra["cueStartUs"].toInteger() / 1000);
        end_ = item.live ? -1 : track.extra["cueEndUs"].toInteger(-1) / 1000;
        if (end_ <= start_)
            end_ = -1;
        if (item.isAudio()) {
            restoreMode_ = Mode::Embedded;
            video_->exitDetached();
            if (!track.thumbnail.isEmpty() || track.extra["libraryPath"].toBool()) {
                artworkItem_ = track;
                updateArtwork();
            }
        }
        transport_->setClip(source, start_, end_);
        sound_->setItem(track);
        sponsors_.load(source);
        if (prepared.sameEngine) {
            active_ = true;
            loaded_ = paused_ = buffering_ = false;
            if (!engine_->adoptNextAudio())
                startSource(position, true);
        } else if (continuing) {
            active_ = loaded_ = true;
            paused_ = buffering_ = false;
            auto state = app_.state();
            state.item = source_.item;
            state.status = PlaybackStatus::Playing;
            state.positionMs = prepared.position;
            state.durationMs = prepared.duration;
            state.seekable = prepared.seekable;
            state.hasVideo = false;
            app_.updateState(state);
        } else {
            startSource(position, !std::exchange(pauseNext_, false));
        }
        if (active_ && restoreMode_ == Mode::Fullscreen)
            video_->toggleFullscreen();
        else if (active_ && restoreMode_ == Mode::PictureInPicture)
            video_->togglePictureInPicture();
        restoreMode_ = Mode::Embedded;
    }

    void startSource(qint64 position, bool autoplay) {
        video_->cancelGestures();
        sponsors_.resetPosition();
        loaded_ = buffering_ = false;
        completion_ = Completion::None;
        active_ = true;
        paused_ = !autoplay;
        const auto &item = source_.item;
        auto state = app_.state();
        state.item = item;
        state.status = PlaybackStatus::Loading;
        state.durationMs = item.live ? 0 : (end_ > start_ ? end_ - start_ : item.durationMs);
        state.positionMs = item.live ? 0 : qMax<qint64>(0, position);
        if (state.durationMs > 0 && state.positionMs >= state.durationMs)
            state.positionMs = 0;
        state.seekable = false;
        state.hasVideo = !item.isAudio();
        state.error.clear();
        state.bufferedMs = 0;
        app_.updateState(state);
        applyVolume(state);
        engine_->setSpeed(state.rate);
        const bool hls =
            source_.lease && source_.extra["leasedHls"].toBool() && source_.url.path().endsWith(".m3u8");
        engine_->open(source_.url, !state.hasVideo, start_ + state.positionMs, autoplay,
                      source_.audioUrl, end_, start_, source_.headers, hls, item.live);
    }

    void stop() {
        video_->cancelGestures();
        captions_.clear();
        const bool retainingEngine = crossfade_.stop();
        if (!recovering_) {
            pauseNext_ = active_ && sleep_.endsHere() && sleep_.tracks() == 0;
            sleep_.changedTrack();
        }
        active_ = loaded_ = resumeOnRise_ = false;
        completion_ = Completion::None;
        songPause_.stop();
        ++revision_;
        if (video_->isFullscreen())
            restoreMode_ = Mode::Fullscreen;
        else if (video_->isPictureInPicture())
            restoreMode_ = Mode::PictureInPicture;
        if (engine_ && !retainingEngine)
            engine_->stop();
        video_->exitDetached();
        clearArtwork();
        sponsors_.clear();
        source_ = {};
        transport_->setClip({}, 0, -1);
    }

    void seek(qint64 position) {
        const auto &s = app_.state();
        if (s.casting || !s.seekable || s.durationMs <= 0)
            return;
        crossfade_.cancel();
        position = qBound<qint64>(0, position, s.durationMs);
        if (completion_ == Completion::Replay) {
            startSource(position, false);
        } else if (active_) {
            if (position < loopA_ || position > loopB_)
                loopB_ = -1;
            engine_->seek(start_ + position);
        }
    }

    void pause(bool paused) {
        if (app_.state().casting)
            return;
        resumeOnRise_ = false;
        if (!paused)
            sleep_.acknowledgePause();
        crossfade_.pause(paused);
        if (completion_ == Completion::Advance) {
            if (paused) {
                songPause_.stop();
                status_->clear();
            } else {
                finishTrack();
            }
            return;
        }
        if (completion_ == Completion::Replay && !paused) {
            startSource(0, true);
            return;
        }
        if (!active_) {
            if (app_.state().status == PlaybackStatus::Loading)
                pauseNext_ = paused;
            return;
        }
        paused_ = paused;
        if (paused)
            engine_->pause();
        else
            engine_->play();
        publishStatus();
    }

    void stateChanged(const PlayerState &state) {
        sleep_.update(state);
        if (settings_ && (!state.hasVideo || state.casting || state.status == PlaybackStatus::Error
                          || state.status == PlaybackStatus::Stopped))
            settings_->hide();
        if (artworkItem_ && ((state.status == PlaybackStatus::Stopped && app_.queue().isEmpty()) ||
                             (state.status == PlaybackStatus::Loading && app_.source().url.isEmpty())))
            clearArtwork();
        const bool seekable = state.hasVideo && !state.casting && state.seekable && state.durationMs > 0;
        const bool canBoost = seekable && !state.item.live && state.status == PlaybackStatus::Playing;
        video_->setVolumeLevel(state.muted ? 0. : state.volume);
        video_->setGestureContext(seekable, canBoost, state.positionMs, state.durationMs);
        if (state.status == PlaybackStatus::Stopped || state.status == PlaybackStatus::Error) {
            crossfade_.cancel();
            restoreMode_ = Mode::Embedded;
            sleep_.cancel();
            pauseNext_ = false;
            video_->exitDetached();
        }
        if (state.casting == casting_ && state.status == lastStatus_ && state.item.kind == lastKind_ &&
            state.item.title == title_->text() && state.hasVideo == showingVideo_ &&
            state.item.author == author_->text() && state.error == error_)
            return;
        if (state.casting && !casting_) {
            crossfade_.cancel();
            video_->exitDetached();
            if (sound_)
                sound_->hide();
        }
        casting_ = state.casting;
        lastStatus_ = state.status;
        lastKind_ = state.item.kind;
        showingVideo_ = state.hasVideo;
        error_ = state.error;
        title_->setText(state.item.title);
        title_->setToolTip(Qt::convertFromPlainText(state.item.title));
        author_->setText(state.item.author);
        setVideoLayout(PlaybackTransport::usesVideoLayout(state));
        back_->setVisible(state.item.isAudio());
        mode_->setText(state.item.kind == Kind::Episode ? tr("Podcast")
                       : state.item.isAudio()           ? tr("Music")
                                                        : tr("Watch"));
        status_->setText(casting_                                  ? tr("On receiver")
                         : state.status == PlaybackStatus::Loading ? tr("Loading…")
                                                                   : state.error);
        status_->setToolTip(Qt::convertFromPlainText(state.error));
        status_->setVisible(!videoLayout_ || !state.error.isEmpty());
        retry_->setVisible(state.status == PlaybackStatus::Error);
        video_->setPlaying(!casting_ && state.status == PlaybackStatus::Playing);
        updateStage();
    }

    void setVideoLayout(bool video) {
        if (videoLayout_ == video)
            return;
        videoLayout_ = video;
        auto *box = static_cast<QGridLayout *>(frame_->layout());
        if (!video)
            video_->setFullscreenControls(nullptr);
        box->removeWidget(transport_);
        if (video) {
            box->removeItem(metadata_);
            static_cast<QVBoxLayout *>(layout())->addLayout(metadata_);
            box->addWidget(transport_, 0, 0, Qt::AlignBottom);
            video_->setFullscreenControls(transport_);
        } else {
            layout()->removeItem(metadata_);
            box->addLayout(metadata_, 1, 0);
            box->addWidget(transport_, 2, 0);
        }
        layout()->setContentsMargins(video ? QMargins(10, 2, 10, 2) : QMargins(14, 8, 14, 10));
        layout()->setSpacing(video ? 2 : -1);
        box->setSpacing(video ? 0 : -1);
        mode_->setVisible(!video);
        timer_->setVisible(!video);
    }

    void updateStage() {
        const bool detached = video_->isFullscreen() || video_->isPictureInPicture();
        transport_->setVideoDetached(detached, video_->isFullscreen());
        reveal_->setEnabled(videoLayout_ && !video_->isPictureInPicture());
        if (lastStatus_ == PlaybackStatus::Loading && !casting_ && !loaded_ && !app_.state().item.isAudio()
            && !video_->isFullscreen() && !video_->isPictureInPicture())
            stage_->setCurrentWidget(loading_);
        else if (showingVideo_)
            stage_->setCurrentWidget(video_);
        else if (paired_->showing())
            stage_->setCurrentWidget(paired_);
        else
            stage_->setCurrentWidget(artwork_);
    }

    void showSound() {
        ensureEngine();
        auto *host = video_->isFullscreen() ? transport_->window() : this;
        if (sound_->parentWidget() != host)
            sound_->setParent(host, Qt::Dialog);
        sound_->show();
        sound_->raise();
        sound_->activateWindow();
    }

    QPointer<VideoSettings> settings_;
    bool usesVideoMenu(QWidget *anchor) const;
    void showVideoMenu(QWidget *anchor, QMenu *owner, QMenu *model);
    void videoSettingsMenu(QWidget *anchor, QMenu *options);
    void populateCaptions(QMenu *menu);
    void populateSleep(QMenu *menu, QWidget *anchor);
    void optionsMenu(QWidget *anchor);
    void captionsMenu(QWidget *anchor);
    void sleepMenu(QWidget *anchor);
    void populateTracks(QMenu *menu, const QList<Track> &tracks, void (Engine::*setter)(int));
    void qualityMenu(QMenu *menu);

    enum class Mode { Embedded, Fullscreen, PictureInPicture };
    Mode restoreMode_ = Mode::Embedded;
    App &app_;
    const bool headless_;
    SponsorNotice sponsors_{app_};
    LocalPrefetch prefetch_{app_};
    PlaybackTransport *transport_;
    VideoControlsReveal *reveal_;
    TransportButton *timer_;
    QWidget *frame_;
    bool videoLayout_ = false;
    QHBoxLayout *metadata_;
    QWidget *metadataLabels_;
    QLabel *title_;
    QLabel *author_;
    TransportButton *back_;
    QLabel *mode_;
    QLabel *status_;
    QPushButton *retry_;
    QStackedWidget *stage_;
    VideoLoading *loading_;
    VideoSurface *video_;
    PairedVideo *paired_;
    Artwork *artwork_;
    Source source_;
    std::unique_ptr<Engine> engine_;
    std::unique_ptr<SoundPanel> sound_;
    Crossfade crossfade_{app_};
    Captions captions_{app_};
    PlaybackSleepTimer sleep_;
    QTimer songPause_;
    QTimer saveTimer_;
    std::optional<MediaItem> artworkItem_;
    bool showArtwork_ = true;
    bool showLocalArtwork_ = true;
    quint64 imageId_ = 0;
    quint64 revision_ = 0;
    qint64 start_ = 0;
    qint64 end_ = -1;
    qint64 loopA_ = -1;
    qint64 loopB_ = -1;
    double audible_ = 1;
    bool showingVideo_ = false;
    bool casting_ = false;
    bool active_ = false;
    bool paused_ = false;
    bool loaded_ = false;
    enum class Completion { None, Replay, Advance };
    Completion completion_ = Completion::None;
    bool buffering_ = false;
    int appliedVolume_ = -1;
    bool pauseNext_ = false;
    bool recovering_ = false;
    bool resumeOnRise_ = false;
    PlaybackStatus lastStatus_ = PlaybackStatus::Stopped;
    Kind lastKind_ = Kind::Video;
    QString error_;
};

namespace {

QString menuLabel(QString name) {
    return name.simplified().left(120).replace('&', "&&");
}

QAction *choice(QMenu *menu, const QString &text, bool selected) {
    auto *action = menu->addAction(text);
    action->setCheckable(true);
    action->setChecked(selected);
    return action;
}

QMenu *createMenu(App &app, QWidget *owner) {
    auto *menu = new QMenu(owner);
    menu->setAttribute(Qt::WA_DeleteOnClose);
    QObject::connect(&app, &App::stopRequested, menu, &QMenu::close);
    QObject::connect(&app, &App::playRequested, menu, &QMenu::close);
    return menu;
}

void showMenu(QMenu *menu, QWidget *anchor) {
    menu->popup(anchor->mapToGlobal(QPoint(0, anchor->height())));
}

} // namespace

void PlaybackPage::populateTracks(QMenu *menu, const QList<Track> &tracks, void (Engine::*setter)(int)) {
    for (const auto &track : tracks) {
        const auto label = track.title.isEmpty() ? tr("Track %1").arg(track.id) : menuLabel(track.title);
        auto *action = choice(menu, label, track.selected);
        connect(action, &QAction::triggered, this, [this, setter, id = track.id] {
            if (setter == &Engine::setSubtitleTrack)
                captions_.chooseTrack(id, *engine_);
            else
                (engine_.get()->*setter)(id);
        });
    }
}

void PlaybackPage::captionsMenu(QWidget *anchor) {
    if (settings_ && settings_->isVisible()) {
        settings_->hide();
        return;
    }
    if (!engine_)
        return;
    auto *menu = createMenu(app_, anchor);
    menu->setObjectName("captionsMenu");
    menu->setTitle(tr("Subtitles/CC"));
    populateCaptions(menu);
    if (usesVideoMenu(anchor))
        showVideoMenu(anchor, menu, menu);
    else
        showMenu(menu, anchor);
}

void PlaybackPage::populateCaptions(QMenu *menu) {
    const auto tracks = engine_->subtitleTracks();
    auto *off =
        choice(menu, tr("Off"),
               std::none_of(tracks.cbegin(), tracks.cend(), [](const Track &t) { return t.selected; }));
    connect(off, &QAction::triggered, this, [this] { captions_.off(*engine_); });
    populateTracks(menu, tracks, &Engine::setSubtitleTrack);
    for (const auto &stream : std::as_const(source_.subtitles)) {
        if (stream.url.isEmpty())
            continue;
        const auto name = stream.label.isEmpty() ? stream.language : stream.label;
        menu->addAction(menuLabel(name), this, [this, stream] { captions_.select(stream, *engine_); });
    }
    menu->addSeparator();
    menu->addAction(tr("Add subtitle file…"), this, [this] {
        const auto revision = revision_;
        auto *dialog = new QFileDialog(transport_, tr("Add subtitle file"));
        dialog->setAttribute(Qt::WA_DeleteOnClose);
        dialog->setFileMode(QFileDialog::ExistingFile);
        dialog->setNameFilter(tr("Subtitles (*.srt *.SRT *.vtt *.VTT *.ass *.ASS *.ssa *.SSA)"));
        connect(dialog, &QFileDialog::fileSelected, this, [this, revision](const QString &path) {
            if (revision == revision_ && active_)
                captions_.local(QUrl::fromLocalFile(path), *engine_);
        });
        dialog->open();
    });
    captions_.addPreferences(menu, *engine_);
    menu->addAction(tr("Timing and size…"), this, [this] {
        sound_->selectTiming();
        showSound();
    });
}

void PlaybackPage::qualityMenu(QMenu *menu) {
    const auto video = engine_->videoTracks();
    if (video.size() > 1)
        populateTracks(menu->addMenu(tr("Video track")), video, &Engine::setVideoTrack);
    const auto tracks = engine_->audioTracks();
    if (tracks.size() > 1) {
        auto *audio = menu->addMenu(tr("Audio track"));
        audio->setObjectName("audioTracks");
        populateTracks(audio, tracks, &Engine::setAudioTrack);
    }

    QMenu *videoMenu = nullptr;
    QMenu *audioMenu = nullptr;
    for (const auto &format : std::as_const(source_.formats)) {
        if (format.url.isEmpty())
            continue;
        if (source_.item.isAudio() && format.videoOnly)
            continue;
        if (!source_.item.isAudio() && format.audioOnly && source_.audioUrl.isEmpty())
            continue;
        const bool audio = format.audioOnly || source_.item.isAudio();
        auto *&submenu = audio ? audioMenu : videoMenu;
        if (!submenu) {
            submenu = menu->addMenu(audio ? tr("Audio quality") : tr("Video quality"));
            if (!audio)
                submenu->setObjectName("videoQuality");
        }
        const auto current =
            format.audioOnly && !source_.item.isAudio() ? source_.audioUrl : source_.url;
        const QString title = format.label.isEmpty() ? format.mime : format.label;
        auto *action = choice(submenu, menuLabel(title), current == format.url);
        action->setEnabled(current != format.url);
        connect(action, &QAction::triggered, this, [this, format] {
            if (format.audioOnly && !source_.item.isAudio()) {
                source_.audioUrl = format.url;
            } else {
                if (format.videoOnly && source_.audioUrl.isEmpty()) {
                    for (const auto &audio : std::as_const(source_.formats)) {
                        if (audio.audioOnly && !audio.url.isEmpty()) {
                            source_.audioUrl = audio.url;
                            break;
                        }
                    }
                    if (source_.audioUrl.isEmpty()) {
                        app_.notice(tr("No matching audio stream is available."));
                        return;
                    }
                }
                if (!format.videoOnly)
                    source_.audioUrl = QUrl();
                source_.url = format.url;
                source_.headers = format.headers;
            }
            captions_.qualityChanged();
            startSource(app_.state().positionMs, !paused_);
        });
    }
}

bool PlaybackPage::usesVideoMenu(QWidget *anchor) const {
    return active_ && showingVideo_ && !casting_ && !video_->isPictureInPicture() &&
           transport_->isAncestorOf(anchor) && transport_->isVisible() &&
           (video_->isFullscreen() || video_->isAncestorOf(transport_));
}

void PlaybackPage::showVideoMenu(QWidget *anchor, QMenu *owner, QMenu *model) {
    if (settings_)
        settings_->hide();
    auto *panel = new VideoSettings(model, transport_->parentWidget());
    settings_ = panel;
    panel->setObjectName("videoSettings");
    panel->setGraphicsEffect(new VideoMenuEffect(video_, transport_, anchor, panel, owner));
    panel->show();
    panel->raise();
}

void PlaybackPage::videoSettingsMenu(QWidget *anchor, QMenu *options) {
    auto *menu = new QMenu(options);
    menu->setObjectName("videoSettingsMenu");
    const auto row = [](QAction *action, SettingsIcon icon, const QString &value = {}) {
        action->setProperty("settingsIcon", int(icon));
        action->setProperty("value", value);
        return action;
    };
    auto *stable = row(choice(menu, tr("Stable volume"), sound_->stableVolume()), SettingsIcon::Stable);
    stable->setObjectName("stableVolume");
    connect(stable, &QAction::triggered, sound_.get(), &SoundPanel::setStableVolume);
    auto *voice = row(choice(menu, tr("Voice boost"), sound_->voiceBoost()), SettingsIcon::Voice);
    voice->setObjectName("voiceBoost");
    connect(voice, &QAction::triggered, sound_.get(), &SoundPanel::setVoiceBoost);
    auto *ambient = row(choice(menu, tr("Ambient mode"), app_.store().setting("ambientMode", true).toBool()),
                        SettingsIcon::Ambient);
    ambient->setObjectName("ambientMode");
    connect(ambient, &QAction::triggered, this, [this](bool enabled) {
        video_->setAmbientMode(enabled);
        app_.store().setSetting("ambientMode", enabled);
    });

    const auto selection = [](QMenu *list, const QString &fallback) {
        for (auto *action : list->actions())
            if (action->isChecked())
                return action->iconText();
        return fallback;
    };
    auto *audio = options->findChild<QMenu *>("audioTracks");
    if (audio) {
        row(menu->addMenu(audio), SettingsIcon::Audio, selection(audio, tr("Default")));
    } else {
        const auto tracks = engine_->audioTracks();
        if (!tracks.isEmpty()) {
            const auto label = tracks.first().title;
            row(menu->addAction(tr("Audio track")), SettingsIcon::Audio, label.isEmpty() ? tr("Default") : label)
                ->setEnabled(false);
        }
    }
    auto *captions = menu->addMenu(tr("Subtitles/CC"));
    populateCaptions(captions);
    row(captions->menuAction(), SettingsIcon::Captions, selection(captions, tr("Off")))->setObjectName("videoCaptions");
    auto *timer = menu->addMenu(tr("Sleep timer"));
    populateSleep(timer, anchor);
    const auto remaining = sleep_.remainingMs();
    const QString countdown = remaining >= 0 ? playbackTime(remaining) : sleep_.active() ? tr("On") : tr("Off");
    row(timer->menuAction(), SettingsIcon::Sleep, countdown)->setObjectName("videoSleep");

    auto *speed = menu->addMenu(tr("Playback speed"));
    const double rate = app_.state().rate;
    const auto rateText = [this](double value) {
        return value == 1. ? tr("Normal") : tr("%1×").arg(QLocale().toString(value, 'g', 3));
    };
    row(speed->menuAction(), SettingsIcon::Speed, rateText(rate))->setObjectName("videoSpeed");
    for (double value : {.25, .5, .75, 1., 1.25, 1.5, 1.75, 2., 2.5, 3.}) {
        auto *preset = choice(speed, rateText(value), qFuzzyCompare(rate, value));
        preset->setData(value);
        connect(preset, &QAction::triggered, this, [this, value] { emit app_.rateRequested(value); });
    }
    speed->addAction(tr("Custom speed…"), this, &PlaybackPage::showSound);
    auto *quality = options->findChild<QMenu *>("videoQuality");
    if (quality) {
        quality->setTitle(tr("Quality"));
        row(menu->addMenu(quality), SettingsIcon::Quality, selection(quality, tr("Auto")));
    } else {
        row(menu->addAction(tr("Quality")), SettingsIcon::Quality, tr("Source"))->setEnabled(false);
    }
    auto *more = menu->addMenu(tr("More options"));
    row(more->menuAction(), SettingsIcon::More);
    for (auto *action : options->actions()) {
        if ((audio && action->menu() == audio) || (quality && action->menu() == quality)
            || action->objectName() == "sleepAction")
            continue;
        more->addAction(action);
    }
    showVideoMenu(anchor, options, menu);
}

void PlaybackPage::optionsMenu(QWidget *anchor) {
    if (settings_ && settings_->isVisible()) {
        settings_->hide();
        return;
    }
    auto *menu = createMenu(app_, anchor);
    menu->setObjectName("playerMenu");
    const auto &state = app_.state();
    menu->addAction(tr("Sound and speed…"), this, &PlaybackPage::showSound)->setEnabled(!casting_);
    if (engine_ && active_) {
        if (!casting_)
            qualityMenu(menu);
        if (state.hasVideo && !casting_) {
            if (!usesVideoMenu(anchor))
                menu->addAction(tr("Subtitles…"), this, [this, anchor] { captionsMenu(anchor); });
            if (transport_->canUseTranscript()) {
                auto *copy = menu->addAction(tr("Copy transcript"), this, [this] { emit app_.windowRequested("copy-transcript"); });
                auto *open = menu->addAction(tr("Open transcript…"), this, [this] { emit app_.windowRequested("show-transcript"); });
                for (auto *action : {copy, open})
                    connect(transport_, &PlaybackTransport::transcriptAvailabilityChanged, action, &QAction::setEnabled);
            }
            menu->addAction(tr("Picture in picture"), video_, &VideoSurface::togglePictureInPicture);
            if (!video_->isFullscreen() && !video_->isPictureInPicture() && isVisible())
                menu->addAction(tr("Theater mode"), this, [this] { emit app_.windowRequested("theater"); });
            menu->addAction(tr("Fullscreen video"), video_, &VideoSurface::toggleFullscreen);
        }
        if (state.seekable && !state.item.live) {
            QMenu *list = nullptr;
            for (const auto &chapter : chapters()) {
                if (!list)
                    list = menu->addMenu(tr("Chapters"));
                const auto time = chapter.positionMs;
                list->addAction(playbackTime(time) + "   " + menuLabel(chapter.title), this,
                                [this, time] { emit app_.seekRequested(time); });
            }
            auto *loop = menu->addMenu(tr("Loop a section"));
            loop->setEnabled(canLoop());
            auto *start = loop->addAction(tr("Set start here"), this, [this] {
                if (!canLoop())
                    return;
                crossfade_.cancel();
                loopA_ = app_.state().positionMs;
                loopB_ = -1;
                app_.notice(tr("Loop starts at %1").arg(playbackTime(loopA_)));
            });
            start->setObjectName("setLoopStart");
            auto *end = loop->addAction(tr("Set end here"), this, [this] {
                const auto position = app_.state().positionMs;
                if (canLoop() && loopA_ >= 0 && position > loopA_) {
                    loopB_ = position;
                    emit app_.seekRequested(loopA_);
                }
            });
            end->setObjectName("setLoopEnd");
            end->setEnabled(loopA_ >= 0 && state.positionMs > loopA_);
            auto *clear = loop->addAction(tr("Clear loop"), this, [this] { loopA_ = loopB_ = -1; });
            clear->setObjectName("clearLoop");
            clear->setEnabled(loopA_ >= 0);
        }
    }
    menu->addSeparator();
    menu->addAction(tr("Queue"), this, [this] { emit app_.windowRequested("queue"); });
    auto *shuffle = choice(menu, tr("Shuffle"), app_.shuffled());
    connect(shuffle, &QAction::triggered, &app_, &App::setShuffle);
    auto *repeat = menu->addMenu(tr("Repeat"));
    for (auto mode : {Repeat::None, Repeat::One, Repeat::All}) {
        auto *action = choice(repeat,
                              mode == Repeat::None  ? tr("Off")
                              : mode == Repeat::One ? tr("Current track")
                                                    : tr("Queue"),
                              app_.repeat() == mode);
        connect(action, &QAction::triggered, this, [this, mode] { app_.setRepeat(mode); });
    }
    auto *performance = menu->addAction(tr("Playback performance…"), this, [this, anchor] {
        openPerformanceSettings(anchor->window(), app_.store());
    });
    performance->setObjectName("performanceSettings");
    auto *sponsorSettings = menu->addAction(tr("SponsorBlock categories…"), this, [this, anchor] {
        openSponsorDialog(anchor->window(), app_);
    });
    sponsorSettings->setObjectName("sponsorSettings");
    menu->addAction(tr("Sleep timer…"), this, [this, anchor] { sleepMenu(anchor); })->setObjectName("sleepAction");
    if (active_ || completion_ != Completion::None) {
        menu->addSeparator();
        const auto item = state.item;
        const bool saved = app_.store().contains("favorites", item);
        menu->addAction(saved ? tr("Remove from favorites") : tr("Add to favorites"), this,
                        [this, item, saved] {
                            if (saved)
                                app_.store().remove("favorites", item);
                            else
                                app_.store().save("favorites", item);
                        });
        if (item.kind == Kind::Song || item.kind == Kind::LocalAudio) {
            paired_->addToMenu(menu);
            if (item.extra["libraryPath"].toBool() || source_.extra.contains("localTrack"))
                menu->addAction(tr("Lyrics…"), this, [this] { emit app_.windowRequested("local-lyrics"); });
            else
                menu->addAction(tr("Lyrics…"), this,
                                [this, item] { emit PlaybackSources::forApp(app_).lyricsRequested(item); });
            auto *compact = menu->addAction(tr("Compact lyrics…"), this,
                                            [this] { emit app_.windowRequested("compact-lyrics"); });
            compact->setObjectName("compactLyrics");
            auto *inlineLyrics = choice(menu, tr("Show lyrics in mini-player"),
                                        app_.store().setting("miniPlayerLyrics", false).toBool());
            inlineLyrics->setObjectName("miniPlayerLyrics");
            inlineLyrics->setEnabled(!app_.store().setting("incognito", false).toBool());
            connect(inlineLyrics, &QAction::triggered, this, [this](bool enabled) {
                app_.store().setSetting("miniPlayerLyrics", enabled);
            });
        }
        if (item.kind == Kind::Song && item.isPublic && !item.id.isEmpty()) {
            const auto key = "music.preferServer." + item.id;
            auto *online = choice(menu, tr("Prefer server over local library"),
                                  app_.store().setting(key, false).toBool());
            connect(online, &QAction::triggered, this, [this, key](bool server) {
                app_.store().setSetting(key, server);
                app_.notice(tr("Source preference will apply next time this song plays."));
            });
        }
        if (!item.url.isLocalFile()) {
            menu->addAction(tr("Details"), this, [this, item] { app_.navigate(Page::Details, item); });
            if (!item.live && !app_.source().url.isLocalFile())
                menu->addAction(tr("Download"), this, [this, item] { emit app_.downloadRequested(item); });
        }
        menu->addAction(tr("Share…"), this, [this, item] { emit app_.shareRequested(item); });
        menu->addAction(tr("Cast…"), this, [this] {
            video_->exitDetached();
            emit app_.castRequested();
        });
        menu->addAction(tr("Stop"), &app_, &App::stop);
    }
    if (usesVideoMenu(anchor))
        videoSettingsMenu(anchor, menu);
    else
        showMenu(menu, anchor);
}

void PlaybackPage::sleepMenu(QWidget *anchor) {
    auto *menu = createMenu(app_, anchor);
    menu->setObjectName("sleepMenu");
    populateSleep(menu, anchor);
    showMenu(menu, anchor);
}

void PlaybackPage::populateSleep(QMenu *menu, QWidget *anchor) {
    if (sleep_.remainingMs() >= 0)
        menu->addSection(tr("Remaining %1").arg(playbackTime(sleep_.remainingMs())));
    else if (sleep_.tracks() > 0)
        menu->addSection(tr("Songs remaining: %1").arg(sleep_.tracks()));
    for (const int minutes : {5, 10, 15, 30, 45, 60, 90, 120}) {
        menu->addAction(tr("%1 min").arg(minutes), this, [this, minutes] {
            sleep_.startTime(minutes, false, false, false);
            app_.notice(tr("Playback will pause in %1 minutes.").arg(minutes));
        });
    }
    auto *custom = menu->addAction(tr("Custom timer…"), this, [this, anchor] {
        openSleepDialog(anchor->window(), app_, sleep_);
    });
    custom->setObjectName("customSleepTimer");
    custom->setEnabled(!casting_ && active_);
    auto *end = choice(menu, tr("At end of current track"), sleep_.endsHere() && !sleep_.tracks());
    end->setEnabled(!casting_ && active_ && !app_.state().item.live);
    connect(end, &QAction::triggered, this, [this](bool enabled) {
        if (enabled)
            sleep_.atEnd(false);
        else
            sleep_.cancel();
    });
    menu->addAction(tr("Cancel timer"), &sleep_, &PlaybackSleepTimer::cancel)
        ->setEnabled(sleep_.active());
}

} // namespace

static void installPlayer(App &app, Views &views, bool headless) {
    auto *bar = new PlaybackTransport(app, false);
    views.transport = bar;
    auto *page = new PlaybackPage(app, *bar, headless);
    views.player = page;
    views.playerMetadata = page->metadataLabels();
    views.queue = createQueue(app);
}

void installPlayback(App &app, Views &views) {
    installPlayer(app, views, false);
}

void installHeadlessPlayback(App &app, Views &views) {
    installPlayer(app, views, true);
}

} // namespace videre
