#pragma once

#include "core/app.h"
#include <QMap>
#include <QWidget>

class QHBoxLayout;
class QSlider;
class QTimer;
class QToolButton;
class QLabel;

namespace videre {

struct Chapter;
class TransportButton;
class WaveformSlider;

class PlaybackTransport final : public QWidget {
    Q_OBJECT
public:
    PlaybackTransport(App &app, bool expanded, QWidget *parent = nullptr);
    void setSeekPreview(qint64 positionMs);
    void setVideoDetached(bool detached, bool fullscreen = true);
    void setChapters(const QList<Chapter> &entries);
    void setTimelineUpdatesEnabled(bool enabled) {
        if (videoTimeline_)
            videoTimeline_->setUpdatesEnabled(enabled);
    }
    void setClip(const Source &source, qint64 start, qint64 end);
    void setSponsorAction(const QString &action, const QString &category = {});
    bool canUseTranscript() const;
    static bool usesVideoLayout(const PlayerState &state);

signals:
    void optionsRequested(QWidget *anchor);
    void captionsRequested(QWidget *anchor);
    void copyTranscriptRequested();
    void transcriptAvailabilityChanged(bool available);
    void soundRequested();
    void fullscreenRequested();
    void pipRequested();
    void sponsorActionRequested();

protected:
    bool eventFilter(QObject *object, QEvent *event) override;
    void paintEvent(QPaintEvent *event) override;
    void resizeEvent(QResizeEvent *event) override;

private:
    void updateLayout();
    void updateWatchStyle(bool video);
    void arrangeWatchControls();
    void updateChapter(qint64 position);
    void updateTrackButtons();
    void cancelTrackPress();
    void cancelScrub();
    bool canHoldSeek() const;
    bool canDownload() const;
    void updateSeekButtons();
    void refreshQueue();
    void refresh(const PlayerState &state);
    void updateTime(qint64 position);
    qint64 sliderTime() const;

    App &app_;
    bool expanded_;
    bool detached_ = false;
    bool fullscreenActive_ = false;
    bool videoStyle_ = false;
    bool compactVideo_ = false;
    PlayerState state_;
    qint64 displayedSecond_ = -1;
    qint64 remainingSecond_ = -1;
    qint64 previewMs_ = -1;
    QTimer *hold_;
    TransportButton *held_ = nullptr;
    QLabel *title_ = nullptr;
    QLabel *elapsed_;
    QLabel *total_;
    QLabel *separator_ = nullptr;
    QLabel *remaining_ = nullptr;
    QLabel *chapter_ = nullptr;
    QMap<qint64, QString> chapters_;
    QToolButton *goLive_;
    QToolButton *sponsorAction_;
    QString sponsorActionText_;
    QSlider *volume_;
    WaveformSlider *timeline_;
    QWidget *videoTimeline_ = nullptr;
    QHBoxLayout *timelineRow_;
    QHBoxLayout *buttonRow_;
    QList<TransportButton *> buttons_;
    TransportButton *play_;
    TransportButton *previous_;
    TransportButton *next_;
    TransportButton *back_;
    TransportButton *forward_;
    TransportButton *mute_;
    TransportButton *repeat_;
    TransportButton *shuffle_;
    TransportButton *captions_;
    TransportButton *copyTranscript_;
    TransportButton *showTranscript_;
    TransportButton *download_;
    TransportButton *options_;
    TransportButton *theater_;
    TransportButton *fullscreen_;
    TransportButton *pip_;
    TransportButton *sound_;
    TransportButton *queue_;
};

}
