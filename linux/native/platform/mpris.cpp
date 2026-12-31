#include "mpris.h"

#include "core/app.h"
#include "launch_request.h"

#include <QApplication>
#include <QDBusAbstractAdaptor>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusObjectPath>
#include <QKeyEvent>
#include <QMetaProperty>
#include <QWidget>
#include <QWindow>

#include <algorithm>
#include <cmath>
#include <limits>

namespace videre {
namespace {

const QString path = QStringLiteral("/org/mpris/MediaPlayer2");

qint64 microseconds(qint64 ms) {
    return std::clamp<qint64>(ms, 0, std::numeric_limits<qint64>::max() / 1000) * 1000;
}

class RootAdaptor final : public QDBusAbstractAdaptor {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.mpris.MediaPlayer2")
    Q_PROPERTY(bool CanQuit READ supported CONSTANT)
    Q_PROPERTY(bool CanRaise READ supported CONSTANT)
    Q_PROPERTY(bool HasTrackList READ hasTrackList CONSTANT)
    Q_PROPERTY(QString Identity READ identity CONSTANT)
    Q_PROPERTY(QString DesktopEntry READ desktopEntry CONSTANT)
    Q_PROPERTY(QStringList SupportedUriSchemes READ schemes CONSTANT)
    Q_PROPERTY(QStringList SupportedMimeTypes READ mimeTypes CONSTANT)

public:
    RootAdaptor(QObject *parent, App &app) : QDBusAbstractAdaptor(parent), app_(app) {}

    bool supported() const { return true; }
    bool hasTrackList() const { return false; }
    QString identity() const { return QStringLiteral("Videre"); }
    QString desktopEntry() const { return QStringLiteral("com.github.dvbeckwitt.videre"); }
    QStringList schemes() const { return {"file", "http", "https"}; }
    QStringList mimeTypes() const {
        return {"audio/aac",   "audio/flac",       "audio/mp4",        "audio/mpeg",      "audio/ogg",
                "audio/opus",  "audio/vnd.wave",   "audio/webm",       "audio/x-aiff",    "audio/x-ape",
                "audio/x-m4b", "audio/x-ms-wma",   "audio/x-opus+ogg", "audio/x-wav",     "audio/x-wavpack",
                "video/mp4",   "video/mpeg",       "video/ogg",        "video/quicktime", "video/webm",
                "video/x-flv", "video/x-matroska", "video/x-ms-wmv",   "video/x-msvideo"};
    }

public Q_SLOTS:
    void Raise() { Q_EMIT app_.windowRequested(QStringLiteral("raise")); }
    void Quit() { Q_EMIT app_.windowRequested(QStringLiteral("quit")); }

private:
    App &app_;
};

class PlayerAdaptor final : public QDBusAbstractAdaptor {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.mpris.MediaPlayer2.Player")
    Q_PROPERTY(QString PlaybackStatus READ playbackStatus)
    Q_PROPERTY(QString LoopStatus READ loopStatus WRITE setLoopStatus)
    Q_PROPERTY(bool Shuffle READ shuffle WRITE setShuffle)
    Q_PROPERTY(double Rate READ rate WRITE setRate)
    Q_PROPERTY(double MinimumRate READ minimumRate CONSTANT)
    Q_PROPERTY(double MaximumRate READ maximumRate CONSTANT)
    Q_PROPERTY(double Volume READ volume WRITE setVolume)
    Q_PROPERTY(QVariantMap Metadata READ metadata)
    Q_PROPERTY(qint64 Position READ position)
    Q_PROPERTY(bool CanGoNext READ canGoNext)
    Q_PROPERTY(bool CanGoPrevious READ canGoPrevious)
    Q_PROPERTY(bool CanPlay READ canPlay)
    Q_PROPERTY(bool CanPause READ canPause)
    Q_PROPERTY(bool CanSeek READ canSeek)
    Q_PROPERTY(bool CanControl READ canControl CONSTANT)

public:
    PlayerAdaptor(QObject *parent, App &app, bool publish) : QDBusAbstractAdaptor(parent), app_(app) {
        if (auto *application = qobject_cast<QApplication *>(QCoreApplication::instance()))
            application->installEventFilter(this);
        if (!publish)
            return;
        connect(&app_, &App::stateChanged, this,
                [this](const PlayerState &state) { updateState(state, false); });
        connect(&app_, &App::queueChanged, this, [this] { updateState(app_.state(), true); });
        connect(&app_, &App::seekRequested, this, [this](qint64 ms) {
            if (canSeek())
                Q_EMIT Seeked(std::min(length(), microseconds(ms)));
        });
        connect(&app_.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "incognito")
                updatePrivacy();
        });
        connect(&app_.store(), &Store::profileChanged, this, &PlayerAdaptor::updatePrivacy);
        last_ = app_.state();
        updatePrivacy();
    }

    void startPublishing() { registered_ = true; }

    bool active() const {
        const auto status = app_.state().status;
        return status != PlaybackStatus::Stopped && status != PlaybackStatus::Error;
    }

    QString playbackStatus() const {
        if (!active())
            return QStringLiteral("Stopped");
        return app_.state().status == PlaybackStatus::Playing ? QStringLiteral("Playing")
                                                              : QStringLiteral("Paused");
    }

    QString loopStatus() const {
        switch (app_.repeat()) {
        case Repeat::One:
            return QStringLiteral("Track");
        case Repeat::All:
            return QStringLiteral("Playlist");
        case Repeat::None:
            return QStringLiteral("None");
        }
        Q_UNREACHABLE();
    }

    void setLoopStatus(const QString &value) {
        if (value == "Track")
            app_.setRepeat(Repeat::One);
        else if (value == "Playlist")
            app_.setRepeat(Repeat::All);
        else if (value == "None")
            app_.setRepeat(Repeat::None);
    }

    bool shuffle() const { return app_.shuffled(); }
    void setShuffle(bool value) { app_.setShuffle(value); }
    double rate() const { return app_.state().rate; }
    double minimumRate() const { return 0.1; }
    double maximumRate() const { return 6.0; }
    void setRate(double value) {
        if (value == 0)
            Pause();
        else if (value >= minimumRate() && value <= maximumRate())
            Q_EMIT app_.rateRequested(value);
    }

    double volume() const { return app_.state().muted ? 0 : app_.state().volume; }
    void setVolume(double value) {
        if (std::isfinite(value))
            Q_EMIT app_.volumeRequested(std::clamp(value, 0.0, 1.0));
    }

    QVariantMap metadata() const {
        if (!active())
            return {};
        QVariantMap values{{"mpris:trackid", QVariant::fromValue(track())}};
        if (length() > 0)
            values.insert("mpris:length", length());
        if (privateTrack_)
            return values;
        const auto &item = app_.state().item;
        values.insert("xesam:title", item.title);
        if (!item.author.isEmpty())
            values.insert("xesam:artist", QStringList{item.author});
        if (!item.album.isEmpty())
            values.insert("xesam:album", item.album);
        const auto &art = item.thumbnail;
        if (art.isLocalFile() && art.authority().isEmpty() && art.path().startsWith('/') && !art.hasQuery() &&
            !art.hasFragment())
            values.insert("mpris:artUrl", art.toString(QUrl::FullyEncoded));
        return values;
    }

    qint64 position() const {
        if (!active())
            return 0;
        const auto value = microseconds(app_.state().positionMs);
        return length() > 0 ? std::min(length(), value) : value;
    }
    bool canGoNext() const { return podcast() ? canSeek() : app_.canGoNext(); }
    bool canGoPrevious() const { return podcast() ? canSeek() : app_.canGoPrevious(); }
    bool canPause() const {
        const auto status = app_.state().status;
        return status == PlaybackStatus::Playing || status == PlaybackStatus::Paused;
    }
    bool canPlay() const { return canPause() || (!active() && !app_.queue().isEmpty()); }
    bool canSeek() const { return active() && app_.state().seekable && length() > 0; }
    bool canControl() const { return true; }

public Q_SLOTS:
    void Next() {
        if (podcast())
            jump(true);
        else if (canGoNext())
            app_.next();
    }
    void Previous() {
        if (podcast())
            jump(false);
        else if (canGoPrevious())
            app_.previous();
    }
    void Play() {
        if (canPlay() && app_.state().status != PlaybackStatus::Playing)
            app_.toggle();
    }
    void Pause() {
        if (app_.state().status == PlaybackStatus::Playing)
            app_.toggle();
    }
    void PlayPause() {
        if (canPlay())
            app_.toggle();
    }
    void Stop() { app_.stop(); }
    void Seek(qint64 offset) {
        if (!canSeek())
            return;
        const auto current = position();
        if (offset > length() - current) {
            Next();
            return;
        }
        Q_EMIT app_.seekRequested((current + std::max(offset, -current)) / 1000);
    }
    void SetPosition(const QDBusObjectPath &id, qint64 target) {
        if (canSeek() && id == track() && target >= 0 && target <= length())
            Q_EMIT app_.seekRequested(target / 1000);
    }
    void OpenUri(const QString &address) {
        if (address.size() > maxLaunchArgumentSize)
            return;
        const QUrl url(address, QUrl::StrictMode);
        if (url.isValid() && !url.authority().contains('@') &&
            (url.isLocalFile() || url.scheme() == "https" || url.scheme() == "http"))
            app_.open(url);
    }

Q_SIGNALS:
    void Seeked(qint64 position);

private:
    App &app_;
    PlayerState last_;
    quint64 serial_ = 0;
    bool incognito_ = false;
    bool privateTrack_ = false;
    QVariantMap published_;
    bool registered_ = false;

    bool podcast() const { return active() && app_.state().item.kind == Kind::Episode; }

    void jump(bool forward) {
        if (!canSeek())
            return;
        constexpr qint64 podcastForwardMs = 30000;
        constexpr qint64 podcastRewindMs = 15000;
        constexpr qint64 seekStepMs = 10000;
        const auto step = podcast() ? (forward ? podcastForwardMs : podcastRewindMs) : seekStepMs;
        const auto target = position() / 1000 + (forward ? step : -step);
        Q_EMIT app_.seekRequested(std::clamp<qint64>(target, 0, length() / 1000));
    }

    bool eventFilter(QObject *target, QEvent *event) override {
        if (event->type() != QEvent::KeyPress)
            return false;
        const auto *key = static_cast<QKeyEvent *>(event);
        if (key->modifiers() != Qt::NoModifier || key->isAutoRepeat() ||
            QApplication::applicationState() != Qt::ApplicationActive)
            return false;
        if (target != QApplication::focusWindow() &&
            (!target->isWidgetType() ||
             static_cast<QWidget *>(target)->window() != QApplication::activeWindow()))
            return false;
        switch (key->key()) {
        case Qt::Key_MediaPlay:
            Play();
            break;
        case Qt::Key_MediaPause:
            Pause();
            break;
        case Qt::Key_MediaTogglePlayPause:
            PlayPause();
            break;
        case Qt::Key_MediaStop:
            Stop();
            break;
        case Qt::Key_MediaNext:
            Next();
            break;
        case Qt::Key_MediaPrevious:
            Previous();
            break;
        case Qt::Key_AudioForward:
        case Qt::Key_AudioRewind:
            jump(key->key() == Qt::Key_AudioForward);
            break;
        case Qt::Key_AudioRandomPlay:
            setShuffle(!shuffle());
            break;
        case Qt::Key_AudioRepeat: {
            const auto mode = app_.repeat();
            app_.setRepeat(mode == Repeat::None  ? Repeat::All
                           : mode == Repeat::All ? Repeat::One
                                                 : Repeat::None);
            break;
        }
        default:
            return false;
        }
        event->accept();
        return true;
    }

    qint64 length() const {
        const auto &state = app_.state();
        return microseconds(state.item.live || state.durationMs > 0 ? state.durationMs : state.item.durationMs);
    }

    QDBusObjectPath track() const {
        return QDBusObjectPath(QStringLiteral("/org/mpris/MediaPlayer2/track/%1").arg(serial_));
    }

    void updatePrivacy() {
        incognito_ = app_.store().setting(QStringLiteral("incognito"), false).toBool();
        privateTrack_ = incognito_ || (privateTrack_ && active());
        publish();
    }

    void updateState(const PlayerState &state, bool queueChanged) {
        const auto &item = state.item;
        const auto &old = last_.item;
        const bool sameWindow = item.live && old.live && state.durationMs > 0 && last_.durationMs > 0 &&
                                state.durationMs / 1000 == last_.durationMs / 1000;
        if (item.kind != old.kind || item.id != old.id || (item.id.isEmpty() && item.url != old.url) ||
            (queueChanged && state.status == PlaybackStatus::Loading && last_.status != state.status) ||
            (active() &&
             (last_.status == PlaybackStatus::Stopped || last_.status == PlaybackStatus::Error))) {
            ++serial_;
            privateTrack_ = incognito_;
        } else if (!queueChanged && state.status == last_.status && item.live == old.live &&
                   (sameWindow || state.durationMs == last_.durationMs) &&
                   state.seekable == last_.seekable && state.volume == last_.volume &&
                   state.muted == last_.muted && state.rate == last_.rate &&
                   (item.live || item.durationMs == old.durationMs) && item.title == old.title &&
                   item.author == old.author && item.album == old.album && item.thumbnail == old.thumbnail)
            return;
        last_ = state;
        publish();
    }

    void publish() {
        QVariantMap changes;
        for (int i = metaObject()->propertyOffset(); i < metaObject()->propertyCount(); ++i) {
            const auto property = metaObject()->property(i);
            if (qstrcmp(property.name(), "Position") == 0)
                continue;
            const auto name = QString::fromLatin1(property.name());
            const auto value = property.read(this);
            if (published_.value(name) != value) {
                published_.insert(name, value);
                changes.insert(name, value);
            }
        }
        if (changes.isEmpty() || !registered_)
            return;
        auto message = QDBusMessage::createSignal(path, QStringLiteral("org.freedesktop.DBus.Properties"),
                                                  QStringLiteral("PropertiesChanged"));
        message << QStringLiteral("org.mpris.MediaPlayer2.Player") << changes << QStringList();
        if (!QDBusConnection::sessionBus().send(message))
            qWarning("Videre could not publish media state");
    }
};

class MprisEndpoint final : public QObject {
public:
    MprisEndpoint(App &app, bool publish) : QObject(&app) {
        auto *player = new PlayerAdaptor(this, app, publish);
        if (!publish)
            return;
        new RootAdaptor(this, app);
        auto bus = QDBusConnection::sessionBus();
        if (bus.registerObject(path, this)) {
            if (bus.registerService(name_)) {
                player->startPublishing();
                return;
            }
            bus.unregisterObject(path);
        }
        qWarning("Videre desktop media controls unavailable");
    }

    ~MprisEndpoint() override {
        auto bus = QDBusConnection::sessionBus();
        if (bus.objectRegisteredAt(path) == this) {
            bus.unregisterService(name_);
            bus.unregisterObject(path);
        }
    }

private:
    const QString name_ =
        QStringLiteral("org.mpris.MediaPlayer2.Videre.instance%1").arg(QCoreApplication::applicationPid());
};

} // namespace

void installMpris(App &app, bool publish) { new MprisEndpoint(app, publish); }

} // namespace videre

#include "mpris.moc"
