#include "core/modules.h"
#include "test_frames.h"
#include "tv.h"
#include <QApplication>
#include <QComboBox>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QLineEdit>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QPointer>
#include <QPushButton>
#include <QScreen>
#include <QSignalSpy>
#include <QTabWidget>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;
using namespace videre::cast;
using namespace videre::cast::test;

static QDialog *castDialog() {
    for (auto *widget : QApplication::topLevelWidgets()) {
        if (widget->objectName() == "castDialog")
            return qobject_cast<QDialog *>(widget);
    }
    return nullptr;
}

class CastDialogTest : public QObject {
    Q_OBJECT
private slots:
    void compactControls() {
        QTemporaryDir data;
        QVERIFY(data.isValid());
        Store store(data.path());
        App app(store);
        installCast(app);
        emit app.castRequested();
        QPointer<QDialog> dialog = castDialog();
        QVERIFY(dialog && dialog->isVisible());
        const auto bounds = dialog->screen()->availableGeometry().size();
        auto *tabs = dialog->findChild<QTabWidget *>();
        auto *close = dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Close);
        for (int i = 0; i < tabs->count(); ++i) {
            tabs->setCurrentIndex(i);
            QCoreApplication::processEvents();
            QCOMPARE(dialog->size(), dialog->size().boundedTo(bounds));
            QVERIFY(close->isVisible());
            QVERIFY(dialog->rect().contains(close->mapTo(dialog, close->rect().bottomRight())));
        }
        close->click();
        QTRY_VERIFY(dialog.isNull());
    }

    void manualReceive_data() {
        QTest::addColumn<bool>("stopWhileLoading");
        QTest::newRow("pause on load") << false;
        QTest::newRow("stop receiving while loading") << true;
    }

    void manualReceive() {
        QFETCH(bool, stopWhileLoading);
        QTemporaryDir data;
        QVERIFY(data.isValid());
        Store store(data.path());
        App app(store);
        QWidget window;
        window.show();
        installCast(app);
        emit app.castRequested();
        QPointer<QDialog> dialog = castDialog();
        QVERIFY(dialog);
        QVERIFY(dialog->isVisible());
        auto *tabs = dialog->findChild<QTabWidget *>();
        auto *buttons = dialog->findChild<QDialogButtonBox *>();
        auto *start = dialog->findChild<QPushButton *>("castStart");
        auto *castStatus = dialog->findChild<QLabel *>("castStatus");
        auto *receive = dialog->findChild<QPushButton *>("receiveToggle");
        auto *local = dialog->findChild<QComboBox *>("receiveAddress");
        auto *status = dialog->findChild<QLabel *>("receiveStatus");
        QVERIFY(tabs && buttons && start && castStatus && receive && local && status);
        auto *close = buttons->button(QDialogButtonBox::Close);
        QVERIFY(close);
        const auto idleAction = close->text();
        QCOMPARE(tabs->count(), 4);
        QCOMPARE(tabs->currentIndex(), 0);
        QVERIFY(castStatus->text().isEmpty());
        start->click();
        QVERIFY(!castStatus->text().isEmpty());
        QVERIFY(local->currentText().isEmpty());
        QVERIFY(status->text().isEmpty());
        tabs->setCurrentIndex(2);
        local->setEditText("127.0.0.1");
        receive->click();
        QVERIFY(!tabs->isTabEnabled(0));
        QVERIFY(close->text() != idleAction);
        const auto details = status->text();
        const auto address = QRegularExpression(R"(127\.0\.0\.1:\d+)").match(details).captured();
        const auto code = QRegularExpression(R"(\b[0-9]{6}\b)").match(details).captured();
        QVERIFY(!address.isEmpty());
        QCOMPARE(code.size(), 6);
        TvSender phone;
        phone.pair(address, code);
        QTRY_VERIFY(phone.paired());
        QVERIFY(!status->text().contains(code));
        dialog->close();
        QVERIFY(!dialog->isVisible());
        QSignalSpy requests(&app, &App::resolveRequested);
        QSignalSpy pauses(&app, &App::pauseRequested);
        phone.load("abcdefgh-12", 4100, stopWhileLoading);
        QTRY_COMPARE(requests.size(), 1);
        QCOMPARE(app.state().item.id, "abcdefgh-12");
        QCOMPARE(app.state().positionMs, 4000);
        if (stopWhileLoading) {
            QSignalSpy cancelled(&app, &App::cancelRequested);
            emit app.castRequested();
            receive->click();
            QCOMPARE(app.state().status, PlaybackStatus::Stopped);
            QCOMPARE(cancelled.size(), 1);
            QCOMPARE(cancelled.first().first(), requests.first().first());
            dialog->close();
            QTRY_VERIFY(dialog.isNull());
            return;
        }
        auto state = app.state();
        state.status = PlaybackStatus::Playing;
        app.updateState(state);
        QCOMPARE(pauses.size(), 1);
        QCOMPARE(pauses.first().first().toBool(), true);
        emit app.castRequested();
        QVERIFY(dialog && dialog->isVisible());
        QCOMPARE(tabs->currentIndex(), 2);
        QVERIFY(!tabs->isTabEnabled(1));
        const auto next = store.addProfile("Second");
        QVERIFY(store.switchProfile(next));
        QTRY_VERIFY(dialog.isNull());
        QVERIFY(app.state().item.id.isEmpty());
    }

    void controls_data() {
        QTest::addColumn<QString>("release");
        for (const auto *action : {"return", "disconnect", "stop", "next", "profile", "paused"})
            QTest::newRow(action) << QString::fromLatin1(action);
    }

    void controls() {
        QFETCH(QString, release);
        QTemporaryDir data;
        QVERIFY(data.isValid());
        QFile file(data.filePath("local.mp4"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        QCOMPARE(file.write("local bytes"), 11);
        file.close();
        MediaItem item;
        item.kind = Kind::LocalVideo;
        item.url = QUrl::fromLocalFile(file.fileName());
        item.title = "Local video";
        item.durationMs = 10000;
        const bool paused = release == "paused";
        QList<bool> localPauses;
        QList<qint64> localSeeks;
        Store store(data.path());
        App app(store);
        QWidget window;
        window.show();
        connect(&app, &App::playRequested, &app, [&](const Source &source, qint64 ms) {
            auto state = app.state();
            state.item = source.item;
            state.status = paused ? PlaybackStatus::Paused : PlaybackStatus::Playing;
            state.positionMs = ms;
            state.durationMs = item.durationMs;
            state.seekable = state.hasVideo = true;
            app.updateState(state);
        });
        connect(&app, &App::pauseRequested, &app, [&](bool value) {
            auto state = app.state();
            if (!state.casting) {
                localPauses.append(value);
                state.status = value ? PlaybackStatus::Paused : PlaybackStatus::Playing;
                app.updateState(state);
            }
        });
        connect(&app, &App::seekRequested, &app, [&](qint64 ms) {
            if (!app.state().casting)
                localSeeks.append(ms);
        });
        installCast(app);
        app.play(item, 1000);
        QTRY_COMPARE(app.source().url, item.url);
        QTcpServer receiver;
        receiver.setProxy(QNetworkProxy::NoProxy);
        QVERIFY(receiver.listen(QHostAddress::LocalHost));
        emit app.castRequested();
        QPointer<QDialog> dialog = castDialog();
        QVERIFY(dialog);
        auto *address = dialog->findChild<QLineEdit *>("fcastAddress");
        auto *start = dialog->findChild<QPushButton *>("castStart");
        auto *stop = dialog->findChild<QPushButton *>("castStop");
        QVERIFY(address && start && stop);
        address->setText(QString("127.0.0.1:%1").arg(receiver.serverPort()));
        start->click();
        QTRY_VERIFY(receiver.hasPendingConnections());
        auto *peer = receiver.nextPendingConnection();
        QTRY_VERIFY(hasFrame(peer));
        QCOMPARE(readFrame(peer), frame(11, {{"version", 3}}));
        QTRY_VERIFY(hasFrame(peer));
        QCOMPARE(readFrame(peer), frame(12));
        peer->write(frame(13));
        QTRY_VERIFY(hasFrame(peer));
        const auto load = QJsonDocument::fromJson(readFrame(peer).sliced(5)).object();
        QCOMPARE(load.value("time").toDouble(), 1.);
        const QUrl url(load.value("url").toString());
        QCOMPARE(url.host(), "127.0.0.1");
        QNetworkAccessManager client;
        client.setProxy(QNetworkProxy::NoProxy);
        auto *reply = client.get(singleRequest(url));
        QTRY_VERIFY(reply->isFinished());
        QCOMPARE(reply->readAll(), "local bytes");
        QVERIFY(!app.state().casting);
        QVERIFY(localPauses.isEmpty());
        peer->write(frame(6, {{"state", 1}, {"time", 1.25}}) + frame(6, {{"state", 1}, {"time", 1.5}}));
        QTRY_VERIFY(app.state().casting);
        QCOMPARE(app.state().positionMs, 1500);
        if (paused) {
            QTRY_VERIFY(hasFrame(peer));
            QCOMPARE(readFrame(peer), frame(2));
            QVERIFY(localPauses.isEmpty());
            QCOMPARE(app.state().status, PlaybackStatus::Paused);
        } else {
            QCOMPARE(localPauses, QList<bool>{true});
            QCOMPARE(app.state().status, PlaybackStatus::Playing);
            dialog->close();
            QVERIFY(!dialog->isVisible());
            app.toggle();
            QTRY_VERIFY(hasFrame(peer));
            QCOMPARE(readFrame(peer), frame(2));
            QCOMPARE(app.state().status, PlaybackStatus::Paused);
            emit app.seekRequested(3500);
            QTRY_VERIFY(hasFrame(peer));
            QCOMPARE(readFrame(peer), frame(5, {{"time", 3.5}}));
            QVERIFY(localSeeks.isEmpty());
            peer->write(frame(6, {{"state", 2}, {"time", 3.5}}));
            QTRY_COMPARE(app.state().positionMs, 3500);
            emit app.castRequested();
            QCOMPARE(castDialog(), dialog.data());
            app.toggle();
            QTRY_VERIFY(hasFrame(peer));
            QCOMPARE(readFrame(peer), frame(3));
            QCOMPARE(app.state().status, PlaybackStatus::Playing);
            QCOMPARE(localPauses, QList<bool>{true});
        }
        if (release == "disconnect") {
            dialog->close();
            peer->disconnectFromHost();
        } else if (release == "stop") {
            app.stop();
        } else if (release == "next") {
            const auto path = data.filePath("second.mp4");
            QVERIFY(file.copy(path));
            item.url = QUrl::fromLocalFile(path);
            app.play(item, 0);
            QTRY_COMPARE(app.source().url, item.url);
        } else if (release == "profile") {
            const auto profile = store.addProfile("Second");
            QVERIFY(store.switchProfile(profile));
        } else {
            stop->click();
        }
        QTRY_VERIFY(!app.state().casting);
        QTRY_COMPARE(peer->state(), QAbstractSocket::UnconnectedState);
        if (release != "disconnect")
            QCOMPARE(peer->readAll(), frame(4));
        if (release == "return" || release == "disconnect") {
            QCOMPARE(localPauses, QList<bool>({true, false}));
            QCOMPARE(localSeeks, QList<qint64>{3500});
            QCOMPARE(app.state().status, PlaybackStatus::Playing);
        } else if (paused) {
            QVERIFY(localPauses.isEmpty());
            QCOMPARE(localSeeks, QList<qint64>{1500});
            QCOMPARE(app.state().status, PlaybackStatus::Paused);
        } else {
            QCOMPARE(localPauses, QList<bool>{true});
            QVERIFY(localSeeks.isEmpty());
            if (release == "stop" || release == "profile")
                QCOMPARE(app.state().status, PlaybackStatus::Stopped);
        }
        if (dialog && release != "disconnect")
            dialog->close();
        QTRY_VERIFY(dialog.isNull());
    }
};

QTEST_MAIN(CastDialogTest)
#include "test_dialog.moc"
