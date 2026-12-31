#include "platform/download_policy.h"
#include "platform/downloads.h"
#include "platform/playlist_offline.h"

#include <QDBusMessage>
#include <QDBusVirtualObject>
#include <QProcess>
#include <QTemporaryDir>
#include <QtTest>

using namespace videre;

namespace {

const QString properties = QStringLiteral("org.freedesktop.DBus.Properties");
const QString wifi = QStringLiteral("802-11-wireless");
const QString ethernet = QStringLiteral("802-3-ethernet");
constexpr uint connectedGlobal = 70;
constexpr uint connectedLocal = 50;

class FakeService final : public QDBusVirtualObject {
public:
    FakeService(const QString &name, const QString &path) : name(name), path(path) {}

    QString introspect(const QString &) const override { return {}; }

    bool handleMessage(const QDBusMessage &message, const QDBusConnection &bus) override {
        if (message.interface() != properties || message.member() != "GetAll" ||
            message.arguments() != QVariantList{name})
            return false;
        ++reads;
        message.setDelayedReply(true);
        auto reply = message.createReply(QVariant::fromValue(values));
        if (hold) {
            held = reply;
            return true;
        }
        return bus.send(reply);
    }

    bool change(const QDBusConnection &bus, const QVariantMap &updates, const QStringList &invalidated = {}) {
        values.insert(updates);
        auto event = QDBusMessage::createSignal(path, properties, "PropertiesChanged");
        event << name << updates << invalidated;
        return bus.send(event);
    }

    const QString name;
    const QString path;
    QVariantMap values;
    int reads = 0;
    bool hold = false;
    QDBusMessage held;
};

}

class DownloadPolicyTest final : public QObject {
    Q_OBJECT

    QDBusConnection client_ = QDBusConnection::sessionBus();
    QDBusConnection server_ = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "fixtures");
    FakeService network_{"org.freedesktop.NetworkManager", "/org/freedesktop/NetworkManager"};
    FakeService power_{"org.freedesktop.UPower", "/org/freedesktop/UPower"};

private slots:
    void init() {
        for (auto *service : {&network_, &power_}) {
            service->reads = 0;
            service->hold = false;
            QVERIFY(server_.registerVirtualObject(service->path, service));
            QVERIFY(server_.registerService(service->name));
        }
        network_.values = {{"State", connectedGlobal}, {"PrimaryConnectionType", wifi}};
        power_.values = {{"OnBattery", false}};
    }

    void cleanup() {
        for (auto *service : {&network_, &power_}) {
            server_.unregisterService(service->name);
            server_.unregisterObject(service->path);
        }
    }

    void disconnectedBusBlocksOnlyOptIn() {
        DownloadPolicy policy(QDBusConnection("missing-bus"));
        QVERIFY(policy.allowed());
        policy.setRequirements(true, false);
        QVERIFY(!policy.allowed());
        QVERIFY(policy.reason().contains("NetworkManager"));
        policy.setRequirements(false, true);
        QVERIFY(!policy.allowed());
        QVERIFY(policy.reason().contains("UPower"));
        policy.setRequirements(false, false);
        QVERIFY(policy.allowed());
    }

    void busLossRevokesPermission() {
        QProcess daemon;
        daemon.start("dbus-daemon", {"--session", "--nofork", "--print-address=1"});
        QTRY_VERIFY(daemon.canReadLine());
        const auto address = QString::fromUtf8(daemon.readLine()).trimmed();
        QVERIFY(address.startsWith("unix:"));
        auto service = QDBusConnection::connectToBus(address, "private-service");
        auto bus = QDBusConnection::connectToBus(address, "private-client");
        QVERIFY(bus.isConnected());
        QVERIFY(service.registerVirtualObject(power_.path, &power_));
        QVERIFY(service.registerService(power_.name));
        DownloadPolicy policy(bus);
        policy.setRequirements(false, true);
        QTRY_VERIFY(policy.allowed());
        daemon.terminate();
        QTRY_COMPARE(daemon.state(), QProcess::NotRunning);
        QTRY_VERIFY(!bus.isConnected());
        QTRY_VERIFY(!policy.allowed());
        QVERIFY(policy.reason().contains("UPower"));
        QDBusConnection::disconnectFromBus("private-service");
        QDBusConnection::disconnectFromBus("private-client");
    }

    void wifiRequiresGlobalWirelessRoute() {
        DownloadPolicy policy(client_);
        QSignalSpy changes(&policy, &DownloadPolicy::changed);
        policy.setRequirements(false, false);
        QVERIFY(policy.allowed());
        QCOMPARE(changes.size(), 0);
        policy.setRequirements(true, false);
        QVERIFY(!policy.allowed());
        QTRY_VERIFY(policy.allowed());
        QCOMPARE(network_.reads, 1);
        QCOMPARE(power_.reads, 0);
        changes.clear();
        policy.setRequirements(true, false);
        QVERIFY(network_.change(server_, {{"Metered", 1u}}));
        QVERIFY(network_.change(server_, {{"State", connectedLocal}}));
        QTRY_VERIFY(policy.reason().contains("internet"));
        QCOMPARE(changes.size(), 1);
        QVERIFY(network_.change(server_, {{"State", connectedGlobal}, {"PrimaryConnectionType", ethernet}}));
        QTRY_COMPARE(policy.reason(), QString("Waiting for Wi-Fi."));
        QVERIFY(network_.change(server_, {{"PrimaryConnectionType", wifi}}));
        QTRY_VERIFY(policy.allowed());
        QCOMPARE(network_.reads, 1);
        QCOMPARE(changes.size(), 3);
        QVERIFY(network_.change(server_, {{"State", "70"}}));
        QTRY_VERIFY(policy.reason().contains("NetworkManager"));
        policy.setRequirements(false, false);
        QVERIFY(policy.allowed());
    }

    void bothRequirementsAndPowerInvalidation() {
        DownloadPolicy policy(client_);
        power_.values["OnBattery"] = true;
        policy.setRequirements(false, true);
        QTRY_VERIFY(policy.reason().contains("external power"));
        QCOMPARE(network_.reads, 0);
        policy.setRequirements(true, true);
        QTRY_VERIFY(policy.reason().contains("external power"));
        QCOMPARE(power_.reads, 1);
        power_.values.remove("OnBattery");
        QVERIFY(power_.change(server_, {}, {"OnBattery"}));
        QTRY_VERIFY(policy.reason().contains("UPower"));
        QCOMPARE(power_.reads, 2);
        QVERIFY(power_.change(server_, {{"OnBattery", false}}));
        QTRY_VERIFY(policy.allowed());
        QVERIFY(network_.change(server_, {{"PrimaryConnectionType", ethernet}}));
        QTRY_VERIFY(!policy.allowed());
        policy.setRequirements(false, true);
        QVERIFY(policy.allowed());
        QVERIFY(power_.change(server_, {{"OnBattery", true}}));
        QTRY_VERIFY(!policy.allowed());
        policy.setRequirements(false, false);
        QVERIFY(policy.allowed());
    }

    void serviceRestartIgnoresLateSnapshot() {
        DownloadPolicy policy(client_);
        network_.hold = true;
        policy.setRequirements(true, false);
        QTRY_COMPARE(network_.reads, 1);
        QVERIFY(server_.unregisterService(network_.name));
        QTRY_VERIFY(policy.reason().contains("NetworkManager"));
        network_.hold = false;
        network_.values["PrimaryConnectionType"] = ethernet;
        QVERIFY(server_.registerService(network_.name));
        QTRY_COMPARE(policy.reason(), QString("Waiting for Wi-Fi."));
        QSignalSpy changes(&policy, &DownloadPolicy::changed);
        QVERIFY(server_.send(network_.held));
        QVERIFY(network_.change(server_, {{"State", connectedLocal}}));
        QTRY_VERIFY(policy.reason().contains("internet"));
        QCOMPARE(changes.size(), 1);
        QVERIFY(network_.change(server_, {{"State", connectedGlobal}, {"PrimaryConnectionType", wifi}}));
        QTRY_VERIFY(policy.allowed());
        QVERIFY(server_.unregisterService(network_.name));
        QTRY_VERIFY(policy.reason().contains("NetworkManager"));
    }

    void offlinePlaylistFollowsWifiOnRetry() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.filePath("store"));
        network_.values["PrimaryConnectionType"] = ethernet;
        MediaItem song;
        song.kind = Kind::Song;
        song.id = "abcdefghijk";
        song.title = "First song";
        song.isPublic = true;
        store.replace("playlist:Songs", {song});
        App app(store);
        DownloadPolicy policy(client_);
        Downloads downloads(app, nullptr, &policy);
        PlaylistOffline offline(app, downloads);
        QSignalSpy requests(&app, &App::resolveRequested);
        QVERIFY(offline.setEnabled(store.profileId(), "playlist:Songs", true, "original", true));
        QTRY_COMPARE(downloads.waitingReason(), QString("Waiting for Wi-Fi."));
        QCOMPARE(requests.size(), 0);
        QVERIFY(!store.setting("downloadWifiOnly").isValid());
        QVERIFY(network_.change(server_, {{"PrimaryConnectionType", wifi}}));
        QTRY_COMPARE(requests.size(), 1);
        Source failed;
        failed.error = "Fixture download failed";
        emit app.resolved(requests.first().first().toULongLong(), failed);
        QTRY_COMPARE(downloads.state(0), Downloads::State::Failed);
        QCoreApplication::sendPostedEvents(&downloads, QEvent::MetaCall);
        QVERIFY(network_.change(server_, {{"PrimaryConnectionType", ethernet}}));
        downloads.togglePaused(0);
        QTRY_COMPARE(downloads.waitingReason(), QString("Waiting for Wi-Fi."));
        QCOMPARE(requests.size(), 1);
        QVERIFY(network_.change(server_, {{"PrimaryConnectionType", wifi}}));
        QTRY_COMPARE(requests.size(), 2);
    }

    void wifiOnlySongsDoNotBlockOtherJobs() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.filePath("store"));
        store.setSetting("downloadChargingOnly", true);
        network_.values["PrimaryConnectionType"] = ethernet;
        power_.values["OnBattery"] = true;
        App app(store);
        DownloadPolicy policy(client_);
        Downloads downloads(app, nullptr, &policy);
        MediaItem first;
        first.kind = Kind::Song;
        first.id = "abcdefghijk";
        first.title = "First song";
        first.isPublic = true;
        auto second = first;
        second.id = "0123456789a";
        auto video = first;
        video.id = "123456789ab";
        video.kind = Kind::Video;
        auto other = video;
        other.id = "23456789abc";
        app.enqueue({first, second});
        QSignalSpy requests(&app, &App::resolveRequested);
        QSignalSpy cancellations(&app, &App::cancelRequested);
        QVERIFY(downloads.enqueueUpcoming(store.profileId(), {first, second}, "original",
                                          MusicQuality::Highest, true));
        downloads.enqueue(video);
        downloads.enqueue(other);
        const auto status = [&](int row) {
            return downloads.index(row, Downloads::Status).data().toString();
        };
        QTRY_VERIFY(status(2).contains("external power"));
        QCOMPARE(requests.size(), 0);
        QVERIFY(power_.change(server_, {{"OnBattery", false}}));
        QTRY_COMPARE(downloads.state(2), Downloads::State::Resolving);
        QCOMPARE(downloads.state(0), Downloads::State::Queued);
        QCOMPARE(downloads.state(1), Downloads::State::Queued);
        QTRY_COMPARE(status(0), QString("Waiting for Wi-Fi."));
        QCOMPARE(status(3), QString("Queued"));
        QVERIFY(downloads.waitingReason().isEmpty());
        QTRY_COMPARE(requests.size(), 1);
        QVERIFY(network_.change(server_, {{"PrimaryConnectionType", wifi}}));
        QTRY_COMPARE(status(0), QString("Queued"));
        QVERIFY(network_.change(server_, {{"PrimaryConnectionType", ethernet}}));
        QTRY_COMPARE(status(0), QString("Waiting for Wi-Fi."));
        QCOMPARE(cancellations.size(), 0);
        QCOMPARE(requests.size(), 1);
        downloads.togglePaused(2);
        QCOMPARE(downloads.state(3), Downloads::State::Resolving);
        downloads.togglePaused(3);
        QCOMPARE(downloads.waitingReason(), QString("Waiting for Wi-Fi."));
        QVERIFY(network_.change(server_, {{"PrimaryConnectionType", wifi}}));
        QTRY_COMPARE(downloads.state(0), Downloads::State::Resolving);
        QCOMPARE(downloads.state(1), Downloads::State::Queued);
        QVERIFY(network_.change(server_, {{"PrimaryConnectionType", ethernet}}));
        QTRY_COMPARE(downloads.state(0), Downloads::State::Queued);
        QVERIFY(network_.change(server_, {{"PrimaryConnectionType", wifi}}));
        QTRY_COMPARE(downloads.state(0), Downloads::State::Resolving);
        downloads.togglePaused(0);
        QCOMPARE(downloads.state(1), Downloads::State::Resolving);
        QCOMPARE(downloads.state(2), Downloads::State::Paused);
        QCOMPARE(downloads.state(3), Downloads::State::Paused);
        QCOMPARE(network_.reads, 1);
    }

    void resolvingJobFollowsPolicyAndManualPause() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.filePath("store"));
        store.setSetting("downloadWifiOnly", true);
        App app(store);
        DownloadPolicy policy(client_);
        Downloads downloads(app, nullptr, &policy);
        QSignalSpy requests(&app, &App::resolveRequested);
        QSignalSpy cancellations(&app, &App::cancelRequested);
        MediaItem video;
        video.kind = Kind::Video;
        video.id = "abcdefghijk";
        video.title = "Policy fixture";
        downloads.enqueue(video);
        QTRY_COMPARE(requests.size(), 1);
        QCOMPARE(downloads.state(0), Downloads::State::Resolving);
        const auto id = requests.first().first().toULongLong();
        video.id = "0123456789a";
        downloads.enqueue(video);
        downloads.togglePaused(1);
        QCOMPARE(downloads.state(1), Downloads::State::Paused);
        QVERIFY(network_.change(server_, {{"PrimaryConnectionType", ethernet}}));
        QTRY_COMPARE(cancellations.size(), 1);
        QCOMPARE(cancellations.first().first().toULongLong(), id);
        QCOMPARE(downloads.state(0), Downloads::State::Queued);
        QVERIFY(!policy.allowed());
        QVERIFY(downloads.index(0, Downloads::Status).data().toString().contains(policy.reason()));
        emit app.resolved(id, {});
        QCOMPARE(downloads.state(0), Downloads::State::Queued);
        QVERIFY(network_.change(server_, {{"PrimaryConnectionType", wifi}}));
        QTRY_COMPARE(requests.size(), 2);
        QVERIFY(requests.last().first().toULongLong() != id);
        QCOMPARE(downloads.state(0), Downloads::State::Resolving);
        QCOMPARE(downloads.state(1), Downloads::State::Paused);
    }
};

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    const auto args = app.arguments();
    if (args.value(1) != "--isolated")
        return QProcess::execute("dbus-run-session",
                                 QStringList{"--", app.applicationFilePath(), "--isolated"} + args.mid(1));
    DownloadPolicyTest test;
    return QTest::qExec(&test, QStringList{app.applicationFilePath()} + args.mid(2));
}

#include "download_policy_test.moc"
