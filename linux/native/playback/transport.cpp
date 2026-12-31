#include "transport.h"
#include "core/sources.h"
#include "transport_button.h"
#include "waveform_slider.h"

#include <QBoxLayout>
#include <QGuiApplication>
#include <QLabel>
#include <QMouseEvent>
#include <QStyleHints>
#include <QTimer>
#include <QSignalBlocker>
#include <QTextDocument>

#include <limits>

namespace videre {

using Button = TransportButton;

namespace {
class MiniLyrics final : public QLabel {
public:
    MiniLyrics(App &app, QWidget &bar, QHBoxLayout &timeline)
        : QLabel(&bar), app_(app), bar_(bar), timeline_(timeline) {
        setObjectName("miniPlayerLyric");
        setTextFormat(Qt::PlainText);
        setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        hide();
        bar_.installEventFilter(this);
        connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "miniPlayerLyrics" || key == "incognito")
                configure();
        });
        connect(&app.store(), &Store::profileAboutToChange, this, [this] {
            enabled_ = false;
            updateVisibility();
        });
        connect(&app.store(), &Store::profileChanged, this, &MiniLyrics::configure);
        connect(&app_, &App::stopRequested, this, &MiniLyrics::reset);
        connect(&app_, &App::stateChanged, this, [this](const PlayerState &state) {
            if (state.casting != casting_) {
                casting_ = state.casting;
                updateVisibility();
            }
            if (!isHidden() && (!eligible(state) || key_ != state.item.key()))
                reset();
        });
        connect(&PlaybackSources::forApp(app_), &PlaybackSources::lyricLineChanged, this,
                [this](const QString &key, const QString &line) {
            const auto &state = app_.state();
            if (!available_ || !eligible(state) || key != state.item.key())
                return;
            const auto text = line.simplified();
            if (text.isEmpty())
                return reset();
            key_ = key;
            setText(text);
            show();
        });
        configure();
    }

private:
    static bool eligible(const PlayerState &state) {
        return !state.casting && !state.item.extra["sponsorSegmentsRemoved"].toBool() &&
               (state.item.kind == Kind::Song || state.item.kind == Kind::LocalAudio) &&
               (state.status == PlaybackStatus::Playing || state.status == PlaybackStatus::Paused);
    }

    void reset() {
        key_.clear();
        clear();
        hide();
    }

    void configure() {
        casting_ = app_.state().casting;
        enabled_ = app_.store().setting("miniPlayerLyrics", false).toBool() &&
                   !app_.store().setting("incognito", false).toBool();
        updateVisibility();
    }

    bool fits() const {
        const auto margins = bar_.layout()->contentsMargins();
        const int height = bar_.height() - margins.top() - margins.bottom() - timeline_.sizeHint().height();
        return height >= 2 * bar_.fontMetrics().height();
    }

    void updateVisibility(bool hidden = false) {
        const bool visible = !hidden && enabled_ && !casting_ && bar_.isVisible() &&
                             !bar_.window()->isMinimized() && bar_.width() >= 640 && fits();
        if (available_ == visible)
            return;
        available_ = visible;
        if (!visible)
            reset();
        emit app_.windowRequested(visible ? "mini-lyrics-show" : "mini-lyrics-hide");
    }

    bool eventFilter(QObject *watched, QEvent *event) override {
        if (watched == &bar_) {
            switch (event->type()) {
            case QEvent::Show:
            case QEvent::Hide:
            case QEvent::WindowStateChange:
            case QEvent::Resize:
            case QEvent::FontChange:
            case QEvent::StyleChange:
                updateVisibility(event->type() == QEvent::Hide);
                break;
            default:
                break;
            }
        }
        return false;
    }

    App &app_;
    QWidget &bar_;
    QHBoxLayout &timeline_;
    QString key_;
    bool enabled_ = false;
    bool available_ = false;
    bool casting_ = false;
};
}


PlaybackTransport::PlaybackTransport(App &app, bool expanded, QWidget *parent)
    : QWidget(parent), app_(app), expanded_(expanded), hold_(new QTimer(this)) {
    setObjectName(expanded ? "playerControls" : "transportBar");
    setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
    if (!expanded)
        setFixedHeight(82);
    auto *layout = new QVBoxLayout(this);
    layout->setSizeConstraint(QLayout::SetNoConstraint);
    setMinimumWidth(210);
    layout->setContentsMargins(8, 2, 8, 6);
    layout->setSpacing(0);
    auto *timeline = new QHBoxLayout;
    elapsed_ = new QLabel(this);
    total_ = new QLabel(this);
    elapsed_->setObjectName("elapsedTime");
    total_->setObjectName("duration");
    timeline_ = new WaveformSlider(this);
    timeline_->setObjectName(expanded ? "playerSeek" : "transportSeek");
    timeline_->setAccessibleName(tr("Seek"));
    timeline_->setFixedHeight(expanded ? 48 : 24);
    timeline_->setFocusPolicy(Qt::StrongFocus);
    timeline->addWidget(elapsed_);
    timeline->addWidget(timeline_, 1);
    timeline->addWidget(total_);
    goLive_ = new QToolButton(this);
    goLive_->setObjectName("goLive");
    goLive_->setText(tr("LIVE"));
    goLive_->setAccessibleName(tr("Return to live"));
    goLive_->setToolTip(goLive_->accessibleName());
    goLive_->setAutoRaise(true);
    timeline->addWidget(goLive_);
    connect(goLive_, &QToolButton::clicked, this, [this] {
        if (!state_.item.live || !state_.seekable || state_.durationMs <= 0)
            return;
        emit app_.seekRequested(state_.durationMs);
        if (state_.status == PlaybackStatus::Paused)
            emit app_.pauseRequested(false);
    });
    sponsorAction_ = new QToolButton(this);
    sponsorAction_->setObjectName("sponsorAction");
    sponsorAction_->setFocusPolicy(Qt::StrongFocus);
    sponsorAction_->hide();
    timeline->addWidget(sponsorAction_);
    connect(sponsorAction_, &QToolButton::clicked, this, &PlaybackTransport::sponsorActionRequested);
    layout->addLayout(timeline);

    auto *row = new QHBoxLayout;
    row->setSpacing(2);
    layout->addLayout(row);
    const int small = expanded ? 36 : 32;
    auto button = [this, row, small](Button::Icon icon, const QString &name, int size = 0) {
        auto *item = new Button(icon, name, this, size ? size : small);
        row->addWidget(item);
        return item;
    };

    if (!expanded) {
        auto *expand = button(Button::Expand, tr("Open player"));
        expand->setObjectName("expandPlayer");
        connect(expand, &Button::clicked, this, [this] { app_.navigate(Page::Player); });
        title_ = new QLabel(this);
        title_->setTextFormat(Qt::PlainText);
        title_->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        auto *labels = new QVBoxLayout;
        labels->setSpacing(0);
        labels->addWidget(title_);
        labels->addWidget(new MiniLyrics(app, *this, *timeline));
        row->addLayout(labels, 3);
    } else {
        row->addStretch();
    }
    shuffle_ = button(Button::Shuffle, tr("Shuffle"));
    shuffle_->setCheckable(true);
    previous_ = button(Button::Previous, tr("Previous"));
    back_ = button(Button::Rewind, tr("Back 10 seconds"));
    play_ = button(Button::Play, tr("Play"), expanded ? 54 : 46);
    play_->setObjectName(expanded ? "playerPlay" : "transportPlay");
    play_->setEmphasized(true);
    forward_ = button(Button::Forward, tr("Forward 10 seconds"));
    next_ = button(Button::Next, tr("Next"));
    previous_->setObjectName("previousTrack");
    next_->setObjectName("nextTrack");
    back_->setObjectName("backwardSeek");
    forward_->setObjectName("forwardSeek");
    previous_->installEventFilter(this);
    next_->installEventFilter(this);
    hold_->setSingleShot(true);
    hold_->setTimerType(Qt::PreciseTimer);
    connect(hold_, &QTimer::timeout, this, [this] {
        if (!held_ || !held_->isDown() || !canHoldSeek())
            return;
        held_->setDown(false);
        seekStep(held_ == next_);
    });
    connect(&app, &App::playRequested, this, &PlaybackTransport::cancelTrackPress);
    connect(&app, &App::stopRequested, this, &PlaybackTransport::cancelTrackPress);
    connect(&app.store(), &Store::profileAboutToChange, this, &PlaybackTransport::cancelTrackPress);
    repeat_ = button(Button::Repeat, tr("Repeat off"));
    repeat_->setCheckable(true);
    row->addStretch();
    mute_ = button(Button::High, tr("Mute"));
    volume_ = new QSlider(Qt::Horizontal, this);
    volume_->setRange(0, 100);
    volume_->setMinimumWidth(60);
    volume_->setMaximumWidth(110);
    volume_->setAccessibleName(tr("Volume"));
    volume_->setObjectName(expanded ? "playerVolume" : "transportVolume");
    row->addWidget(volume_, 1);
    captions_ = button(Button::Captions, tr("Subtitles"));
    sound_ = button(Button::Sound, tr("Sound and speed"));
    sound_->setObjectName("audioSettings");
    queue_ = button(Button::Queue, tr("Queue"));
    auto *options = button(Button::Options, tr("Playback options"));
    options->setObjectName("playbackOptions");
    pip_ = button(Button::PictureInPicture, tr("Picture in picture"));
    fullscreen_ = button(Button::Fullscreen, tr("Fullscreen video"));

    connect(timeline_, &QSlider::sliderPressed, this, [this] { previewMs_ = -1; });
    connect(timeline_, &QSlider::sliderMoved, this, [this] { updateTime(sliderTime()); });
    connect(timeline_, &QSlider::sliderReleased, this, [this] {
        if (state_.seekable)
            emit app_.seekRequested(sliderTime());
    });
    connect(timeline_, &QSlider::valueChanged, this, [this] {
        if (!timeline_->isSliderDown() && state_.seekable)
            emit app_.seekRequested(sliderTime());
    });
    connect(previous_, &Button::clicked, &app, &App::previous);
    connect(next_, &Button::clicked, &app, &App::next);
    connect(play_, &Button::clicked, &app, &App::toggle);
    connect(back_, &Button::clicked, this, [this] { seekStep(false); });
    connect(forward_, &Button::clicked, this, [this] { seekStep(true); });
    connect(shuffle_, &Button::clicked, &app, &App::setShuffle);
    connect(repeat_, &Button::clicked, this, [this] {
        const auto mode = app_.repeat();
        app_.setRepeat(mode == Repeat::None  ? Repeat::All
                       : mode == Repeat::All ? Repeat::One
                                             : Repeat::None);
    });
    connect(mute_, &Button::clicked, this,
            [this] { emit app_.muteRequested(!state_.muted && state_.volume > 0); });
    connect(volume_, &QSlider::valueChanged, this,
            [this](int level) { emit app_.volumeRequested(level / 100.0); });
    connect(queue_, &Button::clicked, this, [this] { emit app_.windowRequested("queue"); });
    connect(sound_, &Button::clicked, this, &PlaybackTransport::soundRequested);
    connect(options, &Button::clicked, this, [this, options] { emit optionsRequested(options); });
    connect(captions_, &Button::clicked, this, [this] { emit captionsRequested(captions_); });
    connect(fullscreen_, &Button::clicked, this, &PlaybackTransport::fullscreenRequested);
    connect(pip_, &Button::clicked, this, &PlaybackTransport::pipRequested);
    connect(&app, &App::stateChanged, this, &PlaybackTransport::refresh);
    connect(&app, &App::queueChanged, this, &PlaybackTransport::refreshQueue);
    refresh(app.state());
    refreshQueue();
}

void PlaybackTransport::setClip(const Source &source, qint64 start, qint64 end) {
    if (!expanded_)
        return;
    pendingWaveform_.clear();
    if (!source.item.isAudio() || !source.url.isLocalFile()) {
        timeline_->setSource({});
    } else if (isVisible()) {
        timeline_->setSource(source.url, start, end, app_.store().profileId());
    } else {
        timeline_->setSource({});
        pendingWaveform_ = source.url;
        waveStart_ = start;
        waveEnd_ = end;
    }
}

void PlaybackTransport::setSponsorAction(const QString &action, const QString &category) {
    if (action.isEmpty()) {
        sponsorAction_->hide();
        return;
    }
    const auto label = category.isEmpty() ? action : tr("%1 · %2").arg(action, category);
    if (!sponsorAction_->isHidden() && sponsorAction_->accessibleName() == label)
        return;
    sponsorActionText_ = action;
    sponsorAction_->setAccessibleName(label);
    sponsorAction_->setToolTip(label);
    sponsorAction_->show();
    updateLayout();
}

void PlaybackTransport::showEvent(QShowEvent *event) {
    QWidget::showEvent(event);
    if (!pendingWaveform_.isEmpty()) {
        timeline_->setSource(pendingWaveform_, waveStart_, waveEnd_, app_.store().profileId());
        pendingWaveform_.clear();
    }
}

void PlaybackTransport::refreshQueue() {
    play_->setEnabled(state_.status != PlaybackStatus::Stopped || !app_.queue().isEmpty());
    const auto mode = app_.repeat();
    shuffle_->setChecked(app_.shuffled());
    repeat_->setChecked(mode != Repeat::None);
    repeat_->setActionIcon(mode == Repeat::One ? Button::RepeatOne : Button::Repeat,
                           mode == Repeat::None  ? tr("Repeat off")
                           : mode == Repeat::All ? tr("Repeat queue")
                                                 : tr("Repeat track"));
    updateTrackButtons();
}

bool PlaybackTransport::canHoldSeek() const {
    return (state_.item.kind == Kind::Song || state_.item.kind == Kind::LocalAudio) &&
           !state_.casting && !state_.item.live && state_.seekable && state_.durationMs > 0 &&
           (state_.status == PlaybackStatus::Playing || state_.status == PlaybackStatus::Paused);
}

void PlaybackTransport::updateTrackButtons() {
    const bool hold = canHoldSeek();
    const bool next = app_.canGoNext();
    previous_->setEnabled(app_.canGoPrevious());
    next_->setEnabled(next || hold);
    previous_->setToolTip(hold ? tr("Previous · Hold to seek back 10 seconds") : tr("Previous"));
    next_->setToolTip(!hold ? tr("Next")
                      : next ? tr("Next · Hold to seek forward 10 seconds")
                             : tr("Hold to seek forward 10 seconds"));
    previous_->setAccessibleDescription(hold ? tr("Hold to seek back 10 seconds") : QString());
    next_->setAccessibleDescription(hold ? tr("Hold to seek forward 10 seconds") : QString());
}

void PlaybackTransport::seekStep(bool forward) {
    if (!state_.seekable || state_.durationMs <= 0)
        return;
    const qint64 delta = (forward ? forward_->seekSeconds() : -back_->seekSeconds()) * 1000;
    emit app_.seekRequested(qBound<qint64>(0, state_.positionMs + delta, state_.durationMs));
}

void PlaybackTransport::cancelTrackPress() {
    hold_->stop();
    if (held_)
        held_->setDown(false);
}

bool PlaybackTransport::eventFilter(QObject *object, QEvent *event) {
    if (object != previous_ && object != next_)
        return QWidget::eventFilter(object, event);
    if ((event->type() == QEvent::MouseButtonPress || event->type() == QEvent::MouseButtonDblClick) &&
        static_cast<QMouseEvent *>(event)->button() == Qt::LeftButton) {
        cancelTrackPress();
        held_ = nullptr;
        if (canHoldSeek()) {
            held_ = object == previous_ ? previous_ : next_;
            hold_->start(QGuiApplication::styleHints()->mousePressAndHoldInterval());
        }
    } else if (object == held_) {
        switch (event->type()) {
        case QEvent::MouseButtonRelease:
            if (static_cast<QMouseEvent *>(event)->button() == Qt::LeftButton) {
                hold_->stop();
                held_ = nullptr;
            }
            break;
        case QEvent::MouseMove: {
            const auto *mouse = static_cast<QMouseEvent *>(event);
            if (!mouse->buttons().testFlag(Qt::LeftButton))
                break;
            if (!hold_->isActive())
                return true;
            if (!held_->rect().contains(mouse->position().toPoint()))
                cancelTrackPress();
            break;
        }
        case QEvent::Hide:
        case QEvent::WindowDeactivate:
        case QEvent::UngrabMouse:
            cancelTrackPress();
            break;
        default:
            break;
        }
    }
    return QWidget::eventFilter(object, event);
}

void PlaybackTransport::setSeekPreview(qint64 positionMs) {
    previewMs_ = state_.seekable && state_.durationMs > 0 && !timeline_->isSliderDown()
                     ? qMin(positionMs, state_.durationMs) : -1;
    if (timeline_->isSliderDown())
        return;
    const qint64 time = previewMs_ >= 0 ? previewMs_ : state_.positionMs;
    const QSignalBlocker block(timeline_);
    timeline_->setValue(state_.durationMs > 0
                            ? qRound(qBound(0., double(time) / state_.durationMs, 1.) *
                                     timeline_->maximum())
                            : 0);
    updateTime(time);
}

qint64 PlaybackTransport::sliderTime() const {
    return qRound64(static_cast<double>(timeline_->sliderPosition()) * state_.durationMs /
                    qMax(1, timeline_->maximum()));
}

void PlaybackTransport::updateTime(qint64 position) {
    const auto time = state_.item.live && state_.seekable && state_.durationMs > 0
                          ? qMin<qint64>(0, position - state_.durationMs)
                          : position;
    if (displayedSecond_ == time / 1000 && !elapsed_->text().isEmpty())
        return;
    displayedSecond_ = time / 1000;
    elapsed_->setText(displayedSecond_ < 0 ? QStringLiteral("−") + playbackTime(-time)
                                           : playbackTime(time));
}

void PlaybackTransport::refresh(const PlayerState &s) {
    const bool first = elapsed_->text().isEmpty();
    const bool seekChanged = first || s.seekable != state_.seekable ||
                             s.item.live != state_.item.live ||
                             (s.durationMs > 0) != (state_.durationMs > 0);
    const bool dimensions = seekChanged || s.durationMs != state_.durationMs;
    const bool kind = first || s.item.kind != state_.item.kind;
    const bool controls = kind || s.status != state_.status || s.hasVideo != state_.hasVideo ||
                          s.casting != state_.casting;
    const bool volume = first || s.volume != state_.volume || s.muted != state_.muted;
    const bool heading =
        first || s.item.title != state_.item.title || s.item.author != state_.item.author;
    if ((held_ || previewMs_ >= 0) &&
        (kind || s.item.id != state_.item.id || s.item.url != state_.item.url)) {
        cancelTrackPress();
        previewMs_ = -1;
    }
    state_ = s;
    if (held_ && (controls || seekChanged) && !canHoldSeek())
        cancelTrackPress();
    if (kind) {
        const bool episode = s.item.kind == Kind::Episode;
        back_->setSeekSeconds(episode ? 15 : 10);
        forward_->setSeekSeconds(episode ? 30 : 10);
    }
    if (heading && title_) {
        title_->setText(s.item.title);
        title_->setToolTip(Qt::convertFromPlainText(s.item.title + "\n" + s.item.author));
    }
    if (controls) {
        const bool playing = s.status == PlaybackStatus::Playing;
        const bool loading = s.status == PlaybackStatus::Loading;
        play_->setActionIcon(loading   ? Button::Stop
                             : playing ? Button::Pause
                                       : Button::Play,
                             loading   ? tr("Stop loading")
                             : playing ? tr("Pause")
                                       : tr("Play"));
        refreshQueue();
        updateLayout();
    }
    if (volume) {
        const QSignalBlocker block(volume_);
        const int level = s.muted ? 0 : qRound(s.volume * 100);
        volume_->setValue(level);
        mute_->setActionIcon(level == 0   ? Button::Mute
                             : level < 50 ? Button::Low
                                          : Button::High,
                             level == 0 ? tr("Unmute") : tr("Mute"));
        volume_->setToolTip(tr("Volume %1%").arg(level));
    }
    const bool canSeek = s.seekable && s.durationMs > 0;
    if (dimensions) {
        const QSignalBlocker block(timeline_);
        const bool dvr = s.item.live && canSeek;
        goLive_->setVisible(dvr);
        total_->setVisible(!dvr);
        total_->setText(s.item.live        ? tr("LIVE")
                        : s.durationMs > 0 ? playbackTime(s.durationMs)
                                           : QStringLiteral("–:––"));
        if (seekChanged && !controls)
            updateTrackButtons();
        timeline_->setRange(
            0, int(qBound(qint64(1), s.durationMs, qint64(std::numeric_limits<int>::max()))));
        timeline_->setSingleStep(
            qMax(1, qRound(5000.0 * timeline_->maximum() / qMax<qint64>(1, s.durationMs))));
        timeline_->setPageStep(timeline_->maximum() / 10);
        timeline_->setEnabled(canSeek);
        back_->setEnabled(canSeek);
        forward_->setEnabled(canSeek);
    }
    if (!timeline_->isSliderDown()) {
        setSeekPreview(previewMs_);
    } else if (dimensions && s.item.live) {
        updateTime(sliderTime());
    }
}

void PlaybackTransport::resizeEvent(QResizeEvent *event) {
    QWidget::resizeEvent(event);
    updateLayout();
}

void PlaybackTransport::updateLayout() {
    const int w = width();
    const bool wide = w >= (expanded_ ? 570 : 640);
    const bool video = expanded_ && state_.hasVideo && !state_.casting;
    if (!sponsorAction_->isHidden()) {
        const auto label = wide ? sponsorAction_->fontMetrics().elidedText(
                                      sponsorAction_->accessibleName(), Qt::ElideRight, w / 2)
                                : sponsorActionText_;
        sponsorAction_->setText(label);
    }
    previous_->setVisible(w >= 330);
    next_->setVisible(w >= 330);
    if (title_)
        title_->setVisible(w >= 435);
    back_->setVisible(expanded_ && w >= 730);
    forward_->setVisible(expanded_ && w >= 730);
    shuffle_->setVisible(wide);
    repeat_->setVisible(wide);
    mute_->setVisible(!state_.casting);
    volume_->setVisible(w >= 490 && !state_.casting);
    captions_->setVisible(video && w >= 570);
    fullscreen_->setVisible(video && w >= 390);
    pip_->setVisible(video && w >= 655);
    sound_->setVisible(w >= 445 && !state_.casting);
    queue_->setVisible(w >= 300);
}

} // namespace videre
