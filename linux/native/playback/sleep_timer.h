#pragma once

#include "core/models.h"
#include <QObject>
#include <QTimer>

namespace videre {

class PlaybackSleepTimer final : public QObject {
    Q_OBJECT
public:
    explicit PlaybackSleepTimer(QObject *parent = nullptr);

    void startTime(int minutes, bool finishSong, bool fade, bool stopPlayback);
    void startTracks(int count, bool fade);
    void atEnd(bool fade);
    void cancel();
    void update(const PlayerState &state);
    bool finished(const MediaItem &item);
    void changedTrack();
    void acknowledgePause();

    bool active() const;
    int remainingMs() const;
    int tracks() const { return tracks_; }
    bool endsHere() const;
    double gain() const { return gain_; }
    int mpvVolume(const PlayerState &state) const;

signals:
    void gainChanged(double linear);
    void expired(bool stopPlayback);
    void endArmed();

private slots:
    void timeout();

private:
    enum class Mode { Off, Time, Tracks, End, AwaitingPause };

    void armEnd(bool fade);
    void updateTimeFade();
    void setGain(double gain);

    QTimer deadline_;
    QTimer fadeTick_;
    Mode mode_ = Mode::Off;
    int tracks_ = 0;
    bool awaitingTrack_ = false;
    bool fade_ = false;
    bool finishSong_ = false;
    bool stopPlayback_ = false;
    bool music_ = false;
    bool playing_ = false;
    qint64 remainingTrackMs_ = 0;
    qint64 initialRemainingMs_ = 0;
    double gain_ = 1;
};

}
