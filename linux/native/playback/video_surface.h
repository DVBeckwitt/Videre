#pragma once

#include <QElapsedTimer>
#include <QPointer>
#include <QWidget>

struct mpv_handle;
class QLayout;
class QScreen;
class QTimer;
class QTouchEvent;

namespace videre {

class VideoCanvas;
class TransportButton;

class VideoSurface final : public QWidget {
    Q_OBJECT

public:
    explicit VideoSurface(QWidget *parent = nullptr);
    ~VideoSurface() override;
    bool setPlayer(mpv_handle *player);
    void setControlsOverlay(const QPixmap &pixels, qreal opacity);
    void setSettingsOverlay(const QPixmap &pixmap, QPoint position);
    void setAmbientMode(bool enabled);
    void setFullscreenControls(QWidget *controls);
    bool isFullscreen() const;
    bool isPictureInPicture() const;

public slots:
    void setPlaying(bool playing);
    void setSeekStepSeconds(int backward, int forward);
    void setVolumeLevel(double level);
    void setGestureContext(bool seekable, bool canBoost, qint64 positionMs, qint64 durationMs);
    void cancelGestures();
    void showControls();
    void toggleFullscreen();
    void togglePictureInPicture();
    void exitDetached();

signals:
    void clicked();
    void pointerHovered(bool hovered);
    void controlsRequested();
    void controlsLeft();
    void seekRequested(qint64 deltaMs);
    void seekStepRequested(bool forward);
    void chapterStepRequested(bool forward);
    void speedBoostRequested(bool active);
    void seekPreviewChanged(qint64 positionMs);
    void volumeRequested(int delta);
    void modeChanged();
    void renderingFailed(const QString &message);

protected:
    bool eventFilter(QObject *object, QEvent *event) override;

private:
    enum class TouchAction { Idle, Press, Drag, Boost, Rewind, Swipe, Volume, Chapter };
    void setPointerHovered(bool hovered);
    void handleTouch(QTouchEvent *event, QSize area);
    void handleChapterTap(QTouchEvent *event, int width);
    enum class Tap { Touch, Click, DoubleClick };
    void tap(int zone, Tap input);
    qint64 rewindTarget() const;
    enum class Mode { Embedded, Fullscreen, PictureInPicture };
    void setMode(Mode mode);
    void createDetachedWindow();
    void updatePipMaximize();
    void mountControls();
    void restoreControls();
    QWidget *activeControls() const;

    Mode mode_ = Mode::Embedded;
    bool playing_ = false;
    bool ambientMode_ = false;
    bool pointerHovered_ = false;
    int wheelRemainder_ = 0;
    mpv_handle *player_ = nullptr;
    VideoCanvas *canvas_ = nullptr;
    QPointer<QScreen> softwareScreen_;
    QWidget *container_ = nullptr;
    class DetachedWindow;
    DetachedWindow *detached_ = nullptr;
    DetachedWindow *fullscreen_ = nullptr;
    DetachedWindow *pip_ = nullptr;
    QWidget *controls_ = nullptr;
    QPointer<QWidget> fullscreenControls_;
    QPointer<QLayout> controlsHome_;
    int controlsIndex_ = -1;
    QWidget *restore_ = nullptr;
    TransportButton *pipPin_ = nullptr;
    TransportButton *pipMaximize_ = nullptr;
    TransportButton *exitDetached_ = nullptr;
    TransportButton *play_ = nullptr;
    TransportButton *back_ = nullptr;
    TransportButton *forward_ = nullptr;
    int backwardSeconds_ = 10;
    int forwardSeconds_ = 10;
    bool seekable_ = false;
    bool canBoost_ = false;
    qint64 positionMs_ = 0;
    qint64 durationMs_ = 0;
    TouchAction touch_ = TouchAction::Idle;
    QPointF touchStart_;
    int touchHeight_ = 0;
    int touchZone_ = 0;
    int lastTapZone_ = 0;
    bool repeating_ = false;
    bool lastTapWasTouch_ = false;
    QElapsedTimer lastTap_;
    QElapsedTimer rewind_;
    QElapsedTimer touchTime_;
    QElapsedTimer chapterTap_;
    QPointF chapterCenter_;
    QPointF lastChapterCenter_;
    double volumePercent_ = 100;
    double volumeOrigin_ = 0;
    bool adjustingVolume_ = false;
    qreal dragX_ = 0;
    double targetMs_ = 0;
    qint64 originMs_ = 0;
    QTimer *hold_;
    QTimer *singleClick_;
    QTimer *hideControls_;
};

}
