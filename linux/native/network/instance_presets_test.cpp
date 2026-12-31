#include "core/instance_presets.h"
#include "core/modules.h"

#include <QApplication>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLineEdit>
#include <QListWidget>
#include <QPushButton>
#include <QScopeGuard>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>

using namespace videre;

namespace {

struct Setup {
    QTemporaryDir root;
    Store store{root.path()};
    App app{store};

    Setup() { installNetwork(app); }

    template<typename Test>
    void edit(const QString &key, Test check, bool expected = true) {
        bool opened = false;
        QTimer inspect;
        inspect.setSingleShot(true);
        QObject::connect(&inspect, &QTimer::timeout, &app, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            opened = true;
            const auto close = qScopeGuard([&] { dialog->reject(); });
            auto *list = dialog->findChild<QListWidget *>("accountList");
            auto *buttons = dialog->findChild<QDialogButtonBox *>();
            QVERIFY(list && buttons);
            check(*dialog, *list, *buttons);
        });
        inspect.start(0);
        if (key.isEmpty())
            emit app.accountsRequested();
        else
            emit app.windowRequested("add-instance:" + key);
        QCOMPARE(opened, expected);
    }
};

}

class InstancePresetsTest final : public QObject {
    Q_OBJECT
private slots:
    void welcomeAddsOnlyTheChosenSiteToTheDraft() {
        QCOMPARE(instancePresets().size(), 2);
        for (const auto &preset : instancePresets()) {
            Setup setup;
            setup.edit(preset.key, [&](QDialog &dialog, QListWidget &list, QDialogButtonBox &) {
                QVERIFY(setup.store.instances().isEmpty());
                QCOMPARE(list.count(), 1);
                QVERIFY(list.currentItem());
                QVERIFY(list.currentItem()->text().contains(preset.url.toDisplayString()));
                auto *add = dialog.findChild<QPushButton *>("addPreset-" + preset.key);
                QVERIFY(add && add->isEnabled());
                add->click();
                QCOMPARE(list.count(), 1);
            });
            QVERIFY(setup.store.instances().isEmpty());
        }
    }

    void bothPresetsAreAvailableWithoutEnteringAddresses() {
        Setup setup;
        setup.edit({}, [&](QDialog &dialog, QListWidget &list, QDialogButtonBox &buttons) {
            QCOMPARE(list.count(), 0);
            for (const auto &preset : instancePresets()) {
                auto *add = dialog.findChild<QPushButton *>("addPreset-" + preset.key);
                QVERIFY(add && add->isVisible());
                QCOMPARE(add->text(), preset.name);
                add->click();
            }
            QCOMPARE(list.count(), 2);
            QVERIFY(setup.store.instances().isEmpty());
            buttons.button(QDialogButtonBox::Apply)->click();
            QCOMPARE(setup.store.instances().size(), 2);
            auto *signIn = dialog.findChild<QPushButton *>("signIn");
            auto *hosts = dialog.findChild<QPushButton *>("mediaHosts");
            QVERIFY(signIn && hosts);
            QVERIFY(hosts->isEnabled());
            list.setCurrentRow(0);
            QVERIFY(signIn->isEnabled() && signIn->text().contains("API"));
        });
        auto selected = setup.store.instances();
        QCOMPARE(selected.size(), 2);
        QCOMPARE(selected.at(0).name, "NerdVPN");
        QCOMPARE(selected.at(0).url, QUrl("https://invidious.nerdvpn.de"));
        QCOMPARE(selected.at(1).name, "Choco");
        QCOMPARE(selected.at(1).url, QUrl("https://yt.chocolatemoo53.com"));
        QVERIFY(!selected.at(0).id.isEmpty());
        QVERIFY(selected.at(0).id != selected.at(1).id);
        for (const auto &entry : selected)
            QVERIFY(!entry.options.contains("mediaCompanionOrigins"));
    }

    void existingAccountsAndManualInputSurvivePresetSelection() {
        Setup setup;
        setup.store.setInstances({{"existing", "My server", QUrl("https://yt.chocolatemoo53.com"), {}}});
        setup.edit({}, [&](QDialog &dialog, QListWidget &list, QDialogButtonBox &) {
            auto *address = dialog.findChild<QLineEdit *>("instanceAddress");
            auto *choco = dialog.findChild<QPushButton *>("addPreset-choco");
            QVERIFY(address && choco);
            address->setText("other.example");
            choco->click();
            QCOMPARE(list.count(), 1);
            QCOMPARE(address->text(), "other.example");
            QVERIFY(list.currentItem()->text().contains("My server"));
        });
        QCOMPARE(setup.store.instances().first().id, "existing");
    }

    void noOtherSiteCanOpenTheEditorThroughPresetRouting() {
        Setup setup;
        setup.edit("https://other.example", [](auto &, auto &, auto &) { QFAIL("Unexpected dialog"); }, false);
        QVERIFY(setup.store.instances().isEmpty());
    }
};

QTEST_MAIN(InstancePresetsTest)
#include "instance_presets_test.moc"
