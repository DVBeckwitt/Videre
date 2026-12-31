#pragma once

#include "core/app.h"
#include <QWidget>

class QSlider;
class QTimer;
class QToolButton;
class QLabel;

namespace videre {

class TransportButton;
class WaveformSlider;

class PlaybackTransport final : public QWidget {
    Q_OBJECT
public:
    PlaybackTransport(App &app, bool expanded, QWidget *parent = nullptr);
    void setSeekPreview(qint64 positionMs);
    void setClip(const Source &source, qint64 start, qint64 end);
    void setSponsorAction(const QString &action, const QString &category = {});

signals:
    void optionsRequested(QWidget *anchor);
    void captionsRequested(QWidget *anchor);
    void soundRequested();
    void fullscreenRequested();
    void pipRequested();
    void sponsorActionRequested();

protected:
    bool eventFilter(QObject *object, QEvent *event) override;
    void resizeEvent(QResizeEvent *event) override;
    void showEvent(QShowEvent *event) override;

private:
    void updateLayout();
    void updateTrackButtons();
    void cancelTrackPress();
    bool canHoldSeek() const;
    void seekStep(bool forward);
    void refreshQueue();
    void refresh(const PlayerState &state);
    void updateTime(qint64 position);
    qint64 sliderTime() const;

    App &app_;
    bool expanded_;
    PlayerState state_;
    QUrl pendingWaveform_;
    qint64 waveStart_ = 0;
    qint64 waveEnd_ = -1;
    qint64 displayedSecond_ = -1;
    qint64 previewMs_ = -1;
    QTimer *hold_;
    TransportButton *held_ = nullptr;
    QLabel *title_ = nullptr;
    QLabel *elapsed_;
    QLabel *total_;
    QToolButton *goLive_;
    QToolButton *sponsorAction_;
    QString sponsorActionText_;
    QSlider *volume_;
    WaveformSlider *timeline_;
    TransportButton *play_;
    TransportButton *previous_;
    TransportButton *next_;
    TransportButton *back_;
    TransportButton *forward_;
    TransportButton *mute_;
    TransportButton *repeat_;
    TransportButton *shuffle_;
    TransportButton *captions_;
    TransportButton *fullscreen_;
    TransportButton *pip_;
    TransportButton *sound_;
    TransportButton *queue_;
};

}
