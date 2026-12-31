#pragma once

#include <QElapsedTimer>
#include <QPointer>
#include <QWidget>

struct mpv_handle;
class QBoxLayout;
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
    void setFullscreenControls(QWidget *controls);
    bool isFullscreen() const;
    bool isPictureInPicture() const;

public slots:
    void setPlaying(bool playing);
    void setGestureContext(bool seekable, bool canBoost, qint64 positionMs, qint64 durationMs);
    void cancelGestures();
    void showControls();
    void toggleFullscreen();
    void togglePictureInPicture();
    void exitDetached();

signals:
    void clicked();
    void seekRequested(qint64 deltaMs);
    void speedBoostRequested(bool active);
    void seekPreviewChanged(qint64 positionMs);
    void volumeRequested(int delta);
    void modeChanged();
    void renderingFailed(const QString &message);

protected:
    bool eventFilter(QObject *object, QEvent *event) override;

private:
    enum class TouchAction { Idle, Press, Drag, Boost, Rewind };
    void handleTouch(QTouchEvent *event, int width);
    void tap(int zone);
    qint64 rewindTarget() const;
    enum class Mode { Embedded, Fullscreen, PictureInPicture };
    void setMode(Mode mode);
    void createDetachedWindow();
    void restoreControls();
    QWidget *activeControls() const;

    Mode mode_ = Mode::Embedded;
    bool playing_ = false;
    int wheelRemainder_ = 0;
    mpv_handle *player_ = nullptr;
    VideoCanvas *canvas_ = nullptr;
    QWidget *container_ = nullptr;
    QWidget *detached_ = nullptr;
    QWidget *fullscreen_ = nullptr;
    QWidget *pip_ = nullptr;
    QWidget *controls_ = nullptr;
    QPointer<QWidget> fullscreenControls_;
    QPointer<QBoxLayout> controlsHome_;
    int controlsIndex_ = -1;
    QWidget *restore_ = nullptr;
    TransportButton *play_ = nullptr;
    bool seekable_ = false;
    bool canBoost_ = false;
    qint64 positionMs_ = 0;
    qint64 durationMs_ = 0;
    TouchAction touch_ = TouchAction::Idle;
    QPointF touchStart_;
    int touchZone_ = 0;
    int lastTapZone_ = 0;
    bool repeating_ = false;
    qint64 repeatTargetMs_ = 0;
    QElapsedTimer lastTap_;
    QElapsedTimer rewind_;
    qreal dragX_ = 0;
    double targetMs_ = 0;
    qint64 originMs_ = 0;
    QTimer *hold_;
    QTimer *singleClick_;
    QTimer *hideControls_;
};

}
