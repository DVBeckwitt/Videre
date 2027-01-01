#include "desktop_services.h"

#include "core/app.h"
#include "launch_request.h"
#include "mpris.h"
#include "notification_target.h"

#include <QApplication>
#include <QDialog>
#include <QEvent>
#include <QDBusConnectionInterface>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusServiceWatcher>
#include <QMap>
#include <QPlainTextEdit>
#include <QWidget>
#include <QWindow>

#include <algorithm>
#include <functional>
#include <optional>
#include <stdexcept>
#include <utility>

namespace videre {
namespace {

const QString applicationId = QStringLiteral("com.github.dvbeckwitt.videre");
const QString objectPath = QStringLiteral("/com/github/dvbeckwitt/videre");
constexpr int activationTimeoutMs = 5000;
const QString launchInterface = QStringLiteral("com.github.dvbeckwitt.videre.Application");

bool validEnvelope(const QStringList &arguments) {
    return arguments.size() <= maxLaunchArguments && std::ranges::all_of(arguments, [](const QString &arg) {
               return arg.size() <= maxLaunchArgumentSize && !arg.contains(QChar::Null);
           });
}

using OwnerCallback = std::function<void(const QString &)>;

void resolveOwner(QObject *context, const QString &service, OwnerCallback ready, bool activate = true) {
    auto *bus = QDBusConnection::sessionBus().interface();
    if (!bus) {
        ready({});
        return;
    }
    auto *query = new QDBusPendingCallWatcher(bus->asyncCall("GetNameOwner", service), context);
    QObject::connect(
        query, &QDBusPendingCallWatcher::finished, context,
        [context, service, ready, activate](QDBusPendingCallWatcher *watcher) {
            const QDBusPendingReply<QString> owner = *watcher;
            watcher->deleteLater();
            if (owner.isValid() && owner.value().startsWith(':')) {
                ready(owner.value());
                return;
            }
            auto *bus = QDBusConnection::sessionBus().interface();
            if (!activate || !bus || owner.error().name() != "org.freedesktop.DBus.Error.NameHasNoOwner") {
                ready({});
                return;
            }
            auto *start =
                new QDBusPendingCallWatcher(bus->asyncCall("StartServiceByName", service, uint(0)), context);
            QObject::connect(start, &QDBusPendingCallWatcher::finished, context,
                             [context, service, ready](QDBusPendingCallWatcher *attempt) {
                                 attempt->deleteLater();
                                 if (attempt->isError())
                                     ready({});
                                 else
                                     resolveOwner(context, service, ready, false);
                             });
        });
}

const QString screenSaver = QStringLiteral("org.freedesktop.ScreenSaver");
const QString screenSaverPath = QStringLiteral("/org/freedesktop/ScreenSaver");

class IdleInhibitor final : public QDBusServiceWatcher {
public:
    explicit IdleInhibitor(App &app)
        : QDBusServiceWatcher(screenSaver, QDBusConnection::sessionBus(), WatchForOwnerChange, &app) {
        connect(this, &QDBusServiceWatcher::serviceOwnerChanged, this,
                [this](const QString &, const QString &previous, const QString &next) {
                    if (!previous.isEmpty()) {
                        ++generation_;
                        pending_ = false;
                        releaseGrant();
                    }
                    requested_ = false;
                    if (!next.isEmpty())
                        refresh();
                });
        connect(&app, &App::stateChanged, this, &IdleInhibitor::updatePlayback);
        connect(qApp, &QApplication::focusWindowChanged, this, &IdleInhibitor::queueRefresh);
        qApp->installEventFilter(this);
        updatePlayback(app.state());
        refresh();
    }

    ~IdleInhibitor() override { releaseGrant(); }

private:
    struct Grant {
        QString owner;
        uint cookie;
    };
    quint64 generation_ = 0;
    bool playing_ = false;
    bool refreshQueued_ = false;
    bool requested_ = false;
    bool pending_ = false;
    std::optional<Grant> grant_;

    void updatePlayback(const PlayerState &state) {
        const bool playing = state.hasVideo && !state.casting && state.status == PlaybackStatus::Playing;
        if (playing == playing_)
            return;
        playing_ = playing;
        refresh();
    }

    void queueRefresh() {
        if (!refreshQueued_) {
            refreshQueued_ = true;
            QMetaObject::invokeMethod(this, &IdleInhibitor::refresh, Qt::QueuedConnection);
        }
    }

    bool eventFilter(QObject *watched, QEvent *event) override {
        if (refreshQueued_ || !watched->isWidgetType())
            return false;
        switch (event->type()) {
        case QEvent::Show:
        case QEvent::Hide:
        case QEvent::WindowStateChange:
            if (static_cast<QWidget *>(watched)->isWindow() || watched->objectName() == "timedLyrics" ||
                watched->objectName() == "plainLyrics" ||
                (playing_ && watched->objectName() == "videoSurface"))
                queueRefresh();
            break;
        default:
            break;
        }
        return false;
    }

    bool readingLyrics() {
        auto *dialog = qobject_cast<QDialog *>(QApplication::activeWindow());
        if (!dialog || !dialog->isVisible() || dialog->isMinimized())
            return false;
        auto *lyrics = dialog->findChild<QWidget *>(QStringLiteral("timedLyrics"));
        if (lyrics && lyrics->window() == dialog && lyrics->isVisible())
            return true;
        auto *plain = dialog->findChild<QPlainTextEdit *>(QStringLiteral("plainLyrics"));
        if (!plain || plain->window() != dialog || !plain->isVisible())
            return false;
        connect(plain, &QPlainTextEdit::textChanged, this, &IdleInhibitor::queueRefresh,
                Qt::UniqueConnection);
        return !plain->document()->isEmpty();
    }

    static bool visibleVideo() {
        const auto windows = QApplication::topLevelWidgets();
        for (auto *window : windows)
            if (window->objectName() == "detachedVideo")
                return window->isVisible() && !window->isMinimized();
        for (auto *window : windows) {
            if (!window->isVisible() || window->isMinimized())
                continue;
            const auto *surface = window->findChild<QWidget *>(QStringLiteral("videoSurface"));
            if (surface && surface->isVisible())
                return true;
        }
        return false;
    }

    static void release(const Grant &grant) {
        auto call = QDBusMessage::createMethodCall(grant.owner, screenSaverPath, screenSaver, "UnInhibit");
        call << grant.cookie;
        QDBusConnection::sessionBus().send(call);
    }

    void releaseGrant() {
        if (grant_)
            release(*grant_);
        grant_.reset();
    }

    void refresh() {
        refreshQueued_ = false;
        const bool wanted = (playing_ && visibleVideo()) || readingLyrics();
        if (wanted == requested_)
            return;
        requested_ = wanted;
        if (!wanted) {
            releaseGrant();
            return;
        }
        if (pending_ || grant_)
            return;
        pending_ = true;
        resolveOwner(this, screenSaver, [this, generation = generation_](const QString &service) {
            if (generation != generation_)
                return;
            if (service.isEmpty() || !requested_) {
                pending_ = false;
                return;
            }
            inhibit(service);
        });
    }

    void inhibit(const QString &service) {
        auto call = QDBusMessage::createMethodCall(service, screenSaverPath, screenSaver, "Inhibit");
        call << QStringLiteral("Videre") << tr("Watching video or reading lyrics");
        auto *request = new QDBusPendingCallWatcher(QDBusConnection::sessionBus().asyncCall(call), qApp);
        // The window may close before the screen saver grants the request.
        connect(request, &QDBusPendingCallWatcher::finished, request,
                [owner = QPointer<IdleInhibitor>(this), service,
                 generation = generation_](QDBusPendingCallWatcher *watcher) {
                    const QDBusPendingReply<uint> reply = *watcher;
                    watcher->deleteLater();
                    const bool current = owner && owner->generation_ == generation;
                    if (current)
                        owner->pending_ = false;
                    if (reply.isError()) {
                        if (reply.error().type() != QDBusError::ServiceUnknown)
                            qWarning("Videre could not inhibit screen sleep");
                        return;
                    }
                    const Grant grant{service, reply.value()};
                    if (current && owner->requested_)
                        owner->grant_ = grant;
                    else
                        release(grant);
                });
    }
};

const QString notificationService = QStringLiteral("org.freedesktop.Notifications");
const QString notificationPath = QStringLiteral("/org/freedesktop/Notifications");

QDBusMessage notificationCall(const QString &owner, const QString &method) {
    return QDBusMessage::createMethodCall(owner, notificationPath, notificationService, method);
}

using TransferAlert = DesktopServices::TransferAlert;
using Destination = QPair<Page, QString>;

Destination transferDestination(TransferAlert alert) {
    return {Page::Downloads,
            alert == TransferAlert::Failure ? QStringLiteral("failure") : QStringLiteral("progress")};
}

class DesktopNotifications final : public QDBusServiceWatcher {
    Q_OBJECT

public:
    static DesktopNotifications &forApp(App &app) {
        auto *service = app.findChild<DesktopNotifications *>(QString(), Qt::FindDirectChildrenOnly);
        return service ? *service : *new DesktopNotifications(app);
    }

    explicit DesktopNotifications(App &app)
        : QDBusServiceWatcher(notificationService, QDBusConnection::sessionBus(), WatchForOwnerChange, &app),
          app_(app) {
        connect(this, &QDBusServiceWatcher::serviceOwnerChanged, this,
                [this](const QString &, const QString &previous, const QString &) {
                    if (!previous.isEmpty()) {
                        clear();
                        owner_.clear();
                    }
                });
        connect(&app.store(), &Store::profileAboutToChange, this, &DesktopNotifications::clear);
        connect(&app.store(), &Store::instancesChanged, this, [this] {
            revoke({Page::Subscriptions, {}});
            revokeTargets({});
        });
        connect(&app.store(), &Store::collectionChanged, this, [this](const QString &collection) {
            if (collection == "notificationTargets")
                revokeTargets(activeTargets());
        });
        connect(&app, &App::accountSessionChanged, this, [this](const QString &instanceId) {
            const auto instances = app_.store().instances();
            if (instances.isEmpty() || instances.first().id == instanceId) {
                revoke({Page::Subscriptions, {}});
                revoke(transferDestination(TransferAlert::Progress));
                revoke(transferDestination(TransferAlert::Failure));
            }
        });
        connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "incognito")
                clear();
            else if (key == "feedNotifications" && !app_.store().setting(key).toBool())
                revoke({Page::Subscriptions, {}});
            else if (key == "podcastNotifications" && !app_.store().setting(key).toBool())
                revoke({Page::Podcasts, {}});
            else if (key == "downloadNotifications" && !app_.store().setting(key).toBool())
                revoke({Page::Downloads, {}});
            else if (key == "downloadTransferNotifications" && !app_.store().setting(key).toBool()) {
                revoke(transferDestination(TransferAlert::Progress));
                revoke(transferDestination(TransferAlert::Failure));
            }
        });
        auto bus = connection();
        bus.connect(notificationService, notificationPath, notificationService, "ActionInvoked", this,
                    SLOT(action(uint, QString, QDBusMessage)));
        bus.connect(notificationService, notificationPath, notificationService, "NotificationClosed", this,
                    SLOT(closed(uint, uint, QDBusMessage)));
    }

    ~DesktopNotifications() override { clear(); }

    void dismiss(TransferAlert alert) { revoke(transferDestination(alert)); }

    void notify(const Destination &page, const QString &title, const QString &message,
                std::function<void()> retry = {}) {
        if (retry)
            revoke(page);
        queued_.insert(page, {title, message, std::move(retry)});
        if (!owner_.isEmpty()) {
            send(page);
            return;
        }
        if (querying_)
            return;
        querying_ = true;
        resolveOwner(this, notificationService, [this, generation = generation_](const QString &service) {
            if (generation != generation_)
                return;
            if (service.isEmpty()) {
                qWarning("Videre could not reach the desktop notification service");
                clear();
                return;
            }
            getCapabilities(service);
        });
    }

private:
    void getCapabilities(const QString &service) {
        const auto call = notificationCall(service, "GetCapabilities");
        auto *request = new QDBusPendingCallWatcher(connection().asyncCall(call), this);
        connect(request, &QDBusPendingCallWatcher::finished, this,
                [this, service, generation = generation_](QDBusPendingCallWatcher *watcher) {
                    const QDBusPendingReply<QStringList> reply = *watcher;
                    watcher->deleteLater();
                    if (generation != generation_)
                        return;
                    querying_ = false;
                    if (reply.isError()) {
                        queued_.clear();
                        qWarning("Videre could not query desktop notification capabilities");
                        return;
                    }
                    owner_ = service;
                    capabilities_ = reply.value();
                    for (const auto &page : queued_.keys())
                        send(page);
                });
    }

private slots:
    void action(uint id, const QString &name, const QDBusMessage &signal) {
        if (!capabilities_.contains("actions") || signal.service() != owner_)
            return;
        const auto match = std::find(ids_.begin(), ids_.end(), id);
        if (match == ids_.end())
            return;
        const auto page = match.key();
        const bool failed = page == transferDestination(TransferAlert::Failure);
        if (name == "retry" && failed && retry_) {
            ids_.erase(match);
            auto retry = std::exchange(retry_, {});
            return retry();
        }
        if (name != "default")
            return;
        if (failed)
            retry_ = {};
        ids_.erase(match);
        MediaItem destination;
        if (page.first == Page::Subscriptions)
            destination.extra.insert("openFeed", true);
        if (page.first == Page::Details) {
            destination = activeTargets().value(page.second);
            if (destination.id.isEmpty())
                return;
        }
        Q_EMIT app_.windowRequested(QStringLiteral("raise"));
        app_.navigate(page.first, destination);
    }

    void closed(uint id, uint, const QDBusMessage &signal) {
        if (signal.service() == owner_) {
            if (ids_.value(transferDestination(TransferAlert::Failure)) == id)
                retry_ = {};
            ids_.removeIf([id](QMap<Destination, uint>::iterator it) { return it.value() == id; });
        }
    }

private:
    App &app_;
    quint64 generation_ = 0;
    QString owner_;
    QStringList capabilities_;
    struct Notice {
        QString title;
        QString message;
        std::function<void()> retry;
    };
    std::function<void()> retry_;
    QMap<Destination, uint> ids_;
    QMap<Destination, Notice> queued_;
    QMap<Destination, quint64> sending_;
    quint64 nextRequest_ = 0;
    bool querying_ = false;

    static void close(const QString &owner, uint id) {
        auto call = notificationCall(owner, "CloseNotification");
        call << id;
        QDBusConnection::sessionBus().send(call);
    }

    QHash<QString, MediaItem> activeTargets() const {
        QHash<QString, MediaItem> targets;
        const auto &store = app_.store();
        const auto sites = store.instances();
        if (sites.isEmpty() || store.setting("incognito", false).toBool())
            return targets;
        const auto rows = store.items("notificationTargets");
        for (const auto &item : rows) {
            if (item.extra.contains("notificationEndpoint"))
                if (auto target = notificationTarget(sites.first(), item))
                    targets.insert(target->key(), *target);
        }
        return targets;
    }

    void revokeTargets(const QHash<QString, MediaItem> &active) {
        const auto pages = ids_.keys() + sending_.keys() + queued_.keys();
        for (const auto &page : pages)
            if (page.first == Page::Details && !active.contains(page.second))
                revoke(page);
    }

    void revoke(const Destination &page) {
        if (page == transferDestination(TransferAlert::Failure))
            retry_ = {};
        queued_.remove(page);
        sending_.remove(page);
        if (const auto id = ids_.take(page))
            close(owner_, id);
    }

    void clear() {
        ++generation_;
        querying_ = false;
        queued_.clear();
        sending_.clear();
        retry_ = {};
        for (uint id : std::as_const(ids_))
            close(owner_, id);
        ids_.clear();
    }

    void send(const Destination &page) {
        if (sending_.contains(page))
            return;
        const auto requestId = ++nextRequest_;
        sending_.insert(page, requestId);
        auto [title, message, retry] = queued_.take(page);
        auto call = notificationCall(owner_, "Notify");
        QStringList actions;
        if (capabilities_.contains("actions")) {
            actions = {QStringLiteral("default"), tr("Open")};
            if (retry)
                actions << QStringLiteral("retry") << tr("Retry");
        }
        const auto body = capabilities_.contains("body-markup") ? message.toHtmlEscaped() : message;
        QVariantMap hints{{QStringLiteral("desktop-entry"), applicationId}};
        if (page == transferDestination(TransferAlert::Progress)) {
            hints.insert("suppress-sound", true);
            hints.insert("transient", true);
        }
        call << QStringLiteral("Videre") << ids_.value(page) << applicationId << title << body << actions
             << hints << -1;
        auto *request =
            new QDBusPendingCallWatcher(connection().asyncCall(call), QCoreApplication::instance());
        connect(request, &QDBusPendingCallWatcher::finished, request,
                [self = QPointer<DesktopNotifications>(this), owner = owner_, requestId, page,
                 retry = std::move(retry)](QDBusPendingCallWatcher *watcher) {
                    const QDBusPendingReply<uint> reply = *watcher;
                    watcher->deleteLater();
                    const bool valid = !reply.isError() && reply.value();
                    if (!self || self->sending_.value(page) != requestId) {
                        if (valid)
                            close(owner, reply.value());
                        return;
                    }
                    self->sending_.remove(page);
                    if (valid) {
                        const uint previous = self->ids_.value(page);
                        if (previous && previous != reply.value())
                            close(owner, previous);
                        self->ids_.insert(page, reply.value());
                        if (retry)
                            self->retry_ = retry;
                    } else {
                        qWarning("Videre could not deliver the desktop notification");
                    }
                    if (self->queued_.contains(page))
                        self->send(page);
                });
    }
};

} // namespace

DesktopServices::~DesktopServices() {
    if (registered_) {
        auto bus = QDBusConnection::sessionBus();
        bus.unregisterService(applicationId);
        bus.unregisterObject(objectPath);
    }
}

bool DesktopServices::start(const QStringList &arguments) {
    const auto normalized = normalizeArguments(arguments);
    if (started_)
        return OpenArguments(normalized);

    auto bus = QDBusConnection::sessionBus();
    if (bus.isConnected() &&
        bus.registerObject(objectPath, launchInterface, this, QDBusConnection::ExportScriptableSlots)) {
        const auto result = bus.interface()->registerService(applicationId);
        if (result.isValid() && result.value() == QDBusConnectionInterface::ServiceRegistered) {
            registered_ = true;
        } else {
            bus.unregisterObject(objectPath);
            if (result.isValid()) {
                auto call = QDBusMessage::createMethodCall(applicationId, objectPath, launchInterface,
                                                           QStringLiteral("OpenArguments"));
                call << normalized;
                const QDBusReply<bool> reply = bus.call(call, QDBus::Block, activationTimeoutMs);
                if (!reply.isValid() || !reply.value())
                    throw std::runtime_error(
                        "The running Videre window could not receive your request. Please try again.");
                return false;
            }
        }
    }
    if (!registered_)
        qWarning("Session bus unavailable for Videre desktop activation");
    started_ = true;
    if (!normalized.isEmpty())
        pending_.append(normalized);
    return true;
}

bool DesktopServices::OpenArguments(const QStringList &arguments) {
    if (!validEnvelope(arguments))
        return false;
    if (!app_) {
        if (pending_.size() >= maxLaunchArguments)
            return false;
        pending_.append(arguments);
        raisePending_ = true;
    } else {
        Q_EMIT app_->windowRequested(QStringLiteral("raise"));
        dispatchLaunch(*app_, arguments);
    }
    return true;
}

void DesktopServices::attach(App &app) {
    if (app_)
        return;
    app_ = &app;
    installMpris(app, registered_);
    if (registered_ && qobject_cast<QApplication *>(QCoreApplication::instance()))
        new IdleInhibitor(app);
    if (std::exchange(raisePending_, false))
        Q_EMIT app.windowRequested(QStringLiteral("raise"));
    const auto requests = std::exchange(pending_, {});
    for (const auto &request : requests)
        dispatchLaunch(app, request);
}

void DesktopServices::notify(App &app, Page page, const QString &title, const QString &message) {
    if (app.store().setting("incognito", false).toBool())
        return;
    DesktopNotifications::forApp(app).notify({page, {}}, title, message);
}

void DesktopServices::notifyTransfer(App &app, const QString &title, const QString &message,
                                     std::function<void()> retry) {
    if (!app.store().setting("downloadTransferNotifications", false).toBool() ||
        app.store().setting("incognito", false).toBool())
        return;
    const auto kind = retry ? TransferAlert::Failure : TransferAlert::Progress;
    DesktopNotifications::forApp(app).notify(transferDestination(kind), title, message, std::move(retry));
}

void DesktopServices::dismissTransfer(App &app, TransferAlert alert) {
    if (auto *service = app.findChild<DesktopNotifications *>(QString(), Qt::FindDirectChildrenOnly))
        service->dismiss(alert);
}

void DesktopServices::notifyTarget(App &app, const MediaItem &target, const QString &message) {
    if (notificationEnabled(app.store(), target))
        DesktopNotifications::forApp(app).notify({Page::Details, target.key()}, target.title, message);
}

} // namespace videre

#include "desktop_services.moc"
