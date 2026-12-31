#include "network/accounts.h"
#include "network/companions.h"
#include "network/transport.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDesktopServices>
#include <QDialog>
#include <QDialogButtonBox>
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QLineEdit>
#include <QListWidget>
#include <QPushButton>
#include <QScopeGuard>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>
#include <QUuid>

using namespace videre;

namespace {

Instance account(const QString &id, QJsonObject options = {}) {
    return {id, id, QUrl("https://" + id + ".example"), options};
}

QStringList ids(const QList<Instance> &instances) {
    QStringList result;
    for (const auto &entry : instances)
        result.append(entry.id);
    return result;
}

}

class AccountsTest final : public QObject {
    Q_OBJECT
signals:
    void directoryRequested(const QUrl &url);

private slots:
    void normalize() {
        QCOMPARE(normalizedInstance("  FIRST.example/sub/ "), QUrl("https://first.example/sub"));
        QCOMPARE(normalizedInstance("https://FIRST.example:443/"), QUrl("https://first.example"));
        QCOMPARE(normalizedInstance("http://[::1]:8899"), QUrl("http://[::1]:8899"));
        for (const auto *invalid :
             {"", "https://", "https://first.example:0", "ftp://first.example", "https://first.example?",
              "https://first.example#", "https://name@first.example", "https://@first.example",
              "https://first.example/x/../login", "https://first.example/%2f",
              "https://first.example/invalid path", "https://youtu.be", "https://ytimg.com.",
              "https://i.YOUTUBE.com.", "https://video.google.co.uk", "https://ggpht.com",
              "https://sub.googlevideo.com", "https://youtube.com.au"})
            QVERIFY2(normalizedInstance(invalid).isEmpty(), invalid);
        QVERIFY(!isRestrictedHost("notyoutube.com"));
        QVERIFY(!isRestrictedHost("googlevideo.com.example"));
        QVERIFY(isRestrictedHost(QStringLiteral("music.youtube。com")));
    }

    void explicitRouting() {
        QTemporaryDir root;
        Store store(root.path());
        Accounts accounts(store);
        QVERIFY(accounts.instance({}).id.isEmpty());
        QVERIFY(accounts.routes(false, true).isEmpty());
        auto first = account("first", {{"musicBackup", 1}});
        auto second = account("second", {{"watchBackup", 2}, {"musicPrimary", true}});
        auto third = account("third", {{"watchBackup", 1}, {"downloadBackup", 1}});
        store.setInstances({first, second, third, account("other")});
        QCOMPARE(accounts.instance({}).id, first.id);
        QCOMPARE(accounts.instance("third").url, third.url);
        QCOMPARE(accounts.instance("missing").url, QUrl{});
        QCOMPARE(ids(accounts.routes(false, false)), QStringList{"first"});
        QCOMPARE(ids(accounts.routes(true, false)), QStringList{"second"});
        QCOMPARE(ids(accounts.routes(false, true)), QStringList({"first", "third", "second"}));
        QCOMPARE(ids(accounts.routes(true, true)), QStringList({"second", "first"}));
        QCOMPARE(ids(accounts.downloadRoutes(false)), QStringList{"first"});
        QCOMPARE(ids(accounts.downloadRoutes(true)), QStringList({"first", "third"}));
        QVERIFY(!accounts.ranked(true));
        store.setSetting("network/rankMusic", true);
        QVERIFY(accounts.ranked(true));
        QVERIFY(!accounts.ranked(false));
        store.setInstances({first, second, third, account("ambiguous", {{"watchBackup", 2}})});
        QCOMPARE(ids(accounts.routes(false, true)), QStringList({"first", "third"}));
        third.url = QUrl("https://first.example:443/sub");
        store.setInstances({first, second, third});
        QCOMPARE(ids(accounts.routes(false, true)), QStringList({"first", "second"}));
        first.options["musicPrimary"] = true;
        store.setInstances({first, second, third});
        QVERIFY(accounts.routes(true, true).isEmpty());
        first.url = QUrl("https://www.youtube.com");
        store.setInstances({first, second});
        QVERIFY(accounts.routes(false, true).isEmpty());
        QVERIFY(accounts.instance({}).url.isEmpty());
    }

    void invalidProxyNeverUsesDirect() {
        QTemporaryDir root;
        Store store(root.path());
        auto onion = account("onion");
        onion.url = QUrl("http://instance.onion");
        store.setInstances({onion, account("other", {{"watchBackup", 1}})});
        Accounts accounts(store);
        QCOMPARE(accounts.proxy().type(), QNetworkProxy::NoProxy);
        QVERIFY(profileProxy(store) == accounts.proxy());
        QVERIFY(accounts.instance({}).id.isEmpty());
        QVERIFY(accounts.routes(false, true).isEmpty());
        store.setSetting("network/proxyEnabled", true);
        QVERIFY(profileProxy(store) == accounts.proxy());
        QCOMPARE(accounts.proxy().type(), QNetworkProxy::Socks5Proxy);
        QVERIFY(accounts.proxy().capabilities().testFlag(QNetworkProxy::HostNameLookupCapability));
        QCOMPARE(ids(accounts.routes(false, true)), QStringList({"onion", "other"}));
        for (const auto *invalid : {"", "https://proxy.example", "host:port", "proxy.local/path",
                                    "youtube.com", "proxy.onion", "proxy example"}) {
            store.setSetting("network/proxyHost", invalid);
            QVERIFY2(!profileProxy(store), invalid);
            QCOMPARE(accounts.proxy().type(), QNetworkProxy::Socks5Proxy);
            QVERIFY2(accounts.instance("other").id.isEmpty(), invalid);
            QVERIFY(accounts.downloadRoutes(false).isEmpty());
        }
        store.setSetting("network/proxyHost", "::1");
        store.setSetting("network/proxyPort", 65536);
        QVERIFY(!profileProxy(store));
        QVERIFY(accounts.instance("other").id.isEmpty());
        store.setSetting("network/proxyPort", 1080);
        QVERIFY(profileProxy(store) == accounts.proxy());
        QCOMPARE(accounts.proxy().port(), 1080);
        QCOMPARE(accounts.instance("other").id, "other");
    }

    void profileSwitchAndRestart() {
        QTemporaryDir root;
        {
            Store store(root.path());
            Accounts accounts(store);
            QSignalSpy changed(&accounts, &Accounts::changed);
            const auto original = store.profileId();
            store.setInstances({account("saved")});
            store.setSetting("country", "ca");
            store.setSetting("network/language", "fr-CA");
            QCOMPARE(accounts.region(), "CA");
            QCOMPARE(accounts.language(), "fr-CA");
            const auto another = store.addProfile("Another");
            changed.clear();
            QVERIFY(store.switchProfile(another));
            QVERIFY(!changed.isEmpty());
            QVERIFY(accounts.routes(false, true).isEmpty());
            QCOMPARE(accounts.region(), "US");
            QCOMPARE(accounts.language(), "en");
            QVERIFY(store.switchProfile(original));
        }
        Store reopened(root.path());
        Accounts accounts(reopened);
        QCOMPARE(ids(accounts.routes(false, true)), QStringList{"saved"});
        QCOMPARE(accounts.language(), "fr-CA");
    }

    void loginUsesAppliedProxyOnly() {
        QTemporaryDir root;
        Store store(root.path());
        store.setInstances({account("primary")});
        Accounts accounts(store);
        QTimer::singleShot(0, &accounts, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([dialog] { dialog->reject(); });
            auto *signIn = dialog->findChild<QPushButton *>("signIn");
            auto *enable = dialog->findChild<QCheckBox *>("proxyEnabled");
            auto *host = dialog->findChild<QLineEdit *>("proxyHost");
            auto *apply = dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Apply);
            QVERIFY(signIn && enable && host && apply);
            QVERIFY(signIn->isEnabled());
            enable->setChecked(true);
            QVERIFY(!signIn->isEnabled());
            apply->click();
            QVERIFY(signIn->isEnabled());
            host->setText("proxy.example");
            QVERIFY(!signIn->isEnabled());
            enable->setChecked(false);
            QVERIFY(!signIn->isEnabled());
            apply->click();
            QVERIFY(signIn->isEnabled());
        });
        accounts.edit(nullptr);
    }

    void backupChecksUseAppliedProxyOnly() {
        QTemporaryDir root;
        Store store(root.path());
        store.setInstances({account("first"), account("second", {{"watchBackup", 1}})});
        Accounts accounts(store);
        Transport transport;
        QSignalSpy opened(this, &AccountsTest::directoryRequested);
        QDesktopServices::setUrlHandler("https", this, "directoryRequested");
        const auto reset = qScopeGuard([] { QDesktopServices::unsetUrlHandler("https"); });
        QTimer::singleShot(0, &accounts, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([dialog] { dialog->reject(); });
            auto *directory = dialog->findChild<QPushButton *>("instanceDirectory");
            auto *check = dialog->findChild<QPushButton *>("checkBackups");
            auto *enable = dialog->findChild<QCheckBox *>("proxyEnabled");
            auto *host = dialog->findChild<QLineEdit *>("proxyHost");
            auto *apply = dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Apply);
            QVERIFY(directory && check && enable && host && apply);
            QVERIFY(directory->isVisible());
            QVERIFY(!directory->autoDefault());
            QVERIFY(!check->autoDefault());
            QVERIFY(check->isEnabled());
            QVERIFY(!dialog->findChild<QDialog *>("backupChecks"));
            enable->setChecked(true);
            QVERIFY(!check->isEnabled());
            check->click();
            QVERIFY(!dialog->findChild<QDialog *>("backupChecks"));
            apply->click();
            QVERIFY(check->isEnabled());
            host->setText("127.0.0.2");
            QVERIFY(!check->isEnabled());
            apply->click();
            QCOMPARE(accounts.proxy().hostName(), "127.0.0.2");
            QVERIFY(check->isEnabled());
            check->click();
            auto *checks = dialog->findChild<QDialog *>("backupChecks");
            QVERIFY(checks && checks->isVisible());
            auto *list = checks->findChild<QListWidget *>("backupList");
            auto *start = checks->findChild<QPushButton *>("startChecks");
            QVERIFY(list && start && start->isEnabled());
            QCOMPARE(list->count(), 1);
            QCOMPARE(list->item(0)->data(Qt::UserRole).toString(), "pending");
            checks->reject();
        });
        accounts.edit(nullptr, &transport);
        QVERIFY(opened.isEmpty());
    }

    void signInIsSessionOnlyByDefaultAndUnavailableInIncognito() {
        QTemporaryDir root;
        Store store(root.path());
        store.setInstances({account("primary")});
        Accounts accounts(store);
        bool inspected = false;
        for (const bool privateMode : {false, true}) {
            store.setSetting("incognito", privateMode);
            QTimer::singleShot(0, &accounts, [&] {
                auto *editor = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                QVERIFY(editor);
                const auto close = qScopeGuard([editor] { editor->reject(); });
                auto *signIn = editor->findChild<QPushButton *>("signIn");
                QVERIFY(signIn);
                QCOMPARE(signIn->isEnabled(), !privateMode);
                if (privateMode)
                    return;
                QTimer::singleShot(0, &accounts, [&] {
                    auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                    QVERIFY(dialog);
                    const auto cancel = qScopeGuard([dialog] {
                        if (dialog->isVisible())
                            dialog->reject();
                    });
                    auto *remember = dialog->findChild<QCheckBox *>("rememberSignIn");
                    QVERIFY(remember && remember->isVisible());
                    QVERIFY(!remember->isChecked());
                    inspected = true;
                });
                signIn->click();
            });
            accounts.edit(nullptr);
        }
        QVERIFY(inspected);
        QVERIFY(!store.setting("hasAccountSessions").toBool());
        QVERIFY(store.setting("accountSessionBindings").toMap().isEmpty());
    }

    void addWithEnterStagesOnly() {
        QTemporaryDir root;
        Store store(root.path());
        Accounts accounts(store);
        QTimer::singleShot(0, &accounts, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([dialog] { dialog->reject(); });
            auto *address = dialog->findChild<QLineEdit *>("instanceAddress");
            auto *list = dialog->findChild<QListWidget *>("accountList");
            address->setFocus();
            address->setText("first.example");
            QTest::keyClick(address, Qt::Key_Return);
            QCOMPARE(list->count(), 1);
            QVERIFY(dialog->isVisible());
            QVERIFY(store.instances().isEmpty());
        });
        accounts.edit(nullptr);
        QVERIFY(store.instances().isEmpty());
    }

    void conflictingRoutesNeedAnExplicitChoice() {
        QTemporaryDir root;
        Store store(root.path());
        store.setInstances({account("first", {{"musicPrimary", true}}),
                            account("second", {{"musicPrimary", true}, {"watchBackup", 1}}),
                            account("third", {{"watchBackup", 1}})});
        Accounts accounts(store);
        QSignalSpy changes(&accounts, &Accounts::changed);
        QTimer::singleShot(0, &accounts, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([dialog] { dialog->reject(); });
            auto *backup = dialog->findChild<QComboBox *>("watchBackup1");
            auto *primary = dialog->findChild<QComboBox *>("musicPrimary");
            auto *apply = dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Apply);
            QVERIFY(backup && primary && apply);
            QCOMPARE(backup->currentIndex(), -1);
            QCOMPARE(primary->currentIndex(), -1);
            dialog->findChild<QLineEdit *>("instanceAddress")->setText("fourth.example");
            apply->click();
            QVERIFY(changes.isEmpty());
            QCOMPARE(store.instances().size(), 3);
            QCOMPARE(ids(accounts.routes(false, true)), QStringList{"first"});
            QVERIFY(accounts.routes(true, true).isEmpty());
            backup->setCurrentIndex(0);
            apply->click();
            QVERIFY(changes.isEmpty());
            QCOMPARE(primary->currentIndex(), -1);
            primary->setCurrentIndex(primary->findData("second"));
            apply->click();
            QCOMPARE(changes.size(), 1);
            QCOMPARE(store.instances().size(), 4);
            QCOMPARE(ids(accounts.routes(false, true)), QStringList{"first"});
            QCOMPARE(ids(accounts.routes(true, true)), QStringList{"second"});
        });
        accounts.edit(nullptr);
    }

    void mediaHostsRequireAccountSave() {
        QTemporaryDir root;
        Store store(root.path());
        store.setInstances({account("first"), account("second")});
        Accounts accounts(store);
        QSignalSpy changes(&accounts, &Accounts::changed);
        const QUrl media("https://media.example");
        for (bool save : {false, true}) {
            QTimer::singleShot(0, &accounts, [&, save] {
                auto *editor = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                QVERIFY(editor);
                const auto close = qScopeGuard([editor] {
                    if (editor->isVisible())
                        editor->reject();
                });
                auto *hosts = editor->findChild<QPushButton *>("mediaHosts");
                QVERIFY(hosts && hosts->isEnabled());
                QTimer::singleShot(0, editor, [editor, &media] {
                    auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                    QVERIFY(dialog && dialog != editor);
                    const auto cancel = qScopeGuard([dialog] {
                        if (dialog->isVisible())
                            dialog->reject();
                    });
                    auto *origin = dialog->findChild<QLineEdit *>("companionOrigin");
                    auto *add = dialog->findChild<QPushButton *>("addCompanion");
                    auto *apply = dialog->findChild<QPushButton *>("applyCompanions");
                    QVERIFY(origin && add && apply);
                    origin->setText(media.toString());
                    add->click();
                    apply->click();
                    QVERIFY(!dialog->isVisible());
                });
                hosts->click();
                QVERIFY(changes.isEmpty());
                QVERIFY(approvedCompanions(store.instances().first()).isEmpty());
                if (save)
                    editor->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
            });
            accounts.edit(nullptr);
            QCOMPARE(changes.size(), save ? 1 : 0);
            if (!save)
                QVERIFY(approvedCompanions(accounts.instance("first")).isEmpty());
        }
        Accounts reopened(store);
        QCOMPARE(approvedCompanions(reopened.instance("first")), QList<QUrl>{media});
        QVERIFY(approvedCompanions(reopened.instance("second")).isEmpty());
    }

    void manualProviderKeyNeverBecomesAnAccountHeaderSetting() {
        QTemporaryDir root;
        Store store(root.path());
        auto provider = account("provider");
        provider.url = QUrl("https://invidious.nerdvpn.de");
        const auto other = account("other");
        store.setInstances({provider, other});
        Accounts accounts(store);
        const auto key = QByteArray("nvpn_") + QUuid::createUuid().toByteArray(QUuid::Id128);
        QVERIFY(accounts.needsProviderKey(provider));
        QTimer::singleShot(0, &accounts, [&] {
            auto *editor = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(editor);
            const auto close = qScopeGuard([editor] { editor->reject(); });
            auto *configure = editor->findChild<QPushButton *>("signIn");
            auto *forget = editor->findChild<QPushButton *>("forgetSignIn");
            QVERIFY(configure && configure->isEnabled() && forget);
            QTimer::singleShot(0, &accounts, [&] {
                auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                QVERIFY(dialog);
                const auto cancel = qScopeGuard([dialog] {
                    if (dialog->isVisible())
                        dialog->reject();
                });
                auto *entry = dialog->findChild<QLineEdit *>("providerKey");
                auto *apply = dialog->findChild<QPushButton *>("applyProvider");
                auto *remember = dialog->findChild<QCheckBox *>("rememberProvider");
                QVERIFY(entry && apply && remember && !remember->isChecked());
                entry->setText(QString::fromLatin1(key));
                QVERIFY(apply->isEnabled());
                apply->click();
            });
            configure->click();
            QVERIFY(!accounts.needsProviderKey(provider));
            QVERIFY(!accounts.authenticatedClient(provider));
            QVERIFY(accounts.headers(provider).value("X-Invidious-Token") == key);
            QVERIFY(accounts.headers(other).isEmpty());
            auto *custom = editor->findChild<QLineEdit *>("sessionHeader");
            QVERIFY(custom && custom->text().isEmpty());
            QTest::keyClicks(custom, "en-CA");
            editor->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Apply)->click();
            QVERIFY(accounts.headers(provider).value("X-Invidious-Token") == key);
            QVERIFY(!QJsonDocument::fromVariant(store.setting("instances")).toJson().contains(key));
            QVERIFY(!QJsonDocument(store.exportProfile()).toJson().contains(key));
            QVERIFY(!store.setting("hasAccountSessions").toBool());
            QVERIFY(forget->isVisible());
            forget->click();
            QVERIFY(accounts.needsProviderKey(provider));
            QVERIFY(!accounts.headers(provider).contains("X-Invidious-Token"));
            QCOMPARE(accounts.headers(provider).value("Accept-Language"), QByteArray("en-CA"));
            QSignalSpy changes(&accounts, &Accounts::changed);
            store.setSetting("incognito", true);
            QCOMPARE(changes.size(), 1);
            QVERIFY(accounts.headers(provider).isEmpty());
        });
        accounts.edit(nullptr);
    }

    void discoveryRequiresOptInAndCanBeCleared() {
        QTemporaryDir root;
        Store store(root.path());
        Accounts accounts(store);
        const auto original = store.profileId();
        const auto other = store.addProfile("Other");
        QVERIFY(!store.setting("discoveryCache").toBool());
        QSignalSpy cleared(&accounts, &Accounts::discoveryCleared);
        for (const auto enable : {true, false}) {
            QTimer::singleShot(0, &accounts, [&] {
                auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                QVERIFY(dialog);
                const auto close = qScopeGuard([dialog] {
                    if (dialog->isVisible())
                        dialog->reject();
                });
                auto *checkbox = dialog->findChild<QCheckBox *>("discoveryCache");
                auto *clear = dialog->findChild<QPushButton *>("clearDiscovery");
                QVERIFY(checkbox && clear);
                QCOMPARE(checkbox->isChecked(), !enable);
                checkbox->setChecked(enable);
                if (!enable) {
                    const auto dir = store.profileDir() + "/discovery";
                    QVERIFY(QDir().mkpath(dir));
                    QFile file(dir + "/popular.json");
                    QVERIFY(file.open(QIODevice::WriteOnly));
                    file.close();
                    clear->click();
                    QVERIFY(!file.exists());
                    QCOMPARE(cleared.size(), 1);
                    QVERIFY(store.setting("discoveryCache").toBool());
                }
                dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
            });
            accounts.edit(nullptr);
            QCOMPARE(store.setting("discoveryCache").toBool(), enable);
            QVERIFY(store.switchProfile(other));
            QVERIFY(!store.setting("discoveryCache").toBool());
            QVERIFY(store.switchProfile(original));
            QCOMPARE(store.setting("discoveryCache").toBool(), enable);
        }
        QCOMPARE(cleared.size(), 2);
    }

    void initialQualitiesAreProfileLocal() {
        QTemporaryDir root;
        Store store(root.path());
        const auto original = store.profileId();
        const auto other = store.addProfile("Other");
        Accounts accounts(store);
        QCOMPARE(accounts.playbackQuality().videoHeight, 0);
        QCOMPARE(accounts.playbackQuality().audioKbps, 0);
        QSignalSpy changes(&accounts, &Accounts::changed);
        QTimer::singleShot(0, &accounts, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([dialog] { dialog->reject(); });
            auto *video = dialog->findChild<QComboBox *>("network/videoHeight");
            auto *audio = dialog->findChild<QComboBox *>("network/audioKbps");
            QVERIFY(video && audio);
            video->setCurrentIndex(video->findData(720));
            audio->setCurrentIndex(audio->findData(PlaybackQuality::dataSaver));
            dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Save)->click();
        });
        accounts.edit(nullptr);
        QCOMPARE(accounts.playbackQuality().videoHeight, 720);
        QCOMPARE(accounts.playbackQuality().audioKbps, PlaybackQuality::dataSaver);
        QVERIFY(changes.isEmpty());
        QVERIFY(store.switchProfile(other));
        QCOMPARE(accounts.playbackQuality().videoHeight, 0);
        QCOMPARE(accounts.playbackQuality().audioKbps, 0);
        store.setSetting("network/audioKbps", -100);
        QCOMPARE(accounts.playbackQuality().audioKbps, 0);
        QVERIFY(store.switchProfile(original));
        QCOMPARE(accounts.playbackQuality().videoHeight, 720);
        QCOMPARE(accounts.playbackQuality().audioKbps, PlaybackQuality::dataSaver);
    }

    void settingsDialog() {
        QTemporaryDir root;
        Store store(root.path());
        Accounts accounts(store);
        QTimer::singleShot(0, &accounts, [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([dialog] { dialog->reject(); });
            auto *address = dialog->findChild<QLineEdit *>("instanceAddress");
            auto *add = dialog->findChild<QPushButton *>("addInstance");
            auto *list = dialog->findChild<QListWidget *>("accountList");
            auto *apply = dialog->findChild<QDialogButtonBox *>()->button(QDialogButtonBox::Apply);
            auto *signIn = dialog->findChild<QPushButton *>("signIn");
            auto *companions = dialog->findChild<QPushButton *>("mediaHosts");
            auto *backup = dialog->findChild<QComboBox *>("watchBackup1");
            auto *custom = dialog->findChild<QLineEdit *>("sessionHeader");
            QVERIFY(address && add && list && signIn && backup && custom && companions);
            QVERIFY(!companions->isEnabled());
            address->setText("https://invalid.example/?x");
            add->click();
            QCOMPARE(list->count(), 0);
            for (const auto *value : {"https://first.example", "http://second.example"}) {
                address->setText(value);
                add->click();
            }
            QCOMPARE(list->count(), 2);
            QVERIFY(!signIn->isEnabled());
            QVERIFY(!companions->isEnabled());
            backup->setCurrentIndex(1);
            apply->click();
            QVERIFY(accounts.routes(false, true).isEmpty());
            backup->setCurrentIndex(2);
            list->setCurrentRow(0);
            QVERIFY(companions->isEnabled());
            QTest::keyClicks(custom, "en-CA");
            QSignalSpy changes(&accounts, &Accounts::changed);
            apply->click();
            QCOMPARE(changes.size(), 1);
            changes.clear();
            apply->click();
            QVERIFY(changes.isEmpty());
            QCOMPARE(accounts.routes(false, true).size(), 2);
            QCOMPARE(accounts.routes(true, true).size(), 1);
            const auto primary = accounts.instance({});
            QCOMPARE(accounts.headers(primary).value("Accept-Language"), "en-CA");
            QVERIFY(accounts.headers(accounts.routes(false, true).last()).isEmpty());
            auto moved = primary;
            moved.url = QUrl("https://other.example");
            QVERIFY(accounts.headers(moved).isEmpty());
            QVERIFY(signIn->isEnabled());
            QTimer::singleShot(0, dialog, [dialog] {
                auto *login = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                QVERIFY(login);
                const auto cancel = qScopeGuard([login] { login->reject(); });
                QVERIFY(login != dialog);
                const auto fields = login->findChildren<QLineEdit *>();
                QCOMPARE(fields.size(), 2);
                QCOMPARE(fields.last()->echoMode(), QLineEdit::Password);
                auto *box = login->findChild<QDialogButtonBox *>();
                auto *submit = box->findChild<QPushButton *>("submitLogin");
                QVERIFY(submit);
                QVERIFY(!submit->isEnabled());
            });
            signIn->click();
            QVERIFY(!accounts.authenticatedClient(primary));
            list->setCurrentRow(1);
            QVERIFY(!signIn->isEnabled());
            QVERIFY(!companions->isEnabled());
            store.setSetting("network/proxyEnabled", true);
            QVERIFY(accounts.headers(primary).isEmpty());
        });
        accounts.edit(nullptr);
        Accounts newSession(store);
        QVERIFY(newSession.headers(newSession.instance({})).isEmpty());
    }
};

QTEST_MAIN(AccountsTest)
#include "accounts_test.moc"
