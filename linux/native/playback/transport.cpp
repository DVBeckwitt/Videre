#include "transport.h"
#include "core/seek_step.h"
#include "core/sources.h"
#include "engine.h"
#include "recommendations/ratings.h"
#include "transport_button.h"
#include "watch_scroll.h"
#include "waveform_slider.h"

#include <QBoxLayout>
#include <QGuiApplication>
#include <QJsonArray>
#include <QKeyEvent>
#include <QLabel>
#include <QMouseEvent>
#include <QPainter>
#include <QStyle>
#include <QStyleHints>
#include <QTimer>
#include <QSignalBlocker>
#include <QTextDocument>

#include <initializer_list>
#include <iterator>
#include <limits>
#include <utility>

namespace videre {

using Button = TransportButton;

namespace {
constexpr int controlSpacing = 2;
constexpr int clockPadding = 7;

void drawControlGroup(QPainter &painter, const QRect &bounds) {
    const auto pill = QRectF(bounds).adjusted(1, 1, -1, -1);
    painter.setRenderHint(QPainter::Antialiasing);
    painter.setPen(Qt::NoPen);
    painter.setBrush(QColor(13, 11, 18, 140));
    painter.drawRoundedRect(pill, pill.height() / 2, pill.height() / 2);
}

QPalette videoPalette() {
    QPalette colors;
    for (const auto role : {QPalette::Window, QPalette::Base, QPalette::HighlightedText})
        colors.setColor(role, Qt::black);
    for (const auto role : {QPalette::WindowText, QPalette::Text, QPalette::ButtonText, QPalette::Highlight})
        colors.setColor(role, Qt::white);
    colors.setColor(QPalette::Mid, Qt::darkGray);
    colors.setColor(QPalette::Button, QColor(56, 56, 56));
    return colors;
}

bool remoteVideo(const PlayerState &state, const Source &source) {
    return state.hasVideo && !state.casting && state.item.kind == Kind::Video &&
           !state.item.url.isLocalFile() && !source.url.isLocalFile();
}

class ChapterLabel final : public QLabel {
public:
    explicit ChapterLabel(QWidget *parent) : QLabel(parent) {
        setObjectName("playerChapter");
        setTextFormat(Qt::PlainText);
        setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Ignored);
    }

protected:
    void paintEvent(QPaintEvent *) override {
        constexpr int padding = 12;
        const auto area = rect().adjusted(padding, 0, -padding, 0);
        if (text().isEmpty() || area.width() < qMin(sizeHint().width(), fontMetrics().height() * 3))
            return;
        QPainter painter(this);
        const QSize group(qMin(width(), sizeHint().width() + 2 * padding), height());
        drawControlGroup(painter, QStyle::alignedRect(layoutDirection(), Qt::AlignLeading, group, rect()));
        painter.setPen(palette().windowText().color());
        painter.drawText(area, Qt::AlignLeading | Qt::AlignVCenter,
                         fontMetrics().elidedText(text(), Qt::ElideRight, area.width()));
    }
};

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
    layout->setContentsMargins(expanded ? QMargins() : QMargins(8, 2, 8, 6));
    layout->setSpacing(0);
    auto *timeline = new QHBoxLayout;
    timelineRow_ = timeline;
    if (expanded) {
        timeline->setObjectName("watchTimeline");
        timeline->setSpacing(0);
        timeline->setContentsMargins(8, 2, 8, 0);
        videoTimeline_ = new QWidget(this);
        videoTimeline_->setObjectName("videoTimeline");
        videoTimeline_->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
        layout->addWidget(videoTimeline_);
        layout = new QVBoxLayout(videoTimeline_);
        layout->setContentsMargins(0, 0, 0, 0);
        layout->setSpacing(0);
        layout->setSizeConstraint(QLayout::SetNoConstraint);
    }
    layout->addLayout(timeline);
    auto *timelineHost = expanded ? videoTimeline_ : this;
    elapsed_ = new QLabel(timelineHost);
    total_ = new QLabel(timelineHost);
    elapsed_->setObjectName("elapsedTime");
    total_->setObjectName("duration");
    timeline_ = new WaveformSlider(timelineHost);
    timeline_->setObjectName(expanded ? "playerSeek" : "transportSeek");
    timeline_->setAccessibleName(tr("Seek"));
    timeline_->setToolTip(tr("Drag to seek. Press Esc to cancel."));
    timeline_->installEventFilter(this);
    timeline_->setFixedHeight(expanded ? 48 : 24);
    timeline_->setFocusPolicy(Qt::StrongFocus);
    timeline->addWidget(elapsed_);
    timeline->addWidget(timeline_, 1);
    timeline->addWidget(total_);
    goLive_ = new QToolButton(timelineHost);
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
    sponsorAction_ = new QToolButton(timelineHost);
    sponsorAction_->setObjectName("sponsorAction");
    sponsorAction_->setFocusPolicy(Qt::StrongFocus);
    sponsorAction_->hide();
    timeline->addWidget(sponsorAction_);
    connect(sponsorAction_, &QToolButton::clicked, this, &PlaybackTransport::sponsorActionRequested);

    auto *row = new QHBoxLayout;
    buttonRow_ = row;
    if (expanded)
        row->setContentsMargins(8, 0, 8, 6);
    row->setSpacing(controlSpacing);
    layout->addLayout(row);
    const int small = expanded ? 38 : 34;
    auto button = [this, row, small, timelineHost](Button::Icon icon, const QString &name, int size = 0) {
        auto *item = new Button(icon, name, timelineHost, size ? size : small);
        buttons_.append(item);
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
        seekStep(app_, held_ == next_);
    });
    const auto cancelGestures = [this] {
        cancelTrackPress();
        cancelScrub();
    };
    connect(&app, &App::playRequested, this, cancelGestures);
    connect(&app, &App::stopRequested, this, cancelGestures);
    connect(&app.store(), &Store::profileAboutToChange, this, cancelGestures);
    repeat_ = button(Button::Repeat, tr("Repeat off"));
    repeat_->setCheckable(true);
    row->addStretch();
    mute_ = button(Button::High, tr("Mute"));
    if (expanded)
        mute_->setObjectName("playerMute");
    volume_ = new QSlider(Qt::Horizontal, timelineHost);
    volume_->setRange(0, 100);
    volume_->setMinimumWidth(60);
    volume_->setMaximumWidth(110);
    volume_->setAccessibleName(tr("Volume"));
    volume_->setObjectName(expanded ? "playerVolume" : "transportVolume");
    row->addWidget(volume_, 1);
    if (expanded) {
        separator_ = new QLabel(QStringLiteral("/"), timelineHost);
        remaining_ = new QLabel(timelineHost);
        remaining_->setObjectName("remainingTime");
        chapter_ = new ChapterLabel(timelineHost);
        for (auto *label : {separator_, remaining_, chapter_})
            label->hide();
        row->addWidget(separator_);
        row->addWidget(remaining_);
        row->addWidget(chapter_, 1);
    }
    captions_ = button(Button::Captions, tr("Subtitles"));
    captions_->setObjectName("playerCaptions");
    copyTranscript_ = button(Button::CopyTranscript, tr("Copy transcript"));
    copyTranscript_->setObjectName("copyTranscript");
    showTranscript_ = button(Button::Collapse, tr("Open transcript…"), 28);
    showTranscript_->setObjectName("showTranscript");
    download_ = button(Button::Download, tr("Download"));
    download_->setObjectName("downloadCurrent");
    sound_ = button(Button::Sound, tr("Sound and speed"));
    sound_->setObjectName("audioSettings");
    queue_ = button(Button::Queue, tr("Queue"));
    options_ = button(Button::Options, tr("Playback options"));
    options_->setObjectName("playbackOptions");
    pip_ = button(Button::PictureInPicture, tr("Picture in picture"));
    if (expanded) {
        pip_->setObjectName("playerPip");
        pip_->setToolTip(pip_->accessibleName() + QStringLiteral(" (Ctrl+Shift+P)"));
    }
    theater_ = button(Button::Theater, tr("Theater mode"));
    theater_->setObjectName("theaterMode");
    theater_->setCheckable(true);
    theater_->setToolTip(theater_->accessibleName() + QStringLiteral(" (T)"));
    connect(&app, &App::windowRequested, this, [this](const QString &action) {
        if (action != "theater-on" && action != "theater-off")
            return;
        const bool enabled = action == "theater-on";
        theater_->setChecked(enabled);
        theater_->setActionIcon(Button::Theater, enabled ? tr("Exit theater mode") : tr("Theater mode"));
        theater_->setToolTip(theater_->accessibleName() + QStringLiteral(" (T)"));
        updateLayout();
    });
    fullscreen_ = button(Button::Fullscreen, tr("Fullscreen video"));
    fullscreen_->setObjectName("playerFullscreen");
    fullscreen_->setToolTip(fullscreen_->accessibleName() + QStringLiteral(" (F)"));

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
    connect(back_, &Button::clicked, this, [this] { seekStep(app_, false); });
    connect(forward_, &Button::clicked, this, [this] { seekStep(app_, true); });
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
    connect(options_, &Button::clicked, this, [this] { emit optionsRequested(options_); });
    connect(copyTranscript_, &Button::clicked, this, &PlaybackTransport::copyTranscriptRequested);
    connect(showTranscript_, &Button::clicked, this, [this] { emit app_.windowRequested("show-transcript"); });
    connect(download_, &Button::clicked, this, [this] {
        if (canDownload())
            emit app_.downloadRequested(state_.item);
    });
    connect(&app.store(), &Store::profileChanged, this, &PlaybackTransport::updateSeekButtons);
    connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
        if (key == "skipStep")
            updateSeekButtons();
    });
    connect(captions_, &Button::clicked, this, [this] { emit captionsRequested(captions_); });
    connect(theater_, &Button::clicked, this, [this] { emit app_.windowRequested("theater"); });
    connect(fullscreen_, &Button::clicked, this, &PlaybackTransport::fullscreenRequested);
    connect(pip_, &Button::clicked, this, &PlaybackTransport::pipRequested);
    connect(&app, &App::stateChanged, this, &PlaybackTransport::refresh);
    connect(&app, &App::queueChanged, this, &PlaybackTransport::refreshQueue);
    refresh(app.state());
    refreshQueue();
}

void PlaybackTransport::setVideoDetached(bool detached, bool fullscreen) {
    const bool active = detached && fullscreen;
    if (detached_ == detached && fullscreenActive_ == active)
        return;
    detached_ = detached;
    fullscreenActive_ = active;
    fullscreen_->setActionIcon(active ? Button::ExitFullscreen : Button::Fullscreen,
                               active ? tr("Exit fullscreen") : tr("Fullscreen video"));
    fullscreen_->setToolTip(fullscreen_->accessibleName() + QStringLiteral(" (F)"));
    updateLayout();
}

void PlaybackTransport::setClip(const Source &source, qint64 start, qint64 end) {
    if (!expanded_)
        return;
    setChapters({});
    timeline_->setMedia(app_, source, start, end);
}

void PlaybackTransport::setSponsorAction(const QString &action, const QString &category) {
    if (action.isEmpty()) {
        if (sponsorAction_->isHidden())
            return;
        sponsorAction_->hide();
        updateLayout();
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

void PlaybackTransport::updateSeekButtons() {
    back_->setSeekSeconds(seekStepSeconds(app_, false));
    forward_->setSeekSeconds(seekStepSeconds(app_, true));
}

bool PlaybackTransport::canUseTranscript() const {
    const auto &item = state_.item;
    if (!remoteVideo(state_, app_.source()) ||
        (state_.status != PlaybackStatus::Playing && state_.status != PlaybackStatus::Paused) ||
        item.instanceId.isEmpty() || item.id.size() != 11 || !validRecordingId(item.id))
        return false;
    const auto captions = item.extra.value("captions").toArray();
    for (const auto &caption : captions)
        if (!caption.toObject().value("label").toString().trimmed().isEmpty())
            return true;
    return false;
}

bool PlaybackTransport::canDownload() const {
    const auto &item = state_.item;
    return (state_.status == PlaybackStatus::Playing || state_.status == PlaybackStatus::Paused) &&
           (item.kind == Kind::Video || item.kind == Kind::Song) && !item.live && !item.id.isEmpty() &&
           !item.url.isLocalFile() && !app_.source().url.isLocalFile();
}

void PlaybackTransport::cancelTrackPress() {
    hold_->stop();
    if (held_)
        held_->setDown(false);
}

void PlaybackTransport::cancelScrub() {
    if (!timeline_->isSliderDown())
        return;
    const QSignalBlocker block(timeline_);
    timeline_->setSliderDown(false);
    setSeekPreview(-1);
}

bool PlaybackTransport::eventFilter(QObject *object, QEvent *event) {
    if (object == timeline_ && event->type() == QEvent::Wheel && videoStyle_ && !detached_)
        return scrollWatchPage(this, static_cast<QWheelEvent *>(event));
    if (object == timeline_ && timeline_->isSliderDown()) {
        if (event->type() == QEvent::KeyPress && static_cast<QKeyEvent *>(event)->key() == Qt::Key_Escape) {
            cancelScrub();
            return true;
        }
        if (event->type() == QEvent::Hide || event->type() == QEvent::WindowDeactivate ||
            event->type() == QEvent::UngrabMouse)
            cancelScrub();
    }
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
    timeline_->setPreview(previewMs_);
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

void PlaybackTransport::setChapters(const QList<Chapter> &entries) {
    if (!expanded_)
        return;
    chapters_.clear();
    for (const auto &chapter : entries) {
        const auto name = chapter.title.simplified();
        if (!name.isEmpty())
            chapters_.insert(chapter.positionMs, name);
    }
    updateChapter(state_.positionMs);
}

void PlaybackTransport::updateChapter(qint64 position) {
    auto next = std::as_const(chapters_).upperBound(position);
    const auto title = next == chapters_.cbegin() ? QString() : std::prev(next).value();
    if (chapter_->text() != title)
        chapter_->setText(title);
}

void PlaybackTransport::updateTime(qint64 position) {
    const auto time = state_.item.live && state_.seekable && state_.durationMs > 0
                          ? qMin<qint64>(0, position - state_.durationMs)
                          : position;
    if (displayedSecond_ != time / 1000 || elapsed_->text().isEmpty()) {
        displayedSecond_ = time / 1000;
        elapsed_->setText(displayedSecond_ < 0 ? QStringLiteral("−") + playbackTime(-time)
                                               : playbackTime(time));
    }
    if (!videoStyle_)
        return;
    if (!chapters_.isEmpty())
        updateChapter(position);
    const auto left = qMax<qint64>(0, state_.durationMs - position);
    if (remainingSecond_ != left / 1000 && !state_.item.live) {
        remainingSecond_ = left / 1000;
        remaining_->setText(QStringLiteral("(%1)").arg(playbackTime(left)));
    }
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
    const bool mediaChanged = controls || seekChanged || s.item.id != state_.item.id ||
                              s.item.url != state_.item.url || s.item.instanceId != state_.item.instanceId ||
                              s.item.extra != state_.item.extra;
    const bool volume = first || s.volume != state_.volume || s.muted != state_.muted;
    const bool heading =
        first || s.item.title != state_.item.title || s.item.author != state_.item.author;
    if ((held_ || previewMs_ >= 0 || timeline_->isSliderDown()) &&
        (kind || seekChanged || s.casting != state_.casting || s.item.id != state_.item.id ||
         s.item.url != state_.item.url)) {
        cancelTrackPress();
        cancelScrub();
        previewMs_ = -1;
    }
    if (state_.hasVideo && !s.hasVideo)
        setChapters({});
    state_ = s;
    if (held_ && (controls || seekChanged) && !canHoldSeek())
        cancelTrackPress();
    if (kind)
        updateSeekButtons();
    if (heading && title_) {
        title_->setText(s.item.title);
        title_->setToolTip(Qt::convertFromPlainText(s.item.title + "\n" + s.item.author));
    }
    if (controls) {
        theater_->setEnabled(s.status != PlaybackStatus::Stopped && s.status != PlaybackStatus::Error);
        const bool playing = s.status == PlaybackStatus::Playing;
        const bool loading = s.status == PlaybackStatus::Loading;
        play_->setActionIcon(loading   ? Button::Stop
                             : playing ? Button::Pause
                                       : Button::Play,
                             loading   ? tr("Stop loading")
                             : playing ? tr("Pause")
                                       : tr("Play"));
        refreshQueue();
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
    if (mediaChanged || (expanded_ && dimensions))
        updateLayout();
    if (!timeline_->isSliderDown()) {
        setSeekPreview(previewMs_);
    } else if (dimensions && s.item.live) {
        updateTime(sliderTime());
    }
}

bool PlaybackTransport::usesVideoLayout(const PlayerState &state) {
    return !state.item.isAudio() && !state.casting &&
           (state.hasVideo || state.status == PlaybackStatus::Loading);
}

void PlaybackTransport::updateWatchStyle(bool video) {
    const bool compact = video && !detached_ && !theater_->isChecked();
    if (compactVideo_ == compact && videoStyle_ == video)
        return;
    if (videoStyle_ != video) {
        auto *from = video ? timelineRow_ : buttonRow_;
        for (auto *label : {elapsed_, total_})
            from->removeWidget(label);
        from->removeWidget(goLive_);
        from->removeWidget(sponsorAction_);
        if (video) {
            buttonRow_->insertWidget(buttonRow_->indexOf(separator_), elapsed_);
            buttonRow_->insertWidget(buttonRow_->indexOf(remaining_), total_);
            buttonRow_->insertWidget(buttonRow_->indexOf(remaining_), goLive_);
            buttonRow_->insertWidget(buttonRow_->indexOf(chapter_) + 1, sponsorAction_);
        } else {
            timelineRow_->insertWidget(timelineRow_->indexOf(timeline_), elapsed_);
            const int after = timelineRow_->indexOf(timeline_) + 1;
            timelineRow_->insertWidget(after, total_);
            timelineRow_->insertWidget(after + 1, goLive_);
            timelineRow_->insertWidget(after + 2, sponsorAction_);
            elapsed_->show();
            separator_->hide();
            remaining_->hide();
            chapter_->hide();
        }
        buttonRow_->setStretchFactor(volume_, video ? 0 : 1);
        timeline_->setVideoOverlay(video);
        for (auto *label : {elapsed_, total_, remaining_})
            label->setContentsMargins(video ? QMargins(clockPadding, 0, clockPadding, 0) : QMargins());
        volume_->setStyleSheet(video ? QStringLiteral(
            "QSlider:horizontal { padding: 0 8px; }"
            "QSlider::groove:horizontal { height: 4px; background: rgba(255,255,255,72); border-radius: 2px; }"
            "QSlider::sub-page:horizontal { background: white; border-radius: 2px; }"
            "QSlider::handle:horizontal { width: 12px; margin: -4px 0; background: white; border-radius: 6px; }"
            "QSlider::handle:horizontal:hover, QSlider::handle:horizontal:focus { background: #c5a8ff; }")
            : QString());
        if (!video)
            sponsorAction_->setMaximumWidth(QWIDGETSIZE_MAX);
    }
    videoStyle_ = video;
    compactVideo_ = compact;
    auto colors = video ? videoPalette() : QPalette();
    setPalette(colors);
    if (video)
        colors.setColor(QPalette::Button, Qt::white);
    timeline_->setPalette(colors);
    volume_->setPalette(colors);
    volume_->setMinimumHeight(video ? 24 : 0);
    timelineRow_->setContentsMargins(video ? QMargins(12, 0, 12, 0) : QMargins(8, 2, 8, 0));
    const int inset = video && !compact ? 4 : 8;
    buttonRow_->setContentsMargins(inset, 0, inset, video && !compact ? 8 : 6);
    timeline_->setFixedHeight(video ? 24 : 48);
    for (auto *button : buttons_) {
        button->setCompact(compact);
        button->setOverlay(video);
    }
    if (video)
        play_->setFixedSize(options_->size());
    videoTimeline_->updateGeometry();
    update();
}

void PlaybackTransport::arrangeWatchControls() {
    for (auto *item : {previous_, next_, back_, forward_, shuffle_, repeat_, queue_, download_,
                       copyTranscript_, showTranscript_})
        item->hide();
    const auto margins = buttonRow_->contentsMargins();
    const int rowWidth = width() - margins.left() - margins.right();
    int space = rowWidth - options_->width() - controlSpacing;
    const auto fit = [&space](QWidget *widget, bool available = true, int required = 0) {
        if (available)
            space -= (required ? required : widget->minimumWidth()) + controlSpacing;
        widget->setVisible(available && space >= 0);
        return available && space >= 0;
    };
    const bool video = state_.hasVideo;
    fit(play_, state_.status != PlaybackStatus::Loading);
    fit(theater_, video && !detached_);
    fit(fullscreen_, video);
    if (!sponsorAction_->isHidden()) {
        sponsorAction_->setMaximumWidth(qMax(0, qMin(space, rowWidth / 2) - controlSpacing));
        space -= qMin(sponsorAction_->maximumWidth(), sponsorAction_->sizeHint().width()) + controlSpacing;
    }
    fit(pip_, video);
    fit(mute_);
    fit(volume_);
    fit(sound_);
    fit(captions_, video);
    const auto duration = state_.durationMs;
    const int clock = elapsed_->fontMetrics().horizontalAdvance(playbackTime(qMax<qint64>(duration, 0)));
    const bool dvr = state_.item.live && state_.seekable && duration > 0;
    fit(goLive_, dvr, goLive_->sizeHint().width());
    const int paddedClock = clock + 2 * clockPadding;
    const bool time = fit(elapsed_, true, paddedClock + (dvr ? elapsed_->fontMetrics().horizontalAdvance("−") : 0));
    const int pair = total_->sizeHint().width() + separator_->sizeHint().width() + controlSpacing;
    separator_->setVisible(fit(total_, time && !dvr, pair));
    fit(remaining_, !total_->isHidden() && !state_.item.live && duration > 0,
        paddedClock + remaining_->fontMetrics().horizontalAdvance("()"));
    chapter_->show();
}

void PlaybackTransport::paintEvent(QPaintEvent *) {
    if (!videoStyle_)
        return;
    QPainter painter(this);
    painter.translate(videoTimeline_->pos());
    const auto group = [&](std::initializer_list<QWidget *> controls) {
        QRect bounds;
        for (auto *control : controls) {
            if (!control->isHidden())
                bounds |= control->geometry();
        }
        if (bounds.isEmpty())
            return;
        bounds.setTop(options_->y());
        bounds.setHeight(options_->height());
        drawControlGroup(painter, bounds);
    };
    group({play_});
    group({mute_, volume_});
    group({elapsed_, total_, remaining_, goLive_});
    group({captions_, sound_, options_, pip_, theater_, fullscreen_});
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
    const bool showTranscriptControls = expanded_ && remoteVideo(state_, app_.source());
    const bool copyable = showTranscriptControls && canUseTranscript();
    const bool wasCopyable = copyTranscript_->isEnabled();
    for (auto *button : {copyTranscript_, showTranscript_}) {
        button->setEnabled(copyable);
        button->setToolTip(copyable ? button->accessibleName() : tr("No transcript available."));
        button->setAccessibleDescription(copyable ? QString() : button->toolTip());
        if (!showTranscriptControls)
            button->hide();
    }
    if (copyable != wasCopyable)
        emit transcriptAvailabilityChanged(copyable);
    if (expanded_) {
        updateWatchStyle(usesVideoLayout(state_));
        if (videoStyle_)
            return arrangeWatchControls();
    }

    const bool canSeek = state_.seekable && state_.durationMs > 0;
    const bool dvr = state_.item.live && canSeek;
    goLive_->setVisible(dvr);
    total_->setVisible(!dvr);
    if (!expanded_) {
        previous_->setVisible(w >= 330);
        next_->setVisible(w >= 330);
        title_->setVisible(w >= 435);
        back_->hide();
        forward_->hide();
        captions_->hide();
        theater_->hide();
        fullscreen_->hide();
        pip_->hide();
        shuffle_->setVisible(wide);
        repeat_->setVisible(wide);
        mute_->setVisible(!state_.casting);
        volume_->setVisible(w >= 490 && !state_.casting);
        sound_->setVisible(w >= 445 && !state_.casting);
        queue_->setVisible(w >= 300);
        download_->setVisible(wide && canDownload());
        return;
    }

    const auto margins = buttonRow_->contentsMargins();
    int space = w - margins.left() - margins.right() - options_->width();
    auto fit = [&space](std::initializer_list<QWidget *> controls, bool available = true) {
        if (available) {
            for (auto *control : controls)
                space -= control->minimumWidth() + controlSpacing;
        }
        for (auto *control : controls)
            control->setVisible(available && space >= 0);
    };
    fit({play_});
    fit({mute_}, !state_.casting);
    fit({fullscreen_}, video);
    fit({queue_});
    fit({previous_, next_});
    fit({back_, forward_}, canSeek);
    fit({sound_}, !state_.casting);
    fit({download_}, canDownload());
    if (showTranscriptControls)
        fit({captions_, copyTranscript_, showTranscript_});
    else
        fit({captions_}, video);
    fit({theater_}, video && !detached_);
    fit({volume_}, !state_.casting);
    fit({pip_}, video);
    fit({shuffle_, repeat_});
}

} // namespace videre
