#include "download_policy.h"

#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusServiceWatcher>
#include <QVariantMap>

namespace videre {
namespace {

const QString networkManager = QStringLiteral("org.freedesktop.NetworkManager");
const QString upower = QStringLiteral("org.freedesktop.UPower");
const QString properties = QStringLiteral("org.freedesktop.DBus.Properties");
constexpr uint nmStateConnectedGlobal = 70;

}

class DownloadPolicyMonitor final : public QDBusServiceWatcher {
    Q_OBJECT

public:
    DownloadPolicyMonitor(const QString &service, const QDBusConnection &bus)
        : QDBusServiceWatcher(service, bus, WatchForOwnerChange), service_(service),
          path_("/" + QString(service).replace('.', '/')),
          keys_(service == upower ? QStringList{"OnBattery"}
                                  : QStringList{"State", "PrimaryConnectionType"}) {
        if (!bus.isConnected() ||
            !connection().connect({}, "/org/freedesktop/DBus/Local", "org.freedesktop.DBus.Local",
                                  "Disconnected", this, SLOT(disconnected())) ||
            !connection().connect(service_, path_, properties, "PropertiesChanged", this,
                                  SLOT(propertiesChanged(QString, QVariantMap, QStringList))))
            return;
        connect(this, &QDBusServiceWatcher::serviceOwnerChanged, this,
                [this](const QString &, const QString &, const QString &owner) {
                    refresh(!owner.isEmpty());
                    emit updated();
                });
        refresh(true);
    }

    QString reason() const {
        if (service_ == upower) {
            if (pending_)
                return tr("Checking power source…");
            const auto battery = values_.value("OnBattery");
            if (battery.typeId() != QMetaType::Bool)
                return tr("UPower could not verify the power source.");
            return battery.toBool() ? tr("Waiting for external power.") : QString{};
        }
        if (pending_)
            return tr("Checking Wi-Fi…");
        const auto state = values_.value("State");
        const auto type = values_.value("PrimaryConnectionType");
        if (state.typeId() != QMetaType::UInt || !state.toUInt() || type.typeId() != QMetaType::QString)
            return tr("NetworkManager could not verify Wi-Fi.");
        if (state.toUInt() != nmStateConnectedGlobal)
            return tr("Waiting for internet access over Wi-Fi.");
        return type.toString() != "802-11-wireless" ? tr("Waiting for Wi-Fi.") : QString{};
    }

signals:
    void updated();

private slots:
    void disconnected() {
        refresh(false);
        emit updated();
    }

    void propertiesChanged(const QString &interface, const QVariantMap &changed,
                           const QStringList &invalidated) {
        if (interface != service_)
            return;
        bool relevant = false;
        for (const auto &key : keys_) {
            if (invalidated.contains(key) || (values_.isEmpty() && changed.contains(key))) {
                refresh(true);
                emit updated();
                return;
            }
            if (changed.contains(key)) {
                values_.insert(key, changed.value(key));
                relevant = true;
            }
        }
        if (relevant)
            emit updated();
    }

private:
    void refresh(bool available) {
        values_.clear();
        ++generation_;
        pending_ = available;
        if (!available)
            return;
        auto call = QDBusMessage::createMethodCall(service_, path_, properties, "GetAll");
        call << service_;
        auto *request = new QDBusPendingCallWatcher(connection().asyncCall(call), this);
        connect(request, &QDBusPendingCallWatcher::finished, this,
                [this, generation = generation_](QDBusPendingCallWatcher *watcher) {
                    const QDBusPendingReply<QVariantMap> reply = *watcher;
                    watcher->deleteLater();
                    if (generation != generation_)
                        return;
                    pending_ = false;
                    if (reply.isValid()) {
                        const auto snapshot = reply.value();
                        for (const auto &key : keys_)
                            values_.insert(key, snapshot.value(key));
                    }
                    emit updated();
                });
    }

    const QString service_;
    const QString path_;
    const QStringList keys_;
    QVariantMap values_;
    quint64 generation_ = 0;
    bool pending_ = false;
};

DownloadPolicy::DownloadPolicy(QObject *parent) : QObject(parent) {}

DownloadPolicy::DownloadPolicy(const QDBusConnection &bus, QObject *parent) : QObject(parent), bus_(bus) {}

DownloadPolicy::~DownloadPolicy() = default;

void DownloadPolicy::setRequirements(bool wifiOnly, bool chargingOnly) {
    if ((wifiOnly || chargingOnly) && !bus_)
        bus_ = QDBusConnection::systemBus();
    const auto monitor = [this](auto &target, bool enabled, const QString &service) {
        if (!enabled) {
            target.reset();
        } else if (!target) {
            target = std::make_unique<DownloadPolicyMonitor>(service, *bus_);
            connect(target.get(), &DownloadPolicyMonitor::updated, this, &DownloadPolicy::update);
        }
    };
    monitor(network_, wifiOnly, networkManager);
    monitor(power_, chargingOnly, upower);
    update();
}

void DownloadPolicy::update() {
    const auto wifi = network_ ? network_->reason() : QString{};
    const auto power = power_ ? power_->reason() : QString{};
    if (wifiReason_ == wifi && powerReason_ == power)
        return;
    wifiReason_ = wifi;
    powerReason_ = power;
    emit changed();
}

}

#include "download_policy.moc"
