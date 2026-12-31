#include "queue_download.h"

#include "core/community.h"
#include "core/sources.h"
#include "download_policy.h"
#include "downloads.h"

#include <QAction>
#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QLabel>
#include <QListWidget>
#include <QPushButton>
#include <QScopeGuard>
#include <QTemporaryDir>
#include <QtTest>

namespace videre {
namespace {

MediaItem song(int id, const QString &owner = {}) {
    MediaItem item;
    item.id = QString::number(id).rightJustified(11, '0');
    item.title = QString("Song %1").arg(id);
    item.kind = Kind::Song;
    item.isPublic = true;
    item.instanceId = owner;
    return item;
}

struct Fixture {
    QTemporaryDir directory;
    Store store{directory.filePath("data")};
    App app{store};
    DownloadPolicy policy{QDBusConnection("disconnected")};
    Downloads downloads{app, nullptr, &policy};
    QWidget parent;

    void open(const std::function<void(QDialog &)> &action = {}) {
        bool opened = false;
        QTimer callback;
        callback.setSingleShot(true);
        QObject::connect(&callback, &QTimer::timeout, &parent, [&] {
            auto *dialog = parent.findChild<QDialog *>();
            QVERIFY(dialog);
            opened = true;
            const auto close = qScopeGuard([dialog] {
                if (dialog->isVisible())
                    dialog->reject();
            });
            QVERIFY(action);
            action(*dialog);
        });
        callback.start();
        downloadUpcoming(app, downloads, &parent);
        QCOMPARE(opened, bool(action));
    }
};

}

class QueueDownloadTest final : public QObject {
    Q_OBJECT

private slots:
    void queueAndDownloadsMenusOpenSameDialog() {
        QTemporaryDir directory;
        QVERIFY(directory.isValid());
        Store store(directory.filePath("data"));
        App app(store);
        QWidget parent;
        auto *page = createDownloadsPage(app, &parent);
        auto *action = page->findChild<QAction *>("downloadUpcoming");
        QVERIFY(action);
        app.enqueue({song(0), song(1)});
        int shown = 0;
        const auto inspect = [&] {
            auto *dialog = qobject_cast<QDialog *>(QApplication::activeModalWidget());
            QVERIFY(dialog);
            const auto close = qScopeGuard([dialog] { dialog->reject(); });
            auto *list = dialog->findChild<QListWidget *>("upcomingSongs");
            QVERIFY(list);
            QCOMPARE(list->count(), 1);
            QCOMPARE(list->item(0)->text(), song(1).title);
            ++shown;
        };
        QTimer::singleShot(0, &parent, inspect);
        action->trigger();
        QCOMPARE(shown, 1);
        QTimer::singleShot(0, &parent, inspect);
        emit app.windowRequested("download-upcoming");
        QCOMPARE(shown, 2);
        QCOMPARE(store.count("downloadQueue"), 0);
    }

    void upcomingPublicSongsInDisplayOrder() {
        Fixture f;
        QVERIFY(f.directory.isValid());
        f.store.setInstances({{"first", "First", QUrl("https://first.invalid"), {}},
                              {"second", "Second", QUrl("https://second.invalid"), {}}});
        const auto first = song(9, "second");
        const auto second = song(1, "first");
        const auto paused = song(2);
        f.downloads.enqueue(paused);
        f.downloads.togglePaused(0);
        const auto waiting = f.store.items("downloadQueue").first().toJson();
        Items items{song(3), song(4), first, paused, song(5, "removed"), first};
        const auto append = [&](auto edit) {
            auto track = song(100 + items.size());
            edit(track);
            items.append(track);
        };
        append([](auto &s) { s.kind = Kind::Video; });
        append([](auto &s) { s.kind = Kind::LocalAudio; });
        append([](auto &s) { s.live = true; });
        append([](auto &s) { s.id = "../bad"; });
        append([](auto &s) { s.isPublic = false; });
        append([](auto &s) { s.extra["authenticated"] = true; });
        append([](auto &s) { s.extra["isListed"] = false; });
        append([](auto &s) { s.extra["isUpcoming"] = true; });
        append([](auto &s) { s.extra["filterHide"] = true; });
        append([](auto &s) { s.extra["downloadPlaybackOnly"] = true; });
        append([](auto &s) { s.extra["downloaded"] = true; });
        append([](auto &s) { s.url = QUrl::fromLocalFile("/fixture/song"); });
        items.append(song(6));
        items.append(second);
        CommunityServices::forApp(f.app).lookup = [](const MediaItem &item, bool music) {
            return CommunityView{music && item.id == song(6).id, {}};
        };
        f.app.playQueue(items, 1);
        f.app.setShuffle(true);
        f.open([&](QDialog &dialog) {
            auto *list = dialog.findChild<QListWidget *>("upcomingSongs");
            auto *download = dialog.findChild<QPushButton *>("confirmUpcoming");
            QVERIFY(list && download);
            QCOMPARE(list->count(), 2);
            QCOMPARE(list->item(0)->text(), first.title);
            QCOMPARE(list->item(1)->text(), second.title);
            QVERIFY(!dialog.findChild<QCheckBox *>("upcomingRemoveSponsors"));
            QCOMPARE(f.store.count("downloadQueue"), 1);
            download->click();
        });
        QCOMPARE(f.downloads.rowCount(), 3);
        QCOMPARE(f.downloads.state(0), Downloads::State::Paused);
        QCOMPARE(f.downloads.state(1), Downloads::State::Resolving);
        QCOMPARE(f.downloads.state(2), Downloads::State::Queued);
        const auto jobs = f.store.items("downloadQueue");
        QCOMPARE(jobs.size(), 3);
        QCOMPARE(jobs.at(2).toJson(), waiting);
        QCOMPARE(jobs.at(1).id, first.id);
        QCOMPARE(jobs.at(0).id, second.id);
        QCOMPARE(f.app.currentIndex(), 1);
        QCOMPARE(f.app.queue().size(), items.size());
        for (int i = 0; i < items.size(); ++i)
            QCOMPARE(f.app.queue().at(i).toJson(), items.at(i).toJson());
    }

    void localMatchesCheckedOncePerCatalogSong() {
        Fixture f;
        auto device = song(4);
        device.kind = Kind::LocalAudio;
        int checks = 0;
        PlaybackSources::forApp(f.app).localSong = [&](const MediaItem &item) -> std::optional<MediaItem> {
            ++checks;
            return item.id == song(1).id ? std::optional{device} : std::nullopt;
        };
        f.app.enqueue({song(0), device, song(1), song(1), song(2)});
        f.open([](QDialog &dialog) {
            auto *summary = dialog.findChild<QLabel *>("upcomingAvailability");
            auto *list = dialog.findChild<QListWidget *>("upcomingSongs");
            QVERIFY(summary && list);
            QVERIFY(summary->text().startsWith("2 of 3"));
            QCOMPARE(list->count(), 1);
            QCOMPARE(list->item(0)->text(), song(2).title);
            dialog.accept();
        });
        QCOMPARE(checks, 2);
        QCOMPARE(f.store.count("downloadQueue"), 1);
        QVERIFY(f.store.contains("downloadQueue", song(2)));
    }

    void editedCopiesStayReservedWithoutSubstitutingForOriginals() {
        Fixture f;
        auto saved = song(1);
        saved.extra = {{"downloaded", true}, {"sponsorSegmentsRemoved", true}, {"sponsorEditId", "current"}};
        saved.url = QUrl::fromLocalFile(f.directory.filePath("edited.m4a"));
        f.store.save("downloads", saved);
        PlaybackSources::forApp(f.app).download = [saved](const MediaItem &item) -> std::optional<MediaItem> {
            if (item.key() == saved.key() && item.extra.value("sponsorEditId") == "current")
                return saved;
            return {};
        };
        f.app.enqueue({song(0), song(1), saved, song(2)});
        f.open([](QDialog &dialog) {
            auto *summary = dialog.findChild<QLabel *>("upcomingAvailability");
            auto *list = dialog.findChild<QListWidget *>("upcomingSongs");
            QVERIFY(summary && list);
            QVERIFY(summary->text().startsWith("1 of 3"));
            QVERIFY(summary->text().contains("only from Downloads"));
            QCOMPARE(list->count(), 1);
            QCOMPARE(list->item(0)->text(), song(2).title);
        });
        QCOMPARE(f.store.count("downloadQueue"), 0);
    }

    void choicesPersistForSelectedSongsOnly() {
        Fixture f;
        f.store.setSetting("sponsorBlock", true);
        f.store.setSetting("downloadMusicFormat", "mp3");
        f.store.setSetting("downloadMusicQuality", int(MusicQuality::Balanced));
        f.app.enqueue({song(0), song(1), song(2)});
        f.open([](QDialog &dialog) {
            auto *format = dialog.findChild<QComboBox *>("upcomingFormat");
            auto *quality = dialog.findChild<QComboBox *>("upcomingQuality");
            auto *wifi = dialog.findChild<QCheckBox *>("upcomingWifiOnly");
            auto *edit = dialog.findChild<QCheckBox *>("upcomingRemoveSponsors");
            auto *list = dialog.findChild<QListWidget *>("upcomingSongs");
            auto *download = dialog.findChild<QPushButton *>("confirmUpcoming");
            QVERIFY(format && quality && wifi && edit && list && download);
            QCOMPARE(format->currentData().toString(), "mp3");
            QCOMPARE(quality->currentData().toInt(), int(MusicQuality::Balanced));
            QVERIFY(!wifi->isChecked() && !edit->isChecked());
            format->setCurrentIndex(format->findData("original"));
            QVERIFY(!quality->isEnabled());
            format->setCurrentIndex(format->findData("m4a"));
            QVERIFY(quality->isEnabled());
            quality->setCurrentIndex(quality->findData(int(MusicQuality::DataSaver)));
            wifi->setChecked(true);
            edit->setChecked(true);
            QCOMPARE(list->count(), 2);
            list->item(0)->setCheckState(Qt::Unchecked);
            list->item(1)->setCheckState(Qt::Unchecked);
            QVERIFY(!download->isEnabled());
            list->item(1)->setCheckState(Qt::Checked);
            QVERIFY(download->isEnabled());
            download->click();
        });
        const auto jobs = f.store.items("downloadQueue");
        QCOMPARE(jobs.size(), 1);
        QCOMPARE(jobs.first().id, song(2).id);
        const auto &extra = jobs.first().extra;
        QCOMPARE(extra["downloadFormat"].toString(), "m4a");
        QCOMPARE(extra["downloadMusicQuality"].toInt(), int(MusicQuality::DataSaver));
        QVERIFY(extra["downloadWifiOnly"].toBool());
        QVERIFY(extra["downloadRemoveSponsors"].toBool());
        QVERIFY(extra["explicitEdit"].toBool());
        QVERIFY(!extra.contains("automaticOwner"));
        QCOMPARE(f.downloads.state(0), Downloads::State::Queued);
        QCOMPARE(f.store.setting("downloadMusicFormat").toString(), "mp3");
        QCOMPARE(f.store.setting("downloadMusicQuality").toInt(), int(MusicQuality::Balanced));
        QVERIFY(!f.store.setting("downloadWifiOnly").isValid());
        QVERIFY(!f.store.setting("downloadRemoveSponsors").isValid());
    }

    void malformedDefaultDoesNotEnableSponsorBlockRemoval() {
        Fixture f;
        f.store.setSetting("sponsorBlock", true);
        f.store.setSetting("downloadRemoveSponsors", QString("true"));
        f.app.enqueue({song(0), song(1)});
        f.open([](QDialog &dialog) {
            auto *edit = dialog.findChild<QCheckBox *>("upcomingRemoveSponsors");
            QVERIFY(edit && !edit->isChecked());
            dialog.accept();
        });
        const auto jobs = f.store.items("downloadQueue");
        QCOMPARE(jobs.size(), 1);
        QVERIFY(!jobs.first().extra.value("downloadRemoveSponsors").toBool());
    }

    void noImplicitConsentOrGlobalWifiOverride() {
        Fixture f;
        f.store.setSetting("downloadWifiOnly", true);
        f.store.setSetting("downloadRemoveSponsors", true);
        f.store.setSetting("sponsorBlock", true);
        f.store.setSetting("sponsorBlockPolicies",
                           QVariantMap{{"sponsor", "prompt"}, {"music_offtopic", "off"}});
        f.app.enqueue({song(0), song(1)});
        f.open([](QDialog &dialog) {
            auto *wifi = dialog.findChild<QCheckBox *>("upcomingWifiOnly");
            QVERIFY(wifi && !wifi->isEnabled() && wifi->isChecked());
            QVERIFY(!dialog.findChild<QCheckBox *>("upcomingRemoveSponsors"));
            dialog.accept();
        });
        QCOMPARE(f.downloads.rowCount(), 1);
        QCOMPARE(f.downloads.state(0), Downloads::State::Queued);
        const auto job = f.store.items("downloadQueue").first();
        QVERIFY(!job.extra.value("downloadRemoveSponsors").toBool());
        QVERIFY(!job.extra.value("downloadWifiOnly").toBool());
    }

    void staleConfirmation_data() {
        QTest::addColumn<QString>("event");
        for (const auto *event : {"advance", "queue", "profile", "account", "instance", "filter", "incognito",
                                  "sponsorBlock", "downloadRemoveSponsors", "cancel"})
            QTest::newRow(event) << QString(event);
    }

    void staleConfirmation() {
        QFETCH(QString, event);
        Fixture f;
        if (event == "downloadRemoveSponsors") {
            f.store.setSetting("sponsorBlock", true);
            f.store.setSetting("downloadRemoveSponsors", true);
        }
        const auto profile = f.store.profileId();
        const auto other = f.store.addProfile("Other");
        f.app.enqueue({song(0), song(1), song(2)});
        f.open([&](QDialog &dialog) {
            if (event == "advance")
                f.app.playIndex(1);
            else if (event == "queue")
                f.app.enqueue(song(3));
            else if (event == "profile")
                QVERIFY(f.store.switchProfile(other));
            else if (event == "account")
                emit f.app.accountSessionChanged("owner", false);
            else if (event == "instance")
                f.store.setInstances({{"new", "New", QUrl("https://new.invalid"), {}}});
            else if (event == "filter")
                emit CommunityServices::forApp(f.app).changed();
            else if (event == "incognito")
                f.store.setSetting("incognito", true);
            else if (event == "downloadRemoveSponsors")
                f.store.setSetting("downloadRemoveSponsors", false);
            else if (event == "sponsorBlock")
                f.store.setSetting("sponsorBlock", true);
            else
                dialog.reject();
            QVERIFY(!dialog.isVisible());
            if (event != "cancel")
                dialog.accept();
        });
        QCOMPARE(f.store.count("downloadQueue"), 0);
        QVERIFY(f.store.switchProfile(profile));
        QCOMPARE(f.store.count("downloadQueue"), 0);
    }

    void emptyAndPrivateQueuesStayClosed() {
        Fixture f;
        f.open();
        f.app.enqueue(song(1));
        f.open();
        f.app.enqueue(song(2));
        f.store.setSetting("incognito", true);
        f.open();
        f.store.setSetting("incognito", false);
        f.open();
        QCOMPARE(f.store.count("downloadQueue"), 0);
    }
};

}

QTEST_MAIN(videre::QueueDownloadTest)
#include "queue_download_test.moc"
