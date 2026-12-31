#pragma once

#include "core/app.h"
#include <QElapsedTimer>
#include <QTimer>
#include <QWidget>

class QMenu;

namespace videre {

class Engine;
class PlaybackSources;
class VideoSurface;

class PairedVideo final : public QWidget {
    Q_OBJECT
public:
    explicit PairedVideo(App &app, QWidget *parent = nullptr);
    ~PairedVideo() override;
    bool showing() const { return bool(engine_); }
    void addToMenu(QMenu *menu);

signals:
    void showingChanged(bool showing);
    void seekPreviewChanged(qint64 positionMs);

protected:
    void hideEvent(QHideEvent *event) override;

private:
    std::optional<MediaItem> recording() const;
    void open();
    void stop();
    void unavailable();
    void observe(const PlayerState &state);
    void synchronize(bool seek = false);
    qint64 target() const;
    qint64 bounded(qint64 position) const;

    App &app_;
    PlaybackSources &sources_;
    VideoSurface *surface_;
    Source video_;
    std::unique_ptr<Engine> engine_;
    QTimer start_;
    QElapsedTimer songSample_;
    QElapsedTimer frameSample_;
    QElapsedTimer lastCorrection_;
    qint64 offset_ = 0;
    qint64 duration_ = 0;
    qint64 songMs_ = 0;
    qint64 frameMs_ = 0;
    double songRate_ = 1;
    double videoRate_ = 1;
    bool running_ = false;
    bool playing_ = false;
    bool ready_ = false;
    bool seekPending_ = false;
};

}
