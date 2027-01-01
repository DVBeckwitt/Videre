#pragma once

#include "core/models.h"
#include <QList>
#include <QObject>
#include <QString>
#include <QUrl>
#include <QVector>
#include <array>
#include <memory>

namespace videre {

class VideoSurface;

struct Track {
    int id;
    QString title;
    bool selected;
};

struct AudioDevice {
    QString name;
    QString description;
};

struct PlaybackResources {
    int cacheSeconds = 30;
    int cacheMiB = 32;
    int decoderThreads = 0;
    bool hardwareDecoding = true;
};

struct Chapter {
    QString title;
    qint64 positionMs;
};

class Engine final : public QObject {
    Q_OBJECT

public:
    static constexpr std::array<double, 10> equalizerFrequencies{
        31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};

    explicit Engine(VideoSurface *surface, QObject *parent = nullptr);
    ~Engine() override;
    static void retireAudio(std::unique_ptr<Engine> retired);

    void open(const QUrl &url, bool audioOnly, qint64 positionMs = 0, bool autoplay = true,
              const QUrl &audioUrl = {}, qint64 clipEndMs = -1, qint64 clipStartMs = 0,
              const Headers &headers = {}, bool leasedHls = false, bool live = false);
    void openVideoOnly(const QUrl &url, qint64 positionMs = 0);
    [[nodiscard]] bool queueNextAudio(const QUrl &url);
    void cancelNextAudio();
    [[nodiscard]] bool adoptNextAudio();
    void setResources(const PlaybackResources &resources);
    void play();
    void pause();
    void stop();
    void seek(qint64 ms);
    void setVolume(int percent);
    void setVolumeGain(double linear);
    [[nodiscard]] double effectiveVolume() const;
    void setSpeed(double factor);
    void setPitch(double factor);
    void setEqualizer(const QVector<double> &gains);
    void setSkipSilence(bool enabled);
    void setSoundEffects(bool stableVolume, bool voiceBoost);
    void setReplayGain(double linear);
    void setFade(qint64 durationMs, qint64 lengthMs);
    void setAudioDevice(const QString &name);
    void setVideoTrack(int id);
    void setAudioTrack(int id);
    void setSubtitleTrack(int id);
    void addSubtitle(const QUrl &url);
    void setSubtitleDelay(double seconds);
    void setSubtitleScale(double factor);
    void setSubtitleBackground(bool enabled);
    void setAudioDelay(double seconds);

    [[nodiscard]] QList<Track> videoTracks() const;
    [[nodiscard]] QList<Track> audioTracks() const;
    [[nodiscard]] QList<Track> subtitleTracks() const;
    [[nodiscard]] QList<Chapter> chapters() const;
    [[nodiscard]] QList<AudioDevice> audioDevices() const;
    [[nodiscard]] QString selectedAudioDevice() const;

signals:
    void positionChanged(qint64 ms);
    void bufferedChanged(qint64 ms);
    void seekableChanged(bool seekable);
    void durationChanged(qint64 ms);
    void playingChanged(bool playing);
    void bufferingChanged(bool buffering);
    void fileLoaded();
    void ended();
    void warning(const QString &message);
    void error(const QString &message);
    void tracksChanged();
    void devicesChanged();

private:
    enum class Mode { Audio, Video, VideoOnly };
    void openMedia(const QUrl &url, Mode mode, qint64 positionMs, bool autoplay, const QUrl &audioUrl,
                   qint64 clipEndMs, qint64 clipStartMs, const Headers &headers, bool leasedHls, bool live);

    class Backend;
    std::unique_ptr<Backend> backend;
};

}
