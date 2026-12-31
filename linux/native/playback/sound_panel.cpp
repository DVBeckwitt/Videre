#include "sound_panel.h"
#include "engine.h"

#include <QBoxLayout>
#include <QCheckBox>
#include <QComboBox>
#include <QCryptographicHash>
#include <QDialogButtonBox>
#include <QDoubleSpinBox>
#include <QFormLayout>
#include <QLabel>
#include <QPushButton>
#include <QScopedValueRollback>
#include <QSignalBlocker>
#include <QSlider>
#include <QSpinBox>
#include <QTabWidget>

#include <cmath>

namespace videre {

namespace {
constexpr int settingsDelayMs = 300;
enum class Transition { Continuous, Pause, Fade, Crossfade, Gapless };

QString outputKey(const QString &name) {
    const auto hash = QCryptographicHash::hash(name.toUtf8(), QCryptographicHash::Sha256);
    return "playbackOutput." + QString::fromLatin1(hash.toHex());
}

bool localAlbumTrack(const MediaItem &item) {
    return !item.live && !item.extra["sponsorSegmentsRemoved"].toBool() && item.url.isLocalFile() &&
           item.url.authority().isEmpty() &&
           (item.kind == Kind::LocalAudio || (item.kind == Kind::Song && item.extra["downloaded"].toBool()));
}

QString albumArtist(const MediaItem &item) {
    return item.extra["albumArtist"].toString(item.author);
}
} // namespace

bool isAlbumQueue(const Items &queue) {
    if (queue.size() < 2 || queue.first().album.isEmpty())
        return false;
    const auto &first = queue.first();
    const auto artist = albumArtist(first);
    bool different = false;
    for (const auto &track : queue) {
        if (track.kind != Kind::LocalAudio || track.album != first.album || albumArtist(track) != artist)
            return false;
        if (track.id != first.id)
            different = true;
    }
    return different;
}

double replayScale(const MediaItem &item, ReplayGainMode mode, bool albumQueue, double taggedPreampDb,
                   double untaggedPreampDb) {
    const auto &data = item.extra;
    const bool album =
        (mode == ReplayGainMode::Album || (mode == ReplayGainMode::Contextual && albumQueue)) &&
        data["albumGainDb"].isDouble();
    const auto tag = data[album ? "albumGainDb" : "trackGainDb"];
    const bool tagged = mode != ReplayGainMode::Off && tag.isDouble();
    const auto preamp = qBound(-12., tagged ? taggedPreampDb : untaggedPreampDb, 12.);
    if (mode == ReplayGainMode::Off && preamp == 0.)
        return 1.;
    const auto trackPeak = data["trackPeak"].toDouble();
    const auto albumPeak = data["albumPeak"].toDouble();
    const auto peak =
        album ? qMax(trackPeak, albumPeak > 0 ? albumPeak : 1.) : (trackPeak > 0 ? trackPeak : 1.);
    const auto db = preamp + (tagged ? tag.toDouble() : 0.);
    return qMin(std::pow(10., db / 20.), qMin(1. / peak, 16.));
}

SoundPanel::SoundPanel(App &app, Engine &engine, QWidget *parent)
    : QDialog(parent), app_(app), engine_(&engine) {
    setObjectName("soundPanel");
    setWindowTitle(tr("Sound and speed"));
    resize(560, 390);
    saveTimer_.setSingleShot(true);
    saveTimer_.setInterval(settingsDelayMs);
    connect(&saveTimer_, &QTimer::timeout, this, &SoundPanel::writeSettings);

    auto *layout = new QVBoxLayout(this);
    tabs_ = new QTabWidget(this);
    layout->addWidget(tabs_);
    auto *playback = new QWidget(tabs_);
    auto *settings = new QFormLayout(playback);
    tabs_->addTab(playback, tr("Playback"));
    auto spin = [](QFormLayout *form, const QString &title, double min, double max, double step,
                   const QString &suffix) {
        auto *field = new QDoubleSpinBox(form->parentWidget());
        field->setRange(min, max);
        field->setSingleStep(step);
        field->setSuffix(suffix);
        field->setKeyboardTracking(false);
        form->addRow(title, field);
        return field;
    };
    speed_ = spin(settings, tr("Speed"), .1, 6., .05, QStringLiteral("×"));
    speed_->setObjectName("playbackSpeed");
    speed_->setValue(app.state().rate);
    connect(speed_, &QDoubleSpinBox::valueChanged, this,
            [this](double rate) { emit app_.rateRequested(rate); });
    connect(&app, &App::stateChanged, this, [this](const PlayerState &state) {
        if (qAbs(state.rate - speed_->value()) < .005)
            return;
        const QSignalBlocker blocker(speed_);
        speed_->setValue(state.rate);
    });
    pitch_ = new QSpinBox(playback);
    pitch_->setObjectName("playbackPitch");
    pitch_->setRange(-12, 12);
    pitch_->setSuffix(tr(" semitones"));
    settings->addRow(tr("Pitch"), pitch_);
    connect(pitch_, &QSpinBox::valueChanged, this, [this] {
        if (!reading_) {
            applyPitch();
            changed();
        }
    });

    output_ = new QComboBox(playback);
    output_->setObjectName("audioOutput");
    output_->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
    output_->setMinimumContentsLength(16);
    settings->addRow(tr("Audio output"), output_);
    connect(output_, &QComboBox::activated, this, [this](int index) {
        const auto device = output_->itemData(index).toString();
        recovery_.cancel();
        if (device == engine_->selectedAudioDevice())
            return;
        recovery_.reset();
        engine_->setAudioDevice(device);
        emit soundChanged();
    });
    connect(engine_, &Engine::devicesChanged, this, &SoundPanel::refreshDevices);
    connect(&app_, &App::pauseRequested, this, [this] {
        if (!pausingForDevice_)
            recovery_.cancel();
    });
    connect(&app_, &App::seekRequested, this, [this] { recovery_.cancel(); });
    connect(&app_, &App::stopRequested, this, [this] { recovery_.cancel(); });
    connect(&app_, &App::stateChanged, this, [this](const PlayerState &state) {
        if (!recovery_.pending().isEmpty() &&
            (state.casting || state.status != PlaybackStatus::Paused || state.muted || state.volume <= 0))
            recovery_.cancel();
    });
    connect(&app_.store(), &Store::settingChanged, this, [this](const QString &key) {
        if (key != "playbackPerformance")
            return;
        preferences_ = PlaybackPreferences::read(app_.store());
        engine_->setResources(preferences_.resources);
        if (!preferences_.resumeAfterReconnect)
            recovery_.cancel();
        emit soundChanged();
    });
    auto *hint =
        new QLabel(tr("Equalizer and level settings are saved separately for each output."), playback);
    hint->setWordWrap(true);
    settings->addRow(hint);

    silence_ = new QCheckBox(tr("Skip silence in audio"), playback);
    silence_->setObjectName("skipSilence");
    settings->addRow(silence_);
    connect(silence_, &QCheckBox::toggled, this, [this](bool enabled) {
        if (!reading_) {
            engine_->setSkipSilence(enabled);
            changed();
        }
    });
    pauseAtZero_ = new QCheckBox(tr("Pause music at zero volume"), playback);
    resumeOnRise_ = new QCheckBox(tr("Resume when volume rises"), playback);
    settings->addRow(pauseAtZero_);
    settings->addRow(resumeOnRise_);
    connect(pauseAtZero_, &QCheckBox::toggled, this, [this](bool enabled) {
        resumeOnRise_->setEnabled(enabled);
        if (!reading_)
            app_.store().setSetting("pauseAtZero", enabled);
    });
    connect(resumeOnRise_, &QCheckBox::toggled, this, [this](bool enabled) {
        if (!reading_)
            app_.store().setSetting("resumeOnRise", enabled);
    });

    transition_ = new QComboBox(playback);
    transition_->setObjectName("songTransition");
    transition_->addItems({tr("Play next immediately"), tr("Pause between songs"),
                           tr("Fade local songs in and out"), tr("Crossfade consecutive local songs"),
                           tr("Gapless local albums")});
    transition_->setToolTip(tr("Crossfade uses the system audio output and queue order. "
                               "Gapless playback requires matching audio formats and gain on consecutive local album tracks, "
                               "no equalizer, silence skipping or cue clips. Saved progress takes priority."));
    settings->addRow(tr("Song transitions"), transition_);
    transitionSeconds_ = new QSpinBox(playback);
    transitionSeconds_->setObjectName("transitionSeconds");
    transitionSeconds_->setRange(1, 10);
    transitionSeconds_->setSuffix(tr(" s"));
    settings->addRow(tr("Transition length"), transitionSeconds_);
    const auto changeTransition = [this] {
        if (!reading_) {
            applyTransition();
            changed();
        }
    };
    connect(transition_, &QComboBox::currentIndexChanged, this, changeTransition);
    connect(transitionSeconds_, &QSpinBox::valueChanged, this, changeTransition);

    auto *eq = new QWidget(tabs_);
    tabs_->addTab(eq, tr("Equalizer"));
    auto *eqLayout = new QVBoxLayout(eq);
    enableEq_ = new QCheckBox(tr("Enable equalizer"), eq);
    enableEq_->setObjectName("enableEqualizer");
    eqLayout->addWidget(enableEq_);
    auto *bandRow = new QHBoxLayout;
    bandRow->setSpacing(4);
    eqLayout->addLayout(bandRow, 1);
    for (const QString &label :
         QStringList{"31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"}) {
        auto *column = new QVBoxLayout;
        auto *slider = new QSlider(Qt::Vertical, eq);
        slider->setObjectName("band" + label);
        slider->setAccessibleName(tr("%1 Hz").arg(label));
        slider->setRange(-12, 12);
        slider->setPageStep(3);
        slider->setTickInterval(6);
        slider->setTickPosition(QSlider::TicksBothSides);
        auto *gain = new QLabel("0", eq);
        gain->setAlignment(Qt::AlignCenter);
        auto *frequency = new QLabel(label, eq);
        frequency->setAlignment(Qt::AlignCenter);
        column->addWidget(gain);
        column->addWidget(slider, 1, Qt::AlignHCenter);
        column->addWidget(frequency);
        bandRow->addLayout(column, 1);
        bands_.append(slider);
        connect(slider, &QSlider::valueChanged, this, [this, gain](int value) {
            gain->setText(QString::number(value));
            if (!reading_) {
                applyEq();
                changed();
            }
        });
    }
    connect(enableEq_, &QCheckBox::toggled, this, [this] {
        if (!reading_) {
            applyEq();
            changed();
        }
    });
    auto *bottom = new QHBoxLayout;
    bottom->addWidget(new QLabel(tr("Gain in dB · Frequency in Hz"), eq));
    bottom->addStretch();
    auto *flat = new QPushButton(tr("Reset bands"), eq);
    bottom->addWidget(flat);
    eqLayout->addLayout(bottom);
    connect(flat, &QPushButton::clicked, this, [this] {
        reading_ = true;
        for (auto *band : std::as_const(bands_))
            band->setValue(0);
        reading_ = false;
        applyEq();
        changed();
    });

    timing_ = new QWidget(tabs_);
    tabs_->addTab(timing_, tr("Levels and timing"));
    auto *levelsLayout = new QFormLayout(timing_);
    replay_ = new QComboBox(timing_);
    replay_->setObjectName("replayGain");
    replay_->addItems({tr("Off"), tr("Track"), tr("Album"), tr("Album for whole-album queues")});
    levelsLayout->addRow(tr("ReplayGain"), replay_);
    preamp_ = spin(levelsLayout, tr("Tagged preamp"), -12, 12, .5, tr(" dB"));
    untagged_ = spin(levelsLayout, tr("Untagged preamp"), -12, 12, .5, tr(" dB"));
    preamp_->setObjectName("taggedPreamp");
    untagged_->setObjectName("untaggedPreamp");
    untagged_->setToolTip(
        tr("Also used with ReplayGain off. Positive gain is limited to avoid clipping."));
    audioDelay_ = spin(levelsLayout, tr("Audio delay"), -10, 10, .05, tr(" s"));
    subDelay_ = spin(levelsLayout, tr("Subtitle delay"), -60, 60, .1, tr(" s"));
    subSize_ = spin(levelsLayout, tr("Subtitle scale"), .25, 4, .1, QStringLiteral("×"));
    connect(replay_, &QComboBox::currentIndexChanged, this, [this] {
        if (!reading_) {
            applyGain();
            changed();
        }
    });
    for (auto *control : {preamp_, untagged_})
        connect(control, &QDoubleSpinBox::valueChanged, this, [this] {
            if (!reading_) {
                applyGain();
                changed();
            }
        });
    connect(&app_, &App::queueChanged, this, [this] {
        if (ReplayGainMode(replay_->currentIndex()) == ReplayGainMode::Contextual) {
            applyGain();
            emit soundChanged();
        }
    });
    connect(subDelay_, &QDoubleSpinBox::valueChanged, this,
            [this](double seconds) { engine_->setSubtitleDelay(seconds); });
    connect(audioDelay_, &QDoubleSpinBox::valueChanged, this,
            [this](double seconds) { engine_->setAudioDelay(seconds); });
    connect(subSize_, &QDoubleSpinBox::valueChanged, this, [this](double scale) {
        if (!reading_) {
            engine_->setSubtitleScale(scale);
            changed();
        }
    });
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Close, this);
    layout->addWidget(buttons);
    connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::accept);
    connect(this, &QDialog::finished, this, &SoundPanel::save);
    readSettings();
    refreshDevices();
}

void SoundPanel::attachEngine(Engine &engine) {
    disconnect(engine_, &Engine::devicesChanged, this, &SoundPanel::refreshDevices);
    engine_ = &engine;
    recovery_.reset();
    engine_->setResources(preferences_.resources);
    connect(engine_, &Engine::devicesChanged, this, &SoundPanel::refreshDevices);
    refreshDevices();
}

void SoundPanel::selectTiming() {
    tabs_->setCurrentWidget(timing_);
    subDelay_->setFocus();
}

void SoundPanel::applyPitch() {
    engine_->setPitch(std::exp2(pitch_->value() / 12.0));
}

void SoundPanel::applyGain() {
    preamp_->setEnabled(ReplayGainMode(replay_->currentIndex()) != ReplayGainMode::Off);
    engine_->setReplayGain(gainFor(item_));
}

double SoundPanel::gainFor(const MediaItem &item) const {
    const auto mode = ReplayGainMode(replay_->currentIndex());
    const bool album = mode == ReplayGainMode::Contextual && isAlbumQueue(app_.queue());
    return replayScale(item, mode, album, preamp_->value(), untagged_->value());
}

void SoundPanel::applyTransition() {
    const auto mode = Transition(transition_->currentIndex());
    transitionSeconds_->setEnabled(mode == Transition::Pause || mode == Transition::Fade ||
                                   mode == Transition::Crossfade);
    const bool fade = (mode == Transition::Fade || mode == Transition::Crossfade) &&
                      (item_.kind == Kind::Song || item_.kind == Kind::LocalAudio);
    engine_->setFade(fade ? transitionSeconds_->value() * 1000 : 0, qMax<qint64>(0, item_.durationMs));
}

int SoundPanel::pauseAfterMs() const {
    if (Transition(transition_->currentIndex()) != Transition::Pause ||
        (item_.kind != Kind::Song && item_.kind != Kind::LocalAudio))
        return 0;
    return transitionSeconds_->value() * 1000;
}

int SoundPanel::crossfadeMs() const {
    if (Transition(transition_->currentIndex()) != Transition::Crossfade || previousDevice_ != "auto" ||
        output_->currentData().toString() != "auto")
        return 0;
    return transitionSeconds_->value() * 1000;
}

bool SoundPanel::gaplessFor(const MediaItem &next) const {
    if (Transition(transition_->currentIndex()) != Transition::Gapless || silence_->isChecked() ||
        enableEq_->isChecked() || !localAlbumTrack(item_) || !localAlbumTrack(next) ||
        item_.extra["downloaded"].toBool() != next.extra["downloaded"].toBool() ||
        item_.album.isEmpty() || item_.album != next.album || albumArtist(item_) != albumArtist(next))
        return false;
    for (const auto *track : {&item_, &next})
        if (track->extra.contains("cuePath") || track->extra.contains("cueStartUs") ||
            track->extra.contains("cueEndUs"))
            return false;
    return qFuzzyCompare(gainFor(item_), gainFor(next));
}

void SoundPanel::configureNext(Engine &next, const MediaItem &item) const {
    next.setResources(preferences_.resources);
    next.setSubtitleScale(subSize_->value());
    next.setPitch(std::exp2(pitch_->value() / 12.0));
    next.setEqualizer(equalizerGains());
    next.setReplayGain(gainFor(item));
    next.setSkipSilence(silence_->isChecked());
    next.setFade(crossfadeMs(), item.durationMs);
}

QVector<double> SoundPanel::equalizerGains() const {
    QVector<double> gains;
    for (auto *band : bands_)
        gains.append(enableEq_->isChecked() ? band->value() : 0.);
    return gains;
}

void SoundPanel::applyEq() {
    for (auto *band : std::as_const(bands_))
        band->setEnabled(enableEq_->isChecked());
    engine_->setEqualizer(equalizerGains());
}

void SoundPanel::refreshDevices() {
    const auto current = engine_->selectedAudioDevice();
    output_->clear();
    output_->addItem(tr("System default"), "auto");
    QStringList available;
    for (const auto &device : engine_->audioDevices()) {
        if (!device.name.contains('/') || output_->findData(device.name) >= 0)
            continue;
        const auto description = device.description.isEmpty() ? device.name : device.description;
        available.append(device.name);
        output_->addItem(description, device.name);
        output_->setItemData(output_->count() - 1, device.name, Qt::ToolTipRole);
    }
    const int index = output_->findData(current);
    const auto action = recovery_.update(current, available, app_.state(), preferences_.resumeAfterReconnect);
    if (action == OutputRecovery::Action::Lost) {
        const auto &state = app_.state();
        if (!state.casting && (state.status == PlaybackStatus::Playing || state.status == PlaybackStatus::Loading)) {
            QScopedValueRollback<bool> guard(pausingForDevice_, true);
            emit app_.pauseRequested(true);
        }
        engine_->setAudioDevice("auto");
        app_.notice(tr("Audio output disconnected. Switched to system default."));
    } else if (action == OutputRecovery::Action::Select) {
        engine_->setAudioDevice(recovery_.pending());
    }
    const auto selected = index < 0 ? QStringLiteral("auto") : current;
    if (selected != previousDevice_) {
        save();
        previousDevice_ = selected;
        readSettings();
    }
    output_->setCurrentIndex(qMax(0, index));
    if (action == OutputRecovery::Action::Resume)
        emit app_.pauseRequested(false);
}

void SoundPanel::setItem(const MediaItem &item) {
    recovery_.cancel();
    item_ = item;
    audioDelay_->setValue(0);
    subDelay_->setValue(0);
    applyGain();
    applyTransition();
}

void SoundPanel::changed() {
    saveTimer_.start();
    emit soundChanged();
}

void SoundPanel::save() {
    if (saveTimer_.isActive()) {
        saveTimer_.stop();
        writeSettings();
    }
}

void SoundPanel::refreshProfile() {
    recovery_.reset();
    item_ = {};
    previousDevice_ = "auto";
    engine_->setAudioDevice("auto");
    readSettings();
}

void SoundPanel::readSettings() {
    reading_ = true;
    const auto &store = app_.store();
    preferences_ = PlaybackPreferences::read(store);
    engine_->setResources(preferences_.resources);
    pauseAtZero_->setChecked(store.setting("pauseAtZero", false).toBool());
    resumeOnRise_->setChecked(store.setting("resumeOnRise", false).toBool());
    resumeOnRise_->setEnabled(pauseAtZero_->isChecked());
    const auto values = store.setting("playbackSound").toMap();
    pitch_->setValue(values.value("pitch", 0).toInt());
    subSize_->setValue(values.value("subtitleScale", 1.).toDouble());
    silence_->setChecked(values.value("skipSilence", false).toBool());
    transition_->setCurrentIndex(
        qBound(0, values.value("transition", 0).toInt(), transition_->count() - 1));
    transitionSeconds_->setValue(values.value("transitionSeconds", 3).toInt());
    const auto preset =
        previousDevice_ == "auto" ? values : store.setting(outputKey(previousDevice_), values).toMap();
    enableEq_->setChecked(preset.value("enableEq", false).toBool());
    const auto gains = preset.value("bands").toList();
    for (qsizetype i = 0; i < bands_.size(); ++i)
        bands_[i]->setValue(gains.value(i).toInt());
    replay_->setCurrentIndex(qBound(0, preset.value("replayGain", 0).toInt(), replay_->count() - 1));
    preamp_->setValue(preset.value("preamp", 0.).toDouble());
    untagged_->setValue(preset.value("untagged", 0.).toDouble());
    reading_ = false;
    engine_->setSkipSilence(silence_->isChecked());
    engine_->setSubtitleScale(subSize_->value());
    applyPitch();
    applyEq();
    applyGain();
    applyTransition();
}

void SoundPanel::writeSettings() {
    QVariantList gains;
    for (auto *band : std::as_const(bands_))
        gains.append(band->value());
    const QVariantMap preset{{"enableEq", enableEq_->isChecked()},
                             {"bands", gains},
                             {"replayGain", replay_->currentIndex()},
                             {"preamp", preamp_->value()},
                             {"untagged", untagged_->value()}};
    auto values = preset;
    if (previousDevice_ != "auto") {
        app_.store().setSetting(outputKey(previousDevice_), preset);
        values = app_.store().setting("playbackSound").toMap();
    }
    values.insert("pitch", pitch_->value());
    values.insert("subtitleScale", subSize_->value());
    values.insert("skipSilence", silence_->isChecked());
    values.insert("transition", transition_->currentIndex());
    values.insert("transitionSeconds", transitionSeconds_->value());
    app_.store().setSetting("playbackSound", values);
}

} // namespace videre
