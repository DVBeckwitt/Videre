#include "network/companions.h"
#include "core/app.h"

#include <QApplication>
#include <QDialog>
#include <QLineEdit>
#include <QListWidget>
#include <QMessageBox>
#include <QPushButton>
#include <QScopeGuard>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>

using namespace videre;

namespace {

Instance account(const QString &address = "https://video.example") {
    return {"test", "Test", QUrl(address), {}};
}

struct Controls {
    QDialog *dialog;
    QListWidget *list;
    QLineEdit *entry;
    QPushButton *add;
    QPushButton *remove;
    QPushButton *apply;
};

template <typename Edit> bool edit(Instance &instance, Edit action) {
    QObject context;
    QTimer::singleShot(0, &context, [&] {
        auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
        QVERIFY(dialog);
        const Controls controls{dialog,
                                dialog->findChild<QListWidget *>("companionList"),
                                dialog->findChild<QLineEdit *>("companionOrigin"),
                                dialog->findChild<QPushButton *>("addCompanion"),
                                dialog->findChild<QPushButton *>("removeCompanion"),
                                dialog->findChild<QPushButton *>("applyCompanions")};
        if (controls.list && controls.entry && controls.add && controls.remove && controls.apply)
            action(controls);
        else
            QTest::qFail("Missing media host controls", __FILE__, __LINE__);
        if (dialog->isVisible())
            dialog->reject();
    });
    return editCompanions(instance, nullptr);
}

}

class CompanionsTest final : public QObject {
    Q_OBJECT

  private slots:
    void playbackHostPermission_data() {
        QTest::addColumn<QString>("action");
        QTest::addColumn<bool>("direct");
        for (const auto *action : {"decline", "cancel", "profile", "replace", "stop", "confirm", "all"}) {
            QTest::newRow(action) << QString::fromLatin1(action) << false;
            QTest::addRow("direct-%s", action) << QString::fromLatin1(action) << true;
        }
        QTest::newRow("direct-session-change") << QString("session") << true;
    }

    void playbackHostPermission() {
        QFETCH(QString, action);
        QFETCH(bool, direct);
        QTemporaryDir root;
        Store store(root.path());
        auto first = account();
        auto site = account("https://yt.chocolatemoo53.com");
        site.id = "playing-account";
        site.options["musicBackup"] = 1;
        site.options["mediaCompanionOrigins"] = QJsonArray{"https://yt-comp1.chocolatemoo53.com"};
        store.setInstances({first, site});
        App app(store);
        MediaItem item;
        item.id = "QAfixture01";
        item.instanceId = first.id;
        item.isPublic = true;
        quint64 pending = 0;
        connect(&app, &App::resolveRequested, &app, [&](quint64 token, const MediaItem &media) {
            if (direct && !pending) {
                pending = token;
                return;
            }
            Source source;
            source.item = media;
            source.instanceId = site.id;
            source.lease = std::make_shared<int>(1);
            source.url = QUrl("http://127.0.0.1/play?ticket=private");
            emit app.resolved(token, source);
        });
        QSignalSpy playback(&app, &App::playRequested);
        app.playQueue({item, item}, 1);
        if (direct) {
            QTRY_VERIFY(pending);
            QVERIFY(playback.isEmpty());
        } else {
            QTRY_COMPARE(playback.size(), 1);
            auto state = app.state();
            state.status = PlaybackStatus::Error;
            app.updateState(state);
        }
        const auto origin = QUrl("https://yt-comp2.chocolatemoo53.com");
        const auto profile = store.profileId();
        bool warned = false;
        bool reviewed = false;
        QObject context;
        QTimer::singleShot(0, &context, [&] {
            auto *warning = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
            QVERIFY(warning);
            const auto close = qScopeGuard([&] { if (warning->isVisible()) warning->reject(); });
            QCOMPARE(warning->icon(), QMessageBox::Warning);
            QCOMPARE(warning->defaultButton(), warning->button(QMessageBox::Cancel));
            QVERIFY(warning->text().contains(origin.host()));
            QVERIFY(warning->informativeText().contains("IP address"));
            QVERIFY(!warning->text().contains("ticket"));
            auto *review = warning->findChild<QPushButton *>("reviewPlaybackHost");
            QVERIFY(review);
            warned = true;
            if (action == "decline")
                return;
            QTimer::singleShot(0, &context, [&] {
                auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
                QVERIFY(dialog);
                const auto close = qScopeGuard([&] { if (dialog->isVisible()) dialog->reject(); });
                auto *list = dialog->findChild<QListWidget *>("companionList");
                auto *save = dialog->findChild<QPushButton *>("applyCompanions");
                QVERIFY(list && list->currentItem() && save);
                QCOMPARE(list->currentItem()->text(), origin.toString());
                QCOMPARE(list->currentItem()->checkState(), Qt::Unchecked);
                QVERIFY(!save->isEnabled());
                if (action == "all") {
                    auto *all = dialog->findChild<QPushButton *>("selectChocoHosts");
                    QVERIFY(all);
                    all->click();
                } else {
                    list->currentItem()->setCheckState(Qt::Checked);
                }
                QVERIFY(save->isEnabled());
                QCOMPARE(store.instances().last().options, site.options);
                reviewed = true;
                if (action == "confirm" || action == "all")
                    save->click();
                else if (action == "stop")
                    app.stop();
                else if (action == "profile")
                    QVERIFY(store.switchProfile(store.addProfile("Other")));
                else if (action == "replace")
                    store.setInstances({first});
                else if (action == "session")
                    emit app.accountSessionChanged(site.id, true);
                else
                    dialog->reject();
                QVERIFY(!dialog->isVisible());
            });
            review->click();
        });
        if (direct) {
            Source blocked;
            blocked.item = item;
            blocked.instanceId = site.id;
            blocked.error = "Outside selected instance";
            blocked.extra["requestedPlaybackHost"] = origin.toString();
            reportBlockedPlaybackHost(app, pending + 1, blocked);
            QVERIFY(!warned);
            QCOMPARE(app.state().status, PlaybackStatus::Loading);
            reportBlockedPlaybackHost(app, pending, blocked);
        } else {
            offerPlaybackHost(app, origin, nullptr);
        }
        QVERIFY(warned);
        QCOMPARE(reviewed, action != "decline");
        if (action == "profile") {
            QVERIFY(store.instances().isEmpty());
            QVERIFY(store.switchProfile(profile));
        }
        auto sites = store.instances();
        QCOMPARE(sites.first().options, first.options);
        if (action == "confirm" || action == "all") {
            QTRY_COMPARE(playback.size(), direct ? 1 : 2);
            QCOMPARE(app.currentIndex(), 1);
            QCOMPARE(app.queue().size(), 2);
            QCOMPARE(sites.last().options.value("musicBackup").toInt(), 1);
            const QList<QUrl> pair{QUrl("https://yt-comp1.chocolatemoo53.com"), origin};
            QCOMPARE(approvedCompanions(sites.last()), action == "all" ? suggestedCompanions(site.url) : pair);
        } else {
            QCOMPARE(playback.size(), direct ? 0 : 1);
            if (action == "replace")
                QCOMPARE(sites.size(), 1);
            else
                QCOMPARE(sites.last().options, site.options);
        }
    }

    void exactHttpsOnly() {
        QCOMPARE(mediaCompanionOrigin("  HTTPS://MEDIA.example:443/  "), QUrl("https://media.example"));
        QCOMPARE(mediaCompanionOrigin("https://sub.media.example:8443"),
                 QUrl("https://sub.media.example:8443"));
        QCOMPARE(mediaCompanionOrigin("https://notyoutube.com"), QUrl("https://notyoutube.com"));
        for (const auto *bad : {"",
                                "media.example",
                                "http://media.example",
                                "https://media.example.",
                                "https://@media.example",
                                "https://name@media.example",
                                "https://media.example?",
                                "https://media.example#secret",
                                "https://media.example/path",
                                "https://media.example//",
                                "https://media.example:0",
                                "https://media.example:65536",
                                "https://media.example:123456",
                                "https://127.0.0.1",
                                "https://[::1]",
                                "https://localhost",
                                "https://intranet",
                                "https://a.lan",
                                "https://a.home",
                                "https://home.arpa",
                                "https://a.home.arpa",
                                "https://a.localhost",
                                "https://foo.internal",
                                "https://a.local",
                                "https://a.localdomain",
                                "https://a.onion",
                                "https://x.-net",
                                "https://x..net",
                                "https://a_.net",
                                "https://x-.net",
                                "https://*.example",
                                "https://media.youtube.com",
                                "https://i.ytimg.com",
                                "https://x.googlevideo.com",
                                "https://youtube.co.uk",
                                "https://youtube。com"})
            QVERIFY2(mediaCompanionOrigin(bad).isEmpty(), bad);
        QVERIFY(mediaCompanionOrigin("https://" + QString(64, 'a') + ".example").isEmpty());
    }

    void scopedSavedOrigins() {
        auto instance = account("https://video.example:443/app");
        QVERIFY(approvedCompanions(instance).isEmpty());
        instance.options["mediaCompanionOrigins"] = QJsonArray{"https://video.example",
                                                               "https://media.example",
                                                               "https://MEDIA.example:443/",
                                                               "http://media.example",
                                                               "https://media.example:8443",
                                                               "https://youtube.com",
                                                               false};
        QCOMPARE(approvedCompanions(instance),
                 QList<QUrl>({QUrl("https://media.example"), QUrl("https://media.example:8443")}));
        for (const auto *bad : {"http://video.example", "https://127.0.0.1", "https://video.local",
                                "https://user@video.example", "https://video.example?x",
                                "https://video.example#x", "https://video.youtube.com"}) {
            auto other = account(bad);
            other.options = instance.options;
            QVERIFY2(approvedCompanions(other).isEmpty(), bad);
        }
        instance.id.clear();
        QVERIFY(approvedCompanions(instance).isEmpty());
    }

    void knownHostsRequireConsent() {
        for (const auto &region : {QString(), QString("eu.")}) {
            auto instance = account("https://" + region + "yt.chocolatemoo53.com:443/");
            QVERIFY(!edit(instance, [&](const Controls &ui) {
                QCOMPARE(ui.list->count(), 6);
                QVERIFY(!ui.apply->isEnabled());
                for (int i = 0; i < ui.list->count(); ++i) {
                    const auto *row = ui.list->item(i);
                    QCOMPARE(row->text(),
                             QString("https://%1yt-comp%2.chocolatemoo53.com").arg(region).arg(i + 1));
                    QCOMPARE(row->checkState(), Qt::Unchecked);
                }
                ui.list->item(2)->setCheckState(Qt::Checked);
                QVERIFY(ui.apply->isEnabled());
                QVERIFY(approvedCompanions(instance).isEmpty());
                ui.dialog->reject();
            }));
            QVERIFY(instance.options.isEmpty());
            QVERIFY(edit(instance, [](const Controls &ui) {
                ui.list->item(2)->setCheckState(Qt::Checked);
                ui.apply->click();
            }));
            const QUrl checked("https://" + region + "yt-comp3.chocolatemoo53.com");
            QCOMPARE(approvedCompanions(instance), QList<QUrl>{checked});
            QVERIFY(edit(instance, [](const Controls &ui) {
                QCOMPARE(ui.list->count(), 6);
                QCOMPARE(ui.list->item(0)->checkState(), Qt::Checked);
                ui.list->item(0)->setCheckState(Qt::Unchecked);
                ui.apply->click();
            }));
            QVERIFY(approvedCompanions(instance).isEmpty());
        }
    }

    void suggestionsAreExactFrontendOnly() {
        for (const auto *address :
             {"https://yt.chocolatemoo53.com/subpath", "https://yt.chocolatemoo53.com:444",
              "https://yt.chocolatemoo53.com.example", "https://yt-comp1.chocolatemoo53.com"}) {
            auto instance = account(address);
            QVERIFY(!edit(instance, [](const Controls &ui) {
                QCOMPARE(ui.list->count(), 0);
                QVERIFY(!ui.apply->isEnabled());
            }));
        }
    }

    void manualAddAndRemove() {
        auto instance = account();
        instance.options.insert("watchPrimary", true);
        QVERIFY(edit(instance, [](const Controls &ui) {
            for (const auto *input : {"https://video.example:443", "https://media.example/path"}) {
                ui.entry->setText(input);
                ui.add->click();
                QCOMPARE(ui.list->count(), 0);
                QVERIFY(!ui.apply->isEnabled());
            }
            for (const auto *input : {"https://media.example", "HTTPS://MEDIA.example:443/"}) {
                ui.entry->setText(input);
                ui.add->click();
                QCOMPARE(ui.list->count(), 1);
                QCOMPARE(ui.list->item(0)->checkState(), Qt::Checked);
            }
            ui.apply->click();
        }));
        QCOMPARE(approvedCompanions(instance), QList<QUrl>{QUrl("https://media.example")});
        QVERIFY(edit(instance, [](const Controls &ui) {
            ui.list->setCurrentRow(0);
            ui.remove->click();
            QCOMPARE(ui.list->count(), 0);
            ui.apply->click();
        }));
        QVERIFY(approvedCompanions(instance).isEmpty());
        QVERIFY(instance.options.value("watchPrimary").toBool());
    }

    void hostLimit() {
        auto instance = account();
        QJsonArray hosts;
        for (int i = 0; i < maxMediaCompanions; ++i)
            hosts.append(QString("https://media%1.example").arg(i));
        instance.options.insert("mediaCompanionOrigins", hosts);
        QCOMPARE(approvedCompanions(instance).size(), maxMediaCompanions);
        QVERIFY(!edit(instance, [](const Controls &ui) {
            ui.entry->setText("https://more.example");
            ui.add->click();
            QVERIFY(!ui.apply->isEnabled());
            ui.list->item(0)->setCheckState(Qt::Unchecked);
            QVERIFY(ui.apply->isEnabled());
        }));
        QCOMPARE(instance.options.value("mediaCompanionOrigins").toArray(), hosts);
        hosts.append("https://more.example");
        instance.options.insert("mediaCompanionOrigins", hosts);
        QVERIFY(approvedCompanions(instance).isEmpty());
    }
};

QTEST_MAIN(CompanionsTest)
#include "companions_test.moc"
