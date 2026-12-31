#include "network/accounts.h"
#include "network/backup_checks.h"
#include "network/transport.h"

#include <QDialog>
#include <QListWidget>
#include <QPointer>
#include <QPushButton>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;

namespace {

const QByteArray stats = R"({"software":{"name":"invidious","version":"fixture"}})";

QByteArray response(const QByteArray &body, const QByteArray &status = "200 OK",
                    const QByteArray &headers = "Content-Type: application/json\r\n") {
    return "HTTP/1.1 " + status + "\r\n" + headers +
           "Connection: close\r\nContent-Length: " + QByteArray::number(body.size()) + "\r\n\r\n" + body;
}

class Site final : public QTcpServer {
public:
    Site() {
        setProxy(QNetworkProxy::NoProxy);
        if (!listen(QHostAddress::LocalHost))
            qFatal("Could not bind the loopback fixture.");
        connect(this, &QTcpServer::newConnection, this, [this] {
            while (auto *socket = nextPendingConnection()) {
                connect(socket, &QTcpSocket::readyRead, this, [this, socket] {
                    if (!socket->peek(65536).contains("\r\n\r\n"))
                        return;
                    requests.append(socket->readAll());
                    if (!answer.isEmpty()) {
                        socket->write(answer);
                        socket->disconnectFromHost();
                    }
                });
                connect(socket, &QTcpSocket::disconnected, this, [this] { ++closed; });
            }
        });
    }

    QUrl url() const { return QUrl("http://127.0.0.1:" + QString::number(serverPort())); }

    Instance instance(const QString &id, QJsonObject options = {}) const { return {id, id, url(), options}; }

    QByteArray answer = response(stats);
    QList<QByteArray> requests;
    int closed = 0;
};

class NoVault final : public SessionVault {
public:
    void request(Action, const QString &, const QString &, const QByteArray &, QObject *,
                 Completion) override {
        QFAIL("A public statistics check must not use the account vault.");
    }
};

struct Fixture {
    QTemporaryDir root;
    Site primary, first, second;
    Store store{root.path()};
    NoVault vault;
    Accounts accounts{store, nullptr, vault};
    Transport transport;
    QPointer<QDialog> dialog;
    QListWidget *list = nullptr;
    QPushButton *start = nullptr;

    ~Fixture() { delete dialog.data(); }

    bool open() {
        dialog = showBackupChecks(accounts, store, transport, nullptr);
        if (!dialog)
            return false;
        list = dialog->findChild<QListWidget *>("backupList");
        start = dialog->findChild<QPushButton *>("startChecks");
        return list && start;
    }

    void savePair() {
        store.setInstances({primary.instance("primary"), first.instance("first", {{"watchBackup", 1}}),
                            second.instance("second", {{"watchBackup", 2}})});
    }

    QListWidgetItem *row(const Site &site) const {
        const auto matches = list->findItems(site.url().toString(), Qt::MatchContains);
        return matches.size() == 1 ? matches.first() : nullptr;
    }

    QString state(const Site &site) const {
        auto *item = row(site);
        return item ? item->data(Qt::UserRole).toString() : QString{};
    }
};

}

class BackupChecksTest final : public QObject {
    Q_OBJECT
private slots:
    void savedPublicRoutesOnly() {
        Fixture f;
        Site music, download, unused;
        auto watch = f.first.instance("watch", {{"watchBackup", 1}});
        watch.url.setPath("/nested/");
        f.store.setInstances(
            {f.primary.instance("default"), watch, f.second.instance("shared-watch", {{"watchBackup", 2}}),
             f.second.instance("shared-music", {{"musicBackup", 1}}),
             music.instance("music", {{"musicBackup", 2}}),
             download.instance("download", {{"downloadBackup", 1}}), unused.instance("unused")});
        QVERIFY(f.open());
        QCOMPARE(f.dialog->objectName(), "backupChecks");
        QVERIFY(f.dialog->isVisible());
        QVERIFY(f.dialog->testAttribute(Qt::WA_DeleteOnClose));
        QCOMPARE(f.dialog->windowModality(), Qt::WindowModal);
        QCOMPARE(f.list->count(), 3);
        for (const auto *site : {&f.first, &f.second, &music})
            QCOMPARE(f.state(*site), "pending");
        QVERIFY(f.row(f.first)->text().contains("Watch"));
        QVERIFY(f.row(f.first)->text().contains("/nested"));
        QVERIFY(!f.row(f.first)->text().contains("Music"));
        QVERIFY(f.row(f.second)->text().contains("Watch"));
        QVERIFY(f.row(f.second)->text().contains("Music"));
        QVERIFY(f.row(music)->text().contains("Music"));
        QVERIFY(!f.row(music)->text().contains("Watch"));
        QVERIFY(f.start->isEnabled());
        QCoreApplication::processEvents();
        QVERIFY(f.first.requests.isEmpty() && f.second.requests.isEmpty() && music.requests.isEmpty());
        f.start->click();
        QTRY_VERIFY(f.start->isEnabled());
        for (const auto *site : {&f.first, &f.second, &music}) {
            QCOMPARE(f.state(*site), "ok");
            QCOMPARE(site->requests.size(), 1);
            const auto request = site->requests.first().toLower();
            const auto path = site == &f.first ? "/nested/api/v1/stats" : "/api/v1/stats";
            QVERIFY(request.startsWith(QByteArray("get ") + path + " http/"));
            QVERIFY(!request.contains("\r\nauthorization:"));
            QVERIFY(!request.contains("\r\nproxy-authorization:"));
            QVERIFY(!request.contains("\r\nx-invidious-token:"));
            QVERIFY(!request.contains("\r\ncookie:"));
        }
        QVERIFY(f.primary.requests.isEmpty());
        QVERIFY(download.requests.isEmpty());
        QVERIFY(unused.requests.isEmpty());
    }

    void unavailableRoutes_data() {
        QTest::addColumn<QString>("mode");
        for (const auto *mode : {"none", "conflict", "same-origin", "invalid-proxy", "incognito"})
            QTest::newRow(mode) << QString(mode);
    }

    void unavailableRoutes() {
        QFETCH(QString, mode);
        Fixture f;
        auto primary = f.primary.instance("primary");
        auto backup = f.first.instance("backup", {{"watchBackup", 1}});
        if (mode == "same-origin")
            backup.url = primary.url;
        if (mode == "none")
            backup.options = {{"downloadBackup", 1}};
        QList<Instance> instances{primary, backup};
        if (mode == "conflict")
            instances.append(f.second.instance("conflict", {{"watchBackup", 1}}));
        f.store.setInstances(instances);
        if (mode == "invalid-proxy") {
            f.store.setSetting("network/proxyPort", 0);
            f.store.setSetting("network/proxyEnabled", true);
        }
        if (mode == "incognito")
            f.store.setSetting("incognito", true);
        QVERIFY(f.open());
        if (mode != "incognito")
            QCOMPARE(f.list->count(), 0);
        QVERIFY(!f.start->isEnabled());
        f.start->click();
        QCoreApplication::processEvents();
        QVERIFY(f.primary.requests.isEmpty() && f.first.requests.isEmpty() && f.second.requests.isEmpty());
    }

    void rejectedResponses_data() {
        QTest::addColumn<QByteArray>("answer");
        QTest::newRow("broken") << response("{");
        QTest::newRow("list") << response("[]");
        QTest::newRow("missing-name") << response(R"({"software":{}})");
        QTest::newRow("different-api") << response(R"({"software":{"name":"other"}})");
        QTest::newRow("explicit-error") << response(R"({"software":{"name":"invidious"},"error":"offline"})");
        QTest::newRow("web-page") << response(stats, "200 OK", "Content-Type: text/html\r\n");
        QTest::newRow("challenge") << response(stats, "200 OK", "WWW-Authenticate: Basic\r\n");
        QTest::newRow("forbidden") << response(stats, "403 Forbidden");
        QTest::newRow("unavailable") << response(stats, "503 Service Unavailable");
        QTest::newRow("stats-body-limit") << response(stats.leftJustified(64 * 1024 + 1, ' '));
        QTest::newRow("oversized") << QByteArray("HTTP/1.1 200 OK\r\nContent-Length: 99999999\r\n\r\n");
    }

    void rejectedResponses() {
        QFETCH(QByteArray, answer);
        Fixture f;
        f.first.answer = answer;
        f.savePair();
        QVERIFY(f.open());
        f.start->click();
        QTRY_COMPARE(f.state(f.second), "ok");
        QCOMPARE(f.state(f.first), "failed");
        QCOMPARE(f.first.requests.size(), 1);
        QCOMPARE(f.second.requests.size(), 1);
        QVERIFY(f.primary.requests.isEmpty());
    }

    void redirectsStayUnfollowed() {
        Fixture f;
        f.first.answer =
            response(stats, "302 Found", "Location: " + f.primary.url().toEncoded() + "/redirected\r\n");
        f.savePair();
        QVERIFY(f.open());
        f.start->click();
        QTRY_COMPARE(f.state(f.second), "ok");
        QCOMPARE(f.state(f.first), "failed");
        QCOMPARE(f.first.requests.size(), 1);
        QVERIFY(f.primary.requests.isEmpty());
    }

    void retryAfterOnlySkipsTheRefusingOrigin() {
        Fixture f;
        f.first.answer = response(stats, "429 Too Many Requests", "Retry-After: 60\r\n");
        f.savePair();
        QVERIFY(f.open());
        f.start->click();
        QTRY_COMPARE(f.state(f.second), "ok");
        QCOMPARE(f.state(f.first), "failed");
        QVERIFY(f.start->isEnabled());
        f.first.answer = response(stats);
        f.start->click();
        QTRY_COMPARE(f.second.requests.size(), 2);
        QTRY_VERIFY(f.start->isEnabled());
        QCOMPARE(f.state(f.second), "ok");
        QCOMPARE(f.state(f.first), "failed");
        QCOMPARE(f.first.requests.size(), 1);
        QVERIFY(f.primary.requests.isEmpty());
    }

    void repeatedOpenReusesOnlyTheActiveDialog() {
        Fixture f;
        f.savePair();
        f.first.answer.clear();
        QVERIFY(f.open());
        const auto initial = f.dialog;
        f.start->click();
        QTRY_COMPARE(f.first.requests.size(), 1);
        QVERIFY(f.open());
        QCOMPARE(f.dialog.data(), initial.data());
        QCOMPARE(f.state(f.first), "checking");
        QVERIFY(!f.start->isEnabled());
        f.start->click();
        f.dialog->reject();
        f.first.answer = response(stats);
        QVERIFY(f.open());
        QVERIFY(f.dialog.data() != initial.data());
        QCOMPARE(f.state(f.first), "pending");
        f.start->click();
        QTRY_VERIFY(initial.isNull());
        QTRY_COMPARE(f.state(f.second), "ok");
        QCOMPARE(f.state(f.first), "ok");
        QCOMPARE(f.first.requests.size(), 2);
        QCOMPARE(f.second.requests.size(), 1);
        QVERIFY(f.primary.requests.isEmpty());
    }

    void cancelPending_data() {
        QTest::addColumn<QString>("reason");
        for (const auto *reason : {"close", "profile", "routes", "incognito", "proxy"})
            QTest::newRow(reason) << QString(reason);
    }

    void cancelPending() {
        QFETCH(QString, reason);
        Fixture f;
        f.first.answer.clear();
        f.savePair();
        QVERIFY(f.open());
        f.start->click();
        QTRY_COMPARE(f.first.requests.size(), 1);
        QCOMPARE(f.state(f.first), "checking");
        QCOMPARE(f.state(f.second), "pending");
        QVERIFY(!f.start->isEnabled());
        f.start->click();
        if (reason == "profile")
            QVERIFY(f.store.switchProfile(f.store.addProfile("Other")));
        else if (reason == "routes")
            f.store.setInstances({f.primary.instance("primary")});
        else if (reason == "proxy") {
            f.store.setSetting("network/proxyPort", 0);
            f.store.setSetting("network/proxyEnabled", true);
        } else if (reason == "incognito")
            f.store.setSetting("incognito", true);
        else
            f.dialog->close();
        QTRY_VERIFY(f.dialog.isNull());
        QTRY_COMPARE(f.first.closed, 1);
        QCOMPARE(f.first.requests.size(), 1);
        QVERIFY(f.primary.requests.isEmpty() && f.second.requests.isEmpty());
    }
};

QTEST_MAIN(BackupChecksTest)
#include "backup_checks_test.moc"
