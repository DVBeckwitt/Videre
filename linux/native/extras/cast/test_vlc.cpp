#include "core/modules.h"
#include "localhttp.h"

#include <QApplication>
#include <QDialog>
#include <QFile>
#include <QLabel>
#include <QNetworkAccessManager>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QPointer>
#include <QPushButton>
#include <QSaveFile>
#include <QScopeGuard>
#include <QSignalSpy>
#include <QTabWidget>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>

using namespace videre;
using namespace videre::cast;

namespace {

constexpr auto marker = "VIDERE_CAST_TEST_HANDOFF";

int receiver(QCoreApplication &app) {
    const auto args = app.arguments();
    const auto url = QUrl(args.last(), QUrl::StrictMode);
    if (qEnvironmentVariableIsSet("http_proxy") || qEnvironmentVariableIsSet("ALL_PROXY") ||
        url.scheme() != "http" || url.host() != "127.0.0.1" || url.port() < 1 || url.hasQuery() ||
        url.hasFragment() || !url.userInfo().isEmpty() || !url.path().endsWith("/source.mp4") ||
        !args.contains("--no-one-instance") || !args.contains("--no-media-library") ||
        !args.contains("--no-qt-recentplay") || !args.contains("--start-time=1.250") ||
        args.join(' ').contains("private-title") || args.join(' ').contains("private-file.mp4"))
        return 2;
    QNetworkAccessManager client;
    client.setProxy(QNetworkProxy::NoProxy);
    auto *response = client.get(singleRequest(url));
    QObject::connect(response, &QNetworkReply::finished, &app, [&] {
        if (response->readAll() != "current media")
            return app.exit(3);
        QSaveFile signal(qEnvironmentVariable(marker));
        if (!signal.open(QIODevice::WriteOnly) || signal.write(url.toEncoded()) != url.toEncoded().size() ||
            !signal.commit())
            return app.exit(4);
        if (qEnvironmentVariableIsSet("VIDERE_CAST_TEST_EXIT"))
            app.quit();
    });
    QTimer::singleShot(10000, &app, [&app] { app.exit(5); });
    return app.exec();
}

QDialog *findDialog() {
    for (auto *widget : QApplication::topLevelWidgets()) {
        if (widget->objectName() == "castDialog")
            return qobject_cast<QDialog *>(widget);
    }
    return nullptr;
}

}

class VlcTest : public QObject {
    Q_OBJECT
private slots:
    void handoff_data() {
        QTest::addColumn<QString>("action");
        for (const auto *action :
             {"return", "close-vlc", "paused", "local-resume", "stop", "profile", "missing", "failed"})
            QTest::newRow(action) << QString::fromLatin1(action);
    }

    void handoff() {
        QFETCH(QString, action);
        QTemporaryDir data;
        QVERIFY(data.isValid());
        const auto path = qgetenv("PATH");
        const auto guard = qScopeGuard([path] {
            qputenv("PATH", path);
            qunsetenv(marker);
            qunsetenv("VIDERE_CAST_TEST_EXIT");
        });
        const auto executable = data.filePath("vlc");
        if (action == "failed") {
            QFile broken(executable);
            QVERIFY(broken.open(QIODevice::WriteOnly));
            QVERIFY(broken.write("#!/missing-videre-test-interpreter\n") > 0);
            broken.close();
            QVERIFY(broken.setPermissions(QFileDevice::ExeOwner | QFileDevice::ReadOwner));
        } else if (action != "missing") {
            QVERIFY(QFile::link(QCoreApplication::applicationFilePath(), executable));
        }
        const auto record = data.filePath("handoff");
        qputenv("PATH", data.path().toUtf8());
        qputenv(marker, record.toUtf8());
        if (action == "close-vlc")
            qputenv("VIDERE_CAST_TEST_EXIT", "1");

        QFile file(data.filePath("private-file.mp4"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        QCOMPARE(file.write("current media"), 13);
        file.close();
        MediaItem item;
        item.kind = Kind::LocalVideo;
        item.url = QUrl::fromLocalFile(file.fileName());
        item.title = "private-title";
        item.durationMs = 10000;
        Store store(data.path());
        App app(store);
        QWidget window;
        window.show();
        connect(&app, &App::playRequested, &app, [&](const Source &source, qint64 ms) {
            auto state = app.state();
            state.item = source.item;
            state.status = action == "paused" ? PlaybackStatus::Paused : PlaybackStatus::Playing;
            state.positionMs = ms;
            state.durationMs = item.durationMs;
            state.seekable = state.hasVideo = true;
            app.updateState(state);
        });
        connect(&app, &App::pauseRequested, &app, [&](bool paused) {
            auto state = app.state();
            state.status = paused ? PlaybackStatus::Paused : PlaybackStatus::Playing;
            app.updateState(state);
        });
        installCast(app);
        app.play(item, 1250);
        QTRY_COMPARE(app.source().url, item.url);
        emit app.castRequested();
        QPointer<QDialog> dialog = findDialog();
        QVERIFY(dialog);
        auto *tabs = dialog->findChild<QTabWidget *>();
        auto *launch = dialog->findChild<QPushButton *>("vlcLaunch");
        auto *stop = dialog->findChild<QPushButton *>("vlcStop");
        auto *status = dialog->findChild<QLabel *>("vlcStatus");
        QVERIFY(tabs && launch && stop && status);
        tabs->setCurrentIndex(3);
        QVERIFY(launch->isVisible());
        QVERIFY(!QFile::exists(record));
        QSignalSpy pauses(&app, &App::pauseRequested);
        if (action == "missing") {
            QVERIFY(!launch->isEnabled());
            QVERIFY(!status->text().isEmpty());
        } else {
            launch->click();
        }
        if (action == "failed" || action == "missing") {
            QTRY_VERIFY(launch->isVisible() && tabs->isTabEnabled(0));
            QVERIFY(!status->text().isEmpty());
            QCOMPARE(app.state().status, PlaybackStatus::Playing);
            QVERIFY(pauses.isEmpty());
            QVERIFY(!QFile::exists(record));
            dialog->close();
            QTRY_VERIFY(dialog.isNull());
            return;
        }
        QTRY_VERIFY(QFile::exists(record));
        QFile receipt(record);
        QVERIFY(receipt.open(QIODevice::ReadOnly));
        const QUrl url = QUrl::fromEncoded(receipt.readAll());
        QCOMPARE(url.host(), "127.0.0.1");
        if (action != "close-vlc") {
            QCOMPARE(app.state().status, PlaybackStatus::Paused);
            QVERIFY(!tabs->isTabEnabled(0));
            dialog->close();
            QVERIFY(!dialog->isVisible());
            if (action == "profile") {
                const auto id = store.addProfile("Second");
                QVERIFY(store.switchProfile(id));
            } else if (action == "stop") {
                app.stop();
            } else if (action == "local-resume") {
                app.toggle();
            } else {
                emit app.castRequested();
                QCOMPARE(findDialog(), dialog.data());
                QVERIFY(stop->isVisible());
                stop->click();
            }
        }
        QTRY_VERIFY(!dialog || (launch->isVisible() && tabs->isTabEnabled(0)));
        if (action == "profile" || action == "stop") {
            QCOMPARE(app.state().status, PlaybackStatus::Stopped);
            QCOMPARE(pauses.size(), 1);
        } else if (action == "paused") {
            QCOMPARE(app.state().status, PlaybackStatus::Paused);
            QVERIFY(pauses.isEmpty());
        } else {
            QCOMPARE(app.state().status, PlaybackStatus::Playing);
            QCOMPARE(pauses.size(), 2);
        }
        QNetworkAccessManager client;
        client.setProxy(QNetworkProxy::NoProxy);
        auto *revoked = client.get(singleRequest(url));
        QTRY_VERIFY(revoked->isFinished());
        QVERIFY(revoked->error() != QNetworkReply::NoError);
        if (dialog)
            dialog->close();
        QTRY_VERIFY(dialog.isNull());
    }
};

int main(int argc, char **argv) {
    if (qEnvironmentVariableIsSet(marker)) {
        QCoreApplication app(argc, argv);
        return receiver(app);
    }
    qputenv("http_proxy", "http://127.0.0.1:9");
    qputenv("ALL_PROXY", "http://127.0.0.1:9");
    QApplication app(argc, argv);
    VlcTest test;
    return QTest::qExec(&test, argc, argv);
}

#include "test_vlc.moc"
