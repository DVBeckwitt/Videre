#include "network/provider.h"

#include <QApplication>
#include <QCheckBox>
#include <QDialog>
#include <QLineEdit>
#include <QPushButton>
#include <QTest>
#include <QTimer>
#include <QUuid>

using namespace videre;

namespace {

const QString publicSite = "https://invidious.nerdvpn.de";
const QString onionHost = "nerdvpneaggggfdiurknszkbmhvjndks5z5k3g5yp4nhphflh3n3boad.onion";

Instance site(const QString &address = publicSite) {
    return {"fixture", "Test", QUrl(address, QUrl::StrictMode), {}};
}

QByteArray generatedKey() {
    return QByteArray("nvpn_") + QUuid::createUuid().toString(QUuid::Id128).toLatin1();
}

struct Controls {
    QLineEdit *address;
    QLineEdit *entry;
    QCheckBox *remember;
    QPushButton *apply;
    QPushButton *clear;
};

template <typename Edit>
std::optional<ProviderChoice> edit(const Instance &instance, bool configured, Edit action) {
    QObject context;
    QTimer::singleShot(0, &context, [&] {
        auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
        QVERIFY(dialog);
        const Controls controls{dialog->findChild<QLineEdit *>("providerAddress"),
                                dialog->findChild<QLineEdit *>("providerKey"),
                                dialog->findChild<QCheckBox *>("rememberProvider"),
                                dialog->findChild<QPushButton *>("applyProvider"),
                                dialog->findChild<QPushButton *>("clearProvider")};
        if (controls.address && controls.entry && controls.remember && controls.apply && controls.clear)
            action(controls);
        else
            QTest::qFail("Missing provider controls", __FILE__, __LINE__);
        if (dialog->isVisible())
            dialog->reject();
    });
    return editProvider(instance, configured, nullptr);
}

}

class ProviderTest final : public QObject {
    Q_OBJECT

  private slots:
    void approvedOrigins() {
        const auto key = generatedKey();
        const QStringList allowed{publicSite,
                                  "HTTPS://INVIDIOUS.NERDVPN.DE:443/",
                                  "http://" + onionHost,
                                  "http://" + onionHost + ":80/",
                                  "https://" + onionHost,
                                  "https://" + onionHost + ":443/"};
        for (const auto &address : allowed) {
            const auto instance = site(address);
            QVERIFY2(providerInstance(instance), qPrintable(address));
            const auto headers = providerHeaders(instance, key);
            QCOMPARE(headers.size(), 1);
            QVERIFY(headers.value("X-Invidious-Token") == key);
        }
    }

    void invalidOrigins() {
        const auto key = generatedKey();
        const QStringList denied{"",
                                 "https://example.org",
                                 "http://invidious.nerdvpn.de",
                                 "https://www.invidious.nerdvpn.de",
                                 "https://@invidious.nerdvpn.de",
                                 "https://name@invidious.nerdvpn.de",
                                 publicSite + ":80",
                                 publicSite + ":444",
                                 publicSite + ".",
                                 publicSite + ".example",
                                 publicSite + "/other",
                                 publicSite + "//",
                                 publicSite + "/%2F",
                                 publicSite + "?",
                                 publicSite + "#",
                                 "http://" + onionHost + ":443",
                                 "https://" + onionHost + ":80",
                                 "https://sub." + onionHost,
                                 "http://" + onionHost + "/preferences",
                                 "https://" + onionHost + "?test"};
        for (const auto &address : denied) {
            const auto instance = site(address);
            QVERIFY2(!providerInstance(instance), qPrintable(address));
            QVERIFY(providerHeaders(instance, key).isEmpty());
        }
        auto missing = site();
        missing.id.clear();
        QVERIFY(!providerInstance(missing));
        QVERIFY(providerHeaders(missing, key).isEmpty());
        QVERIFY(!edit(missing, true, [](const Controls &) { QFAIL("Unbound account opened setup"); }));
    }

    void exactKeyFormat() {
        const auto key = generatedKey();
        QVERIFY(providerKeyValid(key));
        QVERIFY(providerKeyValid(key.left(5) + key.mid(5).toUpper()));
        const QList<QByteArray> invalid{{},         key.toUpper(), key.left(key.size() - 1),
                                        key + '0',  key + '\r',    '\n' + key,
                                        key.mid(1), key + ' '};
        for (const auto &value : invalid) {
            QVERIFY(!providerKeyValid(value));
            QVERIFY(providerHeaders(site(), value).isEmpty());
        }
        for (const char c : {'-', '_', ':', ' ', '\t', '\0', '\r', '\n', char(0xff)}) {
            auto malformed = key;
            malformed[6] = c;
            QVERIFY(!providerKeyValid(malformed));
            QVERIFY(providerHeaders(site(), malformed).isEmpty());
        }
    }

    void manualSetup_data() {
        QTest::addColumn<QString>("origin");
        QTest::addColumn<bool>("remember");
        QTest::newRow("session only") << publicSite << false;
        QTest::newRow("keyring opt-in") << publicSite << true;
        QTest::newRow("Tor HTTP") << "http://" + onionHost << false;
        QTest::newRow("Tor HTTPS") << "https://" + onionHost << true;
    }

    void manualSetup() {
        QFETCH(QString, origin);
        QFETCH(bool, remember);
        const auto key = generatedKey();
        const auto result = edit(site(origin), false, [&](const Controls &ui) {
            QVERIFY(ui.address->isReadOnly());
            QCOMPARE(ui.address->text(), origin + "/preferences#api-access");
            QCOMPARE(ui.entry->echoMode(), QLineEdit::Password);
            QVERIFY(ui.entry->inputMethodHints().testFlag(Qt::ImhSensitiveData));
            QVERIFY(ui.entry->inputMethodHints().testFlag(Qt::ImhNoPredictiveText));
            QVERIFY(ui.entry->text().isEmpty());
            QVERIFY(!ui.remember->isChecked());
            QVERIFY(!ui.clear->isEnabled());
            QVERIFY(!ui.apply->isEnabled());
            ui.entry->setText(QString::fromLatin1(key) + "!");
            QVERIFY(!ui.apply->isEnabled());
            ui.entry->setText("  " + QString::fromLatin1(key) + "  ");
            QVERIFY(ui.apply->isEnabled());
            ui.remember->setChecked(remember);
            ui.apply->click();
        });
        QVERIFY(result.has_value());
        QVERIFY(result->key == key);
        QCOMPARE(result->remember, remember);
    }

    void cancelAndClearAreDistinct() {
        const auto cancelled = edit(site(), true, [](const Controls &ui) {
            QVERIFY(ui.entry->text().isEmpty());
            QVERIFY(!ui.remember->isChecked());
            QVERIFY(ui.clear->isEnabled());
            ui.entry->setText(QString::fromLatin1(generatedKey()));
            QVERIFY(ui.apply->isEnabled());
        });
        QVERIFY(!cancelled);
        const auto cleared = edit(site(), true, [](const Controls &ui) {
            ui.entry->setText(QString::fromLatin1(generatedKey()));
            ui.remember->setChecked(true);
            ui.clear->click();
        });
        QVERIFY(cleared.has_value());
        QVERIFY(cleared->key.isEmpty());
        QVERIFY(!cleared->remember);
    }
};

QTEST_MAIN(ProviderTest)
#include "provider_test.moc"
