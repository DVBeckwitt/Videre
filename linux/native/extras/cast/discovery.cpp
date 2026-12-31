#include "discovery.h"
#include "localhttp.h"

#include <QCoreApplication>
#include <QDBusMessage>
#include <QDBusObjectPath>
#include <QDBusPendingCallWatcher>
#include <QPointer>

namespace videre::cast {
namespace {

constexpr auto avahi = "org.freedesktop.Avahi";
constexpr auto server = "org.freedesktop.Avahi.Server2";
constexpr auto browser = "org.freedesktop.Avahi.ServiceBrowser";
constexpr auto fcast = "_fcast._tcp";
constexpr auto timeoutMs = 6000;
constexpr auto maxResults = 32;

QDBusMessage method(const QString &path, const QString &name) {
    auto message = QDBusMessage::createMethodCall(avahi, path, path == "/" ? server : browser, name);
    message.setAutoStartService(false);
    return message;
}

QString key(int link, int protocol, const QString &name) {
    return QString("%1/%2/").arg(link).arg(protocol) + name;
}

void release(const QDBusConnection &bus, const QString &path) {
    if (!path.isEmpty())
        bus.call(method(path, "Free"), QDBus::NoBlock);
}

}

Discovery::Discovery(QDBusConnection bus, QObject *parent) : QObject(parent), bus_(std::move(bus)) {
    timeout_.setSingleShot(true);
    connect(&timeout_, &QTimer::timeout, this, [this] { finish(!path_.isEmpty()); });
}

Discovery::~Discovery() {
    stop();
}

void Discovery::start() {
    if (started_)
        return;
    active_ = started_ = true;
    if (!bus_.isConnected())
        return failure();
    timeout_.start(timeoutMs);
    auto request = method("/", "ServiceBrowserPrepare");
    request << -1 << -1 << QString(fcast) << QString("local") << uint(0);
    auto *prepare =
        new QDBusPendingCallWatcher(bus_.asyncCall(request, timeoutMs), QCoreApplication::instance());
    connect(prepare, &QDBusPendingCallWatcher::finished, prepare,
            [self = QPointer<Discovery>(this), bus = bus_](QDBusPendingCallWatcher *call) {
                call->deleteLater();
                const auto args = call->reply().arguments();
                const auto path = args.value(0).value<QDBusObjectPath>().path();
                if (!self || !self->active_)
                    return release(bus, path);
                if (call->isError() || path.isEmpty())
                    return self->failure();
                self->path_ = path;
                auto connection = self->bus_;
                if (!connection.connect(avahi, path, browser, "ItemNew", self,
                                        SLOT(serviceFound(int, int, QString, QString, QString, uint))) ||
                    !connection.connect(avahi, path, browser, "ItemRemove", self,
                                        SLOT(serviceLost(int, int, QString, QString, QString, uint))) ||
                    !connection.connect(avahi, path, browser, "AllForNow", self, SLOT(allForNow())) ||
                    !connection.connect(avahi, path, browser, "Failure", self, SLOT(failure())))
                    return self->failure();
                auto *start =
                    new QDBusPendingCallWatcher(connection.asyncCall(method(path, "Start"), timeoutMs), self);
                connect(start, &QDBusPendingCallWatcher::finished, self, [self, start] {
                    start->deleteLater();
                    if (start->isError())
                        self->failure();
                });
            });
}

void Discovery::serviceFound(int link, int protocol, const QString &name, const QString &type,
                             const QString &domain, uint) {
    if (!active_ || listed_ || type != fcast || domain != "local" || name.isEmpty() ||
        services_.size() >= maxResults || resolving_ >= maxResults)
        return;
    const auto id = key(link, protocol, name);
    if (services_.contains(id))
        return;
    const auto revision = ++serial_;
    services_.insert(id, {revision, name.simplified(), {}});
    ++resolving_;
    auto request = method("/", "ResolveService");
    request << link << protocol << name << type << domain << protocol << uint(0);
    auto *resolve = new QDBusPendingCallWatcher(bus_.asyncCall(request, timeoutMs), this);
    connect(resolve, &QDBusPendingCallWatcher::finished, this, [this, resolve, id, revision] {
        resolve->deleteLater();
        --resolving_;
        auto it = services_.find(id);
        if (active_ && !resolve->isError() && it != services_.end() && it->revision == revision) {
            const auto args = resolve->reply().arguments();
            const QHostAddress ip(args.value(7).toString());
            const auto port = args.value(8).toUInt();
            if (localAddress(ip) && !ip.isLoopback() && port > 0 && port <= 65535)
                it->address = Endpoint{ip, quint16(port)}.url().authority();
        }
        ready();
    });
}

void Discovery::serviceLost(int link, int protocol, const QString &name, const QString &type,
                            const QString &domain, uint) {
    if (active_ && type == fcast && domain == "local")
        services_.remove(key(link, protocol, name));
}

void Discovery::allForNow() {
    listed_ = true;
    ready();
}

void Discovery::ready() {
    if (listed_ && resolving_ == 0)
        finish(true);
}

QMap<QString, QString> Discovery::devices() const {
    QMap<QString, QString> devices;
    for (const auto &service : services_) {
        if (!service.address.isEmpty())
            devices.insert(service.address, service.name);
    }
    return devices;
}

void Discovery::failure() {
    finish(false);
}

void Discovery::finish(bool available) {
    if (!active_)
        return;
    stop();
    emit complete(available);
}

void Discovery::stop() {
    active_ = false;
    timeout_.stop();
    release(bus_, std::exchange(path_, {}));
}

}
