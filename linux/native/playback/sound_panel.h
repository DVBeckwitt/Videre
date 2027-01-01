#pragma once

#include "core/app.h"
#include "output_recovery.h"
#include "performance.h"
#include <QDialog>
#include <QTimer>

class QDoubleSpinBox;
class QTabWidget;
class QSpinBox;
class QSlider;
class QComboBox;
class QCheckBox;

namespace videre {

class Engine;

enum class ReplayGainMode { Off, Track, Album, Contextual };

bool isAlbumQueue(const Items &queue);
double replayScale(const MediaItem &item, ReplayGainMode mode, bool albumQueue, double taggedPreampDb,
                   double untaggedPreampDb);

class SoundPanel final : public QDialog {
    Q_OBJECT
public:
    SoundPanel(App &app, Engine &engine, QWidget *parent);
    void attachEngine(Engine &engine);
    void setItem(const MediaItem &item);
    void save();
    void selectTiming();
    bool stableVolume() const;
    void setStableVolume(bool enabled);
    bool voiceBoost() const;
    void setVoiceBoost(bool enabled);
    int pauseAfterMs() const;
    int crossfadeMs() const;
    bool gaplessFor(const MediaItem &next) const;
    void configureNext(Engine &next, const MediaItem &item) const;
    void refreshProfile();

signals:
    void soundChanged();

private:
    void refreshDevices();
    void applyGain();
    double volumeGain(const MediaItem &item) const;
    double gainFor(const MediaItem &item) const;
    QVector<double> equalizerGains() const;
    void applyTransition();
    enum class EqualizerPreset { Flat, Bass, Treble };
    void applyPreset(EqualizerPreset preset);
    void applyEq();
    void applyPitch();
    void changed();
    void readSettings();
    void writeSettings();

    App &app_;
    Engine *engine_;
    MediaItem item_;
    QTimer saveTimer_;
    QTabWidget *tabs_;
    QWidget *timing_;
    QSlider *musicVolume_;
    QDoubleSpinBox *speed_;
    QSpinBox *pitch_;
    QDoubleSpinBox *subDelay_;
    QDoubleSpinBox *subSize_;
    QDoubleSpinBox *audioDelay_;
    QDoubleSpinBox *preamp_;
    QDoubleSpinBox *untagged_;
    QComboBox *replay_;
    QCheckBox *silence_;
    QCheckBox *stableVolume_;
    QCheckBox *voiceBoost_;
    QCheckBox *enableEq_;
    QComboBox *output_;
    QComboBox *transition_;
    QSpinBox *transitionSeconds_;
    QCheckBox *pauseAtZero_;
    QCheckBox *resumeOnRise_;
    QVector<QSlider *> bands_;
    PlaybackPreferences preferences_;
    OutputRecovery recovery_;
    bool pausingForDevice_ = false;
    bool reading_ = false;
    QString previousDevice_ = QStringLiteral("auto");
};

} // namespace videre
