#include "VoiceInput.h"
#include "Navigation.h"
#include "core/app.h"

#include <QApplication>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusVirtualObject>
#include <QDialog>
#include <QLineEdit>
#include <QProcess>
#include <QPushButton>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;

class FakeSpeech final : public SpeechService {
public:
    int starts = 0, cancels = 0;
    void probe() override {}
    void start() override { ++starts; }
    void cancel() override { ++cancels; }
};

class SpeechFixture final : public QDBusVirtualObject {
public:
    QList<QVariantList> starts;
    QList<int> kept, cancelled;

    QString introspect(const QString &) const override { return {}; }

    bool handleMessage(const QDBusMessage &message, const QDBusConnection &bus) override {
        const auto args = message.arguments();
        if (message.interface() == "org.freedesktop.DBus.Properties" && message.member() == "GetAll"
            && args.value(0).toString() == "org.mkiol.Speech") {
            const QVariantMap properties{{"SttModels", QVariantMap{{"fixture", "English"}}},
                                         {"DefaultSttModel", "fixture"}, {"State", 3}};
            return bus.send(message.createReply(QVariant::fromValue(properties)));
        }
        if (message.interface() != "org.mkiol.Speech")
            return false;
        if (message.member() == "SttStartListen2") {
            starts.append(args);
            return bus.send(message.createReply(QVariant::fromValue(int(starts.size()))));
        }
        if (message.member() == "KeepAliveTask") {
            kept.append(args.value(0).toInt());
            constexpr int keepAliveMs = 10'000;
            return bus.send(message.createReply(QVariant::fromValue(keepAliveMs)));
        }
        if (message.member() == "Cancel") {
            cancelled.append(args.value(0).toInt());
            return bus.send(message.createReply());
        }
        return false;
    }
};

class VoiceInputTest final : public QObject {
    Q_OBJECT
private slots:
    void privateSpeechBus() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        App app(store);
        SpeechFixture fixture;
        const QString speech = QStringLiteral("org.mkiol.Speech");
        auto server = QDBusConnection::connectToBus(QDBusConnection::SessionBus, "speech-fixture");
        QVERIFY(server.isConnected());
        QVERIFY(server.registerVirtualObject("/", &fixture));
        QVERIFY(server.registerService(speech));
        QLineEdit field("draft");
        Header header;
        QPushButton mic;
        QSignalSpy submitted(&field, &QLineEdit::returnPressed);
        installVoiceInput(app, &field, &mic, &header);
        for (int task = 1; task <= 3; ++task) {
            QTRY_VERIFY(mic.isVisible() && mic.isEnabled());
            mic.click();
            auto *dialog = mic.findChild<QDialog *>("voiceConsent");
            QVERIFY(dialog && dialog->isVisible());
            QCOMPARE(fixture.starts.size(), task - 1);
            auto *start = dialog->findChild<QPushButton *>("voiceStart");
            QVERIFY(start);
            start->click();
            QTRY_COMPARE(fixture.starts.size(), task);
            const auto args = fixture.starts.last();
            QCOMPARE(args.size(), 4);
            QCOMPARE(args.at(0).toInt(), 2);
            QCOMPARE(args.at(1).toString(), "fixture");
            QTRY_VERIFY(fixture.kept.contains(task));
            if (task == 1) {
                dialog->reject();
                QTRY_COMPARE(fixture.cancelled, QList<int>{1});
                QCOMPARE(field.text(), "draft");
            } else if (task == 2) {
                auto signal = QDBusMessage::createSignal("/", speech, "SttTextDecoded");
                signal << QStringLiteral(" generated words ") << QStringLiteral("en") << task;
                QVERIFY(server.send(signal));
                QTRY_COMPARE(field.text(), "draft generated words");
                QCOMPARE(submitted.size(), 0);
                QCOMPARE(fixture.cancelled, QList<int>{1});
            } else {
                QVERIFY(server.unregisterService(speech));
                QTRY_COMPARE(fixture.cancelled, QList<int>({1, 3}));
                QTRY_VERIFY(mic.isHidden());
                QCOMPARE(field.text(), "draft generated words");
            }
            QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        }
        server.unregisterObject("/");
        QDBusConnection::disconnectFromBus("speech-fixture");
    }

    void consentAndDraft() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        App app(store);
        FakeSpeech service;
        QLineEdit field("existing draft");
        Header header;
        QPushButton mic;
        QSignalSpy submit(&field, &QLineEdit::returnPressed);
        QSignalSpy edited(&field, &QLineEdit::textEdited);
        installVoiceInput(app, &field, &mic, &header, &service);
        QVERIFY(mic.isHidden());
        QVERIFY(mic.shortcut().isEmpty());
        emit service.available(true);
        QVERIFY(mic.isVisible());
        QVERIFY(!mic.shortcut().isEmpty());
        mic.click();
        auto *dialog = mic.findChild<QDialog *>("voiceConsent");
        QVERIFY(dialog);
        QCOMPARE(service.starts, 0);
        emit service.decoded("unsolicited");
        QCOMPARE(field.text(), "existing draft");
        auto *start = dialog->findChild<QPushButton *>("voiceStart");
        QVERIFY(start);
        start->click();
        QCOMPARE(service.starts, 1);
        emit service.decoded(" spoken words ");
        QCOMPARE(field.text(), "existing draft spoken words");
        QCOMPARE(edited.size(), 0);
        QCOMPARE(submit.size(), 0);
        QCOMPARE(service.cancels, 0);
        emit service.available(false);
        QVERIFY(mic.isHidden());
        QVERIFY(mic.shortcut().isEmpty());
    }

    void keyboardShortcutRequiresConsentAndEscapeCancels() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        App app(store);
        FakeSpeech service;
        QLineEdit field("draft");
        Header header;
        QPushButton mic;
        installVoiceInput(app, &field, &mic, &header, &service);
        emit service.available(true);
        mic.activateWindow();
        QTRY_VERIFY(mic.isActiveWindow());
        QTest::keyClick(&mic, Qt::Key_M, Qt::ControlModifier | Qt::ShiftModifier);
        QTRY_VERIFY(mic.findChild<QDialog *>("voiceConsent"));
        auto *dialog = mic.findChild<QDialog *>("voiceConsent");
        QCOMPARE(service.starts, 0);
        auto *start = dialog->findChild<QPushButton *>("voiceStart");
        QVERIFY(start);
        start->setFocus();
        QTest::keyClick(start, Qt::Key_Space);
        QCOMPARE(service.starts, 1);
        QTest::keyClick(dialog, Qt::Key_Escape);
        QCOMPARE(service.cancels, 1);
        emit service.decoded("late");
        QCOMPARE(field.text(), "draft");
    }

    void cancellationAndProfileChange() {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        Store store(root.path());
        App app(store);
        FakeSpeech service;
        QLineEdit field("draft");
        Header header;
        QPushButton mic;
        installVoiceInput(app, &field, &mic, &header, &service);
        emit service.available(true);
        for (int attempt = 0; attempt < 4; ++attempt) {
            mic.click();
            auto *dialog = mic.findChild<QDialog *>("voiceConsent");
            QVERIFY(dialog);
            auto *start = dialog->findChild<QPushButton *>("voiceStart");
            QVERIFY(start);
            start->click();
            if (attempt == 0)
                dialog->reject();
            else if (attempt == 1)
                QVERIFY(store.switchProfile(store.addProfile("Other")));
            else if (attempt == 2) {
                header.setMusic(false);
                QCOMPARE(service.cancels, attempt);
                header.setMusic(true);
            } else {
                field.setText("replacement");
            }
            QCOMPARE(service.cancels, attempt + 1);
            emit service.decoded("late");
            QCOMPARE(field.text(), attempt == 3 ? QStringLiteral("replacement") : QStringLiteral("draft"));
            QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        }
    }
};

int main(int argc, char **argv) {
    QProcess daemon;
    daemon.start("dbus-daemon", {"--session", "--nofork", "--nopidfile", "--print-address=1"});
    if (!daemon.waitForReadyRead() || !daemon.canReadLine()) {
        qCritical() << "Could not start an isolated voice input test bus" << daemon.errorString();
        return 1;
    }
    const auto address = daemon.readLine().trimmed();
    if (!address.startsWith("unix:") || !qputenv("DBUS_SESSION_BUS_ADDRESS", address)) {
        qCritical("Could not isolate the voice input test bus");
        return 1;
    }
    QApplication app(argc, argv);
    VoiceInputTest test;
    const int result = QTest::qExec(&test, argc, argv);
    daemon.terminate();
    daemon.waitForFinished();
    return result;
}

#include "VoiceInputTest.moc"
