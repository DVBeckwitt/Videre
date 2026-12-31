#include "discovery.h"

#include <QDBusMessage>
#include <QDBusObjectPath>
#include <QDBusVirtualObject>
#include <QProcess>
#include <QSignalSpy>
#include <QTest>

using namespace videre::cast;

class Advertisements final : public QDBusVirtualObject {
public:
    QString introspect(const QString &) const override { return {}; }

    bool handleMessage(const QDBusMessage &message, const QDBusConnection &connection) override {
        const auto method = message.member();
        const auto args = message.arguments();
        if (method == "ServiceBrowserPrepare") {
            prepared = args.value(2) == "_fcast._tcp" && args.value(3) == "local";
            connection.send(message.createReply(QVariant::fromValue(QDBusObjectPath("/Browser"))));
        } else if (method == "Start") {
            connection.send(message.createReply());
            send(connection, "ItemNew", "Living room");
            send(connection, "ItemNew", "Living room");
            send(connection, "ItemNew", "Gone");
            send(connection, "ItemRemove", "Gone");
            send(connection, "ItemNew", "Unrelated", "_other._tcp");
            send(connection, "AllForNow");
        } else if (method == "ResolveService") {
            ++resolved;
            const auto ip = args.value(2) == "Gone" ? "192.168.1.11" : "192.168.1.10";
            QVariantList result = args.mid(0, 5);
            result << QString("example.local") << 0 << QString(ip) << quint16(46899);
            connection.send(message.createReply(result));
        } else if (method == "Free") {
            ++released;
            connection.send(message.createReply());
        } else {
            return false;
        }
        return true;
    }

    void send(const QDBusConnection &connection, const QString &event, const QString &name = {},
              const QString &type = "_fcast._tcp") {
        auto signal = QDBusMessage::createSignal("/Browser", "org.freedesktop.Avahi.ServiceBrowser", event);
        if (!name.isEmpty())
            signal << 1 << 0 << name << type << QString("local") << uint(0);
        connection.send(signal);
    }

    bool prepared = false;
    int resolved = 0;
    int released = 0;
};

class DiscoveryTest : public QObject {
    Q_OBJECT
private slots:
    void advertisedServices() {
        QProcess daemon;
        daemon.start("dbus-daemon", {"--session", "--nofork", "--nopidfile", "--print-address=1"});
        QTRY_VERIFY(daemon.canReadLine());
        const auto address = QString::fromUtf8(daemon.readLine().trimmed());
        QVERIFY(!address.isEmpty());
        auto system = QDBusConnection::connectToBus(address, "cast-service");
        auto client = QDBusConnection::connectToBus(address, "cast-client");
        QVERIFY(system.isConnected());
        QVERIFY(client.isConnected());
        QVERIFY(system.registerService("org.freedesktop.Avahi"));
        Advertisements fixture;
        QVERIFY(system.registerVirtualObject("/", &fixture, QDBusConnection::SubPath));
        Discovery search(client);
        QSignalSpy done(&search, &Discovery::complete);
        QVERIFY(!fixture.prepared);
        search.start();
        QTRY_COMPARE(done.size(), 1);
        QVERIFY(done.first().first().toBool());
        QVERIFY(fixture.prepared);
        QCOMPARE(fixture.resolved, 2);
        QCOMPARE(search.devices().size(), 1);
        QCOMPARE(search.devices().value("192.168.1.10:46899"), "Living room");
        QTRY_COMPARE(fixture.released, 1);
        Discovery cancelled(client);
        QSignalSpy stopped(&cancelled, &Discovery::complete);
        cancelled.start();
        cancelled.stop();
        QTRY_COMPARE(fixture.released, 2);
        QCOMPARE(stopped.size(), 0);
        QVERIFY(system.unregisterService("org.freedesktop.Avahi"));
        Discovery unavailable(client);
        QSignalSpy missing(&unavailable, &Discovery::complete);
        unavailable.start();
        QTRY_COMPARE(missing.size(), 1);
        QVERIFY(!missing.first().first().toBool());
        QVERIFY(unavailable.devices().isEmpty());
        QDBusConnection::disconnectFromBus("cast-client");
        QDBusConnection::disconnectFromBus("cast-service");
        daemon.terminate();
        QTRY_COMPARE(daemon.state(), QProcess::NotRunning);
    }
};

QTEST_GUILESS_MAIN(DiscoveryTest)
#include "test_discovery.moc"
