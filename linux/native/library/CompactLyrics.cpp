#include "CompactLyrics.h"

#include "LibraryMedia.h"
#include "LocalLyrics.h"
#include "LyricsDialog.h"
#include "core/sources.h"
#include <QApplication>
#include <QCryptographicHash>
#include <QDialog>
#include <QFutureWatcher>
#include <QLabel>
#include <QPlainTextEdit>
#include <QPointer>
#include <QPushButton>
#include <QScreen>
#include <QShortcut>
#include <QStyle>
#include <QVBoxLayout>
#include <QtConcurrentRun>
#include <algorithm>
#include <utility>

namespace videre::library {

QString lyricStorageKey(const MediaItem &item) {
    if (item.kind == Kind::LocalAudio && item.extra["libraryPath"].toBool() && item.id.startsWith("device:"))
        return "localLyrics:" + item.id;
    if (item.id.isEmpty() && !item.url.isLocalFile())
        return {};
    const auto digest = QCryptographicHash::hash(item.key().toUtf8(), QCryptographicHash::Sha256);
    return "songLyrics:" + QString::fromLatin1(digest.toHex());
}

namespace {

bool playable(const PlayerState &state) {
    return (state.status == PlaybackStatus::Playing || state.status == PlaybackStatus::Paused) &&
           (state.item.kind == Kind::Song || state.item.kind == Kind::LocalAudio) && !state.item.live;
}

bool indexedAudio(const MediaItem &item) {
    return item.kind == Kind::LocalAudio && item.extra.value("libraryPath").toBool();
}

bool sameSong(const MediaItem &a, const MediaItem &b) {
    return a.kind == b.kind && a.id == b.id && (!a.id.isEmpty() || a.url == b.url);
}

class CompactWindow final : public QDialog {
  public:
    explicit CompactWindow(App &app) : QDialog(nullptr, Qt::Window | Qt::WindowStaysOnTopHint) {
        setObjectName("compactLyrics");
        setWindowTitle(tr("Compact lyrics · Videre"));
        setAttribute(Qt::WA_DeleteOnClose);
        setAttribute(Qt::WA_QuitOnClose, false);
        setSizeGripEnabled(true);
        auto *layout = new QVBoxLayout(this);
        heading = new QLabel;
        heading->setObjectName("compactTrack");
        heading->setTextFormat(Qt::PlainText);
        heading->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        layout->addWidget(heading);
        line = new QLabel;
        line->setObjectName("timedLyrics");
        line->setAccessibleName(tr("Current lyric line"));
        line->setAlignment(Qt::AlignCenter);
        line->setTextFormat(Qt::PlainText);
        line->setWordWrap(true);
        line->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Ignored);
        layout->addWidget(line, 1);
        plain = new QPlainTextEdit;
        plain->setObjectName("plainLyrics");
        plain->setReadOnly(true);
        plain->setAccessibleName(tr("Song lyrics"));
        layout->addWidget(plain, 1);
        status = new QLabel;
        status->setTextFormat(Qt::PlainText);
        status->setWordWrap(true);
        status->setAlignment(Qt::AlignCenter);
        status->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
        layout->addWidget(status, 1);
        auto *controls = new QHBoxLayout;
        controls->setContentsMargins(0, 0, 0, 0);
        toggle = new QPushButton(tr("Play"));
        toggle->setObjectName("compactToggle");
        reader = new QPushButton(tr("Open reader"));
        reader->setObjectName("compactRestore");
        reader->setToolTip(tr("Open the full lyrics reader (Ctrl+L)"));
        auto *close = new QPushButton(tr("Close"));
        for (auto *control : {toggle, reader, close}) {
            control->setAutoDefault(false);
            controls->addWidget(control);
        }
        controls->addStretch();
        layout->addLayout(controls);
        connect(toggle, &QPushButton::clicked, &app, &App::toggle);
        connect(close, &QPushButton::clicked, this, &QDialog::reject);
        auto *shortcut = new QShortcut(QKeySequence("Ctrl+L"), this);
        connect(shortcut, &QShortcut::activated, reader, &QPushButton::click);
        auto *play = new QShortcut(QKeySequence(Qt::Key_K), this);
        connect(play, &QShortcut::activated, toggle, &QPushButton::click);
        toggle->setToolTip(tr("Play or pause (K)"));
        auto available = screen()->availableGeometry().size();
        available.rheight() -= style()->pixelMetric(QStyle::PM_TitleBarHeight);
        resize(QSize(430, 185).boundedTo(available));
        connect(&app, &QObject::destroyed, this, &QDialog::reject);
        idle();
    }

    QPushButton *reader;

    void idle() {
        heading->setText(tr("Videre"));
        toggle->setEnabled(false);
        reader->setEnabled(false);
        display({}, {}, tr("Play a song to follow the lyrics."), {});
    }

    void transport(const PlayerState &state) {
        toggle->setEnabled(true);
        reader->setEnabled(true);
        toggle->setText(state.status == PlaybackStatus::Playing ? tr("Pause") : tr("Play"));
        heading->setText(state.item.title.isEmpty() ? tr("Now playing") : state.item.title);
    }

    void display(const QString &cue, const QString &text, const QString &message,
                 const LyricAppearance &style) {
        auto font = line->font();
        font.setPixelSize(style.textSize);
        font.setBold(true);
        line->setFont(font);
        line->setText(cue);
        line->setAccessibleDescription(cue);
        line->setVisible(!cue.isEmpty());
        if (!text.isEmpty())
            style.applyTo(plain);
        plain->setPlainText(text);
        plain->setVisible(!text.isEmpty());
        status->setText(message);
        status->setVisible(!message.isEmpty());
    }

  private:
    QLabel *heading;
    QLabel *line;
    QLabel *status;
    QPlainTextEdit *plain;
    QPushButton *toggle;
};

class Displays final : public QObject {
    Q_OBJECT
  public:
    explicit Displays(App &app)
        : QObject(&app), app(app), store(app.store()), sources(PlaybackSources::forApp(app)) {
        connect(&app, &App::windowRequested, this, [this](const QString &request) {
            if (request == "compact-lyrics") {
                show(nullptr);
            } else if (request == "mini-lyrics-show" || request == "mini-lyrics-hide") {
                miniVisible = request == "mini-lyrics-show";
                demand(true);
            }
        });
        connect(&store, &Store::settingChanged, this, [this](const QString &key) {
            if (key == "incognito" || key == "miniPlayerLyrics") {
                if (key == "incognito" && store.setting("incognito").toBool())
                    closeViews();
                else
                    demand(false);
            } else if (listening &&
                       (key == storageKey || key == "music-lyrics-timing-" + recording ||
                        key == "music-lyrics-text-size" || key == "music-lyrics-text-alignment" ||
                        key == "music-lyrics-multiline" || key == "music-lyrics-trim")) {
                scheduleReload();
            }
        });
        connect(&store, &Store::profileAboutToChange, this, &Displays::closeViews);
        connect(&app, &App::playRequested, this, [this] {
            origin.clear();
            scheduleReload();
        });
        connect(&sources, &PlaybackSources::localVideoChanged, this, &Displays::scheduleReload);
        connect(&worker, &QFutureWatcher<LocalLyrics>::finished, this, &Displays::received);
    }

    void refreshLocal() {
        if (listening && !reloadPending && playable(app.state()) && track != activeLyricTrack(app))
            scheduleReload();
    }

    void show(QDialog *reader) {
        if (store.setting("incognito").toBool()) {
            app.notice(tr("Compact lyrics are off in incognito mode."));
            return;
        }
        if (!window) {
            window = new CompactWindow(app);
            window->installEventFilter(this);
            connect(window->reader, &QPushButton::clicked, this, &Displays::restore);
            connect(window, &QDialog::finished, this, [this] {
                window = nullptr;
                origin.clear();
                demand(false);
            });
        }
        if (reader) {
            origin = reader;
            originKey = app.state().item.key();
        }
        window->showNormal();
        window->raise();
        window->activateWindow();
        demand(true);
    }

  private:
    App &app;
    Store &store;
    PlaybackSources &sources;
    QPointer<CompactWindow> window;
    QPointer<QDialog> origin;
    QString originKey;
    QMetaObject::Connection listening;
    bool miniVisible = false;
    bool inlineEnabled = false;
    bool reloadPending = false;
    MediaItem current;
    std::optional<Track> track;
    QString mediaKey;
    QString storageKey;
    QString recording;
    LyricAppearance prefs;
    QList<LyricLine> lines;
    QString plainText;
    QString message;
    int active = -1;
    PlaybackStatus lastStatus = PlaybackStatus::Stopped;
    quint64 generation = 0;
    struct Reading {
        Track track;
        quint64 generation;
    };
    std::optional<Reading> reading;
    std::optional<Reading> pending;
    QFutureWatcher<LocalLyrics> worker;

    bool visible() const { return window && window->isVisible() && !window->isMinimized(); }

    bool eventFilter(QObject *target, QEvent *event) override {
        if (target == window && (event->type() == QEvent::Show || event->type() == QEvent::Hide ||
                                 event->type() == QEvent::WindowStateChange))
            QMetaObject::invokeMethod(this, [this] { demand(visible()); }, Qt::QueuedConnection);
        return false;
    }

    void restore() {
        if (!visible() || !playable(app.state()) || store.setting("incognito").toBool())
            return;
        const auto item = app.state().item;
        const auto owner = item.key() == originKey ? origin : QPointer<QDialog>();
        const bool local = indexedAudio(item) || (owner && owner->objectName() == "lyricsReader");
        const auto profile = store.profileId();
        window->close();
        if (owner && (!local || activeLyricTrack(app))) {
            owner->showNormal();
            owner->raise();
            owner->activateWindow();
            return;
        }
        QMetaObject::invokeMethod(
            this,
            [this, item, profile, local] {
                if (profile != store.profileId() || store.setting("incognito").toBool() ||
                    !playable(app.state()) || !sameSong(app.state().item, item))
                    return;
                if (local || activeLyricTrack(app))
                    emit app.windowRequested("local-lyrics");
                else
                    emit sources.lyricsRequested(item);
            },
            Qt::QueuedConnection);
    }

    void closeViews() {
        miniVisible = false;
        if (window)
            window->reject();
        demand(false);
    }

    void demand(bool redraw) {
        const bool requested = miniVisible && store.setting("miniPlayerLyrics", false).toBool() &&
                               !store.setting("incognito").toBool();
        if (inlineEnabled && !requested && !mediaKey.isEmpty())
            emit sources.lyricLineChanged(mediaKey, {});
        redraw |= requested != inlineEnabled;
        inlineEnabled = requested;
        if (!inlineEnabled && !visible()) {
            disconnect(listening);
            listening = {};
            reset();
            return;
        }
        if (!listening) {
            listening = connect(&app, &App::stateChanged, this, &Displays::playback);
            playback(app.state());
        } else if (redraw) {
            present();
        }
    }

    void reset() {
        ++generation;
        pending.reset();
        current = {};
        track.reset();
        storageKey.clear();
        recording.clear();
        lines.clear();
        plainText.clear();
        message.clear();
        active = -1;
        lastStatus = PlaybackStatus::Stopped;
        const auto previous = std::exchange(mediaKey, {});
        if (inlineEnabled && !previous.isEmpty())
            emit sources.lyricLineChanged(previous, {});
    }

    void scheduleReload() {
        if (!listening || reloadPending)
            return;
        reloadPending = true;
        QMetaObject::invokeMethod(
            this,
            [this] {
                reloadPending = false;
                if (listening) {
                    reset();
                    if (playable(app.state()))
                        playback(app.state());
                    else
                        present();
                }
            },
            Qt::QueuedConnection);
    }

    void playback(const PlayerState &state) {
        if (!playable(state)) {
            if (!mediaKey.isEmpty()) {
                reset();
                if (visible())
                    window->idle();
            }
            return;
        }
        if (!sameSong(state.item, current) ||
            lyricTimingAvailable(state.item) != lyricTimingAvailable(current)) {
            reset();
            current = state.item;
            mediaKey = state.item.key();
            load(state.item);
            return;
        }
        if (state.status != lastStatus) {
            lastStatus = state.status;
            if (visible())
                window->transport(state);
        }
        const int index = currentCue(state.positionMs);
        if (index != active) {
            active = index;
            present();
        }
    }

    int currentCue(qint64 positionMs) const {
        const auto position = positionMs - prefs.delay;
        const auto after =
            std::upper_bound(lines.cbegin(), lines.cend(), position,
                             [](qint64 value, const LyricLine &line) { return value < line.startMs; });
        int index = int(after - lines.cbegin()) - 1;
        if (index >= 0 && lines[index].endMs >= 0 && position >= lines[index].endMs)
            index = -1;
        return index;
    }

    void load(const MediaItem &item) {
        track = activeLyricTrack(app);
        const auto local = track ? localId(*track) : QString();
        if (!track && indexedAudio(item)) {
            render({});
            return;
        }
        storageKey = track ? "localLyrics:" + local : lyricStorageKey(item);
        recording = track ? local : storageKey;
        prefs = lyricAppearance(store, recording);
        const auto saved = storageKey.isEmpty() ? QString() : store.setting(storageKey).toString();
        if (!saved.isEmpty()) {
            render({{}, saved, parseTimedLyrics(saved, "lrc"), {}});
        } else if (track) {
            message = tr("Reading local lyrics…");
            present();
            pending = Reading{*track, generation};
            startRead();
        } else {
            render({});
        }
    }

    void startRead() {
        if (reading || !pending)
            return;
        reading = std::exchange(pending, {});
        worker.setFuture(QtConcurrent::run([track = reading->track] { return localLyrics(track); }));
    }

    void received() {
        const auto done = std::exchange(reading, {});
        const auto data = worker.future().takeResult();
        if (done && generation == done->generation && listening && (visible() || inlineEnabled) &&
            activeLyricTrack(app) == done->track)
            render(data);
        else if (done && generation == done->generation && listening)
            render({});
        startRead();
    }

    void render(const LocalLyrics &data) {
        lines = data.lines;
        plainText = lines.isEmpty() ? prefs.formatText(data.text) : QString();
        message = lines.isEmpty() && plainText.isEmpty() ? tr("No local lyrics. Open the reader to add some.")
                                                         : QString();
        if (!lines.isEmpty() && !lyricTimingAvailable(current)) {
            QStringList text;
            for (const auto &line : std::as_const(lines))
                text.append(line.text);
            plainText = prefs.formatText(text.join('\n'));
            lines.clear();
            message = tr("Sync is off for this edited download.");
        }
        active = currentCue(app.state().positionMs);
        present();
    }

    void present() {
        if (mediaKey.isEmpty()) {
            if (visible())
                window->idle();
            return;
        }
        lastStatus = app.state().status;
        const auto text = active < 0 ? QString() : lines.at(active).text;
        if (inlineEnabled)
            emit sources.lyricLineChanged(mediaKey, text.simplified());
        if (!visible())
            return;
        window->transport(app.state());
        const auto hint = !lines.isEmpty() && text.isEmpty() ? tr("Waiting for the next line…") : message;
        window->display(prefs.trim ? text.trimmed() : text, plainText, hint, prefs);
    }
};

}

void installLyricDisplays(App &app) {
    if (!app.findChild<Displays *>(QString(), Qt::FindDirectChildrenOnly))
        new Displays(app);
}

void refreshLocalLyricDisplays(App &app) {
    if (auto *displays = app.findChild<Displays *>(QString(), Qt::FindDirectChildrenOnly))
        displays->refreshLocal();
}

QPushButton *compactLyricsButton(QDialog *reader, App &app, const MediaItem &item) {
    auto *button = new QPushButton(QObject::tr("Pop out"), reader);
    button->setObjectName("popOutLyrics");
    button->setAccessibleName(QObject::tr("Open compact lyrics"));
    button->setToolTip(
        QObject::tr("Follow the current song in a floating window using saved or local lyrics."));
    button->setAutoDefault(false);
    const auto update = [&app, button, item](const PlayerState &state) {
        const bool matches = sameSong(item, state.item);
        const bool matchedLocal = item.kind == Kind::LocalAudio && !item.id.isEmpty() &&
                                  app.source().extra["localTrack"].toObject()["id"].toString() == item.id &&
                                  app.source().item.id == state.item.id;
        button->setEnabled(playable(state) && (matches || matchedLocal));
    };
    const auto privacy = [button, &app] { button->setVisible(!app.store().setting("incognito").toBool()); };
    QObject::connect(&app, &App::stateChanged, button, update);
    QObject::connect(&app.store(), &Store::settingChanged, button, [privacy](const QString &key) {
        if (key == "incognito")
            privacy();
    });
    QObject::connect(button, &QPushButton::clicked, reader, [reader, &app] {
        installLyricDisplays(app);
        app.findChild<Displays *>(QString(), Qt::FindDirectChildrenOnly)->show(reader);
    });
    update(app.state());
    privacy();
    return button;
}

}

#include "CompactLyrics.moc"
