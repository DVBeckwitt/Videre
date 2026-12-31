#include "playlist_offline.h"
#include "downloads.h"
#include "download_policy.h"
#include "core/sources.h"
#include "recommendations/preferences.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QPushButton>
#include <QTemporaryDir>
#include <QTest>
#include <QSignalSpy>
#include <QSqlQuery>
#include <QTimer>

namespace videre {
namespace {

MediaItem list(const QString &name) {
    MediaItem item;
    item.kind = Kind::Playlist;
    item.id = "playlist:" + name;
    item.title = name;
    return item;
}

MediaItem song(const QString &id) {
    MediaItem item;
    item.kind = Kind::Song;
    item.id = id;
    item.title = id;
    item.isPublic = true;
    return item;
}

const auto first = list("First");
const auto second = list("Second");
const auto a = song("abcdefghijk");
const auto b = song("12345678901");
const auto c = song("ABCDEFGHIJK");

struct Fixture {
    QTemporaryDir dir;
    Store store{dir.filePath("store")};
    App app{store};
    DownloadPolicy policy{QDBusConnection("missing-bus")};
    Downloads downloads{app, nullptr, &policy};
    PlaylistOffline offline{app, downloads};
    QSignalSpy requests{&app, &App::resolveRequested};
    QString profile = store.profileId();

    void add(const MediaItem &playlist, const Items &items) {
        store.save("playlists", playlist);
        store.replace(playlist.id, items);
    }
};

}

class PlaylistOfflineTest : public QObject {
    Q_OBJECT

private slots:
    void onlyEligiblePublicTracksAfterOptIn() {
        Fixture f;
        Items items{a};
        const auto append = [&](auto edit) {
            auto track = song(QString::number(items.size()).rightJustified(11, '0'));
            edit(track);
            items.append(track);
        };
        append([](auto &s) { s.kind = Kind::LocalAudio; });
        append([](auto &s) { s.kind = Kind::Video; });
        append([](auto &s) { s.live = true; });
        append([](auto &s) { s.isPublic = false; });
        append([](auto &s) { s.extra["authenticated"] = true; });
        append([](auto &s) { s.extra["isListed"] = false; });
        append([](auto &s) { s.extra["isUpcoming"] = true; });
        append([](auto &s) { s.extra["private"] = "invalid"; });
        append([](auto &s) { s.extra["isListed"] = "true"; });
        append([](auto &s) { s.extra["authenticated"] = "false"; });
        append([](auto &s) { s.extra["filtered"] = true; });
        append([](auto &s) { s.extra["downloaded"] = true; });
        append([](auto &s) { s.url = QUrl::fromLocalFile("/fixture/audio.ogg"); });
        append([](auto &s) { s.id = "../bad"; });
        f.add(first, items);
        QCoreApplication::processEvents();
        QVERIFY(f.requests.isEmpty());
        QCOMPARE(f.store.count("downloadQueue"), 0);
        QVERIFY(!f.offline.setEnabled(f.profile, "remote", true));
        QVERIFY(!f.offline.setEnabled(f.profile, first.id, true, "invalid"));
        QVERIFY(f.offline.setEnabled(f.profile, first.id, true, "mp3"));
        QTRY_COMPARE(f.requests.size(), 1);
        QCOMPARE(f.store.count("downloadQueue"), 1);
        QCOMPARE(f.store.items("downloadQueue").first().extra["downloadFormat"].toString(), "mp3");
        QVERIFY(!f.store.setting("downloadMusicFormat").isValid());
        const auto rows = f.offline.playlists();
        QCOMPARE(rows.size(), 1);
        QCOMPARE(rows.first().total, 1);
        QCOMPARE(rows.first().queued, 1);
        QVERIFY(f.offline.protects(a.key()));
    }

    void editedCopiesStayReservedForPlaybackFromDownloads() {
        Fixture f;
        f.add(first, {a, b, c});
        auto edited = a;
        edited.extra["downloaded"] = true;
        edited.extra["sponsorSegmentsRemoved"] = true;
        edited.extra["sponsorEditId"] = "current";
        auto stale = edited;
        stale.id = c.id;
        stale.extra["sponsorEditId"] = "stale";
        f.store.replace("downloads", {edited, b, stale});
        PlaybackSources::forApp(f.app).download = [](const MediaItem &item) -> std::optional<MediaItem> {
            if (item.key() == b.key() || item.extra.value("sponsorEditId").toString() == "current")
                return item;
            return {};
        };
        QVERIFY(f.offline.setEnabled(f.profile, first.id, true));
        const auto row = f.offline.playlists().first();
        QCOMPARE(row.available, 1);
        QCOMPARE(row.edited, 1);
        QCOMPARE(row.queued, 1);
        QWidget parent;
        QTimer::singleShot(0, &parent, [&] {
            auto *dialog = parent.findChild<QDialog *>();
            QVERIFY(dialog);
            QTimer::singleShot(0, dialog, &QDialog::reject);
            auto *sync = dialog->findChild<QPushButton *>("syncMissingSongs");
            QVERIFY(sync && !sync->isEnabled());
        });
        f.offline.manage(&parent);
        f.offline.sync(f.profile, first.id);
        QVERIFY(f.offline.protects(a.key()));
        QCOMPARE(f.store.count("downloadQueue"), 0);
        QVERIFY(f.requests.isEmpty());
    }

    void sharedMembershipAndPause() {
        Fixture f;
        f.add(first, {a, b});
        f.add(second, {a});
        QVERIFY(f.offline.setEnabled(f.profile, first.id, true, "m4a"));
        QVERIFY(f.offline.setEnabled(f.profile, second.id, true, "opus"));
        QTRY_COMPARE(f.downloads.rowCount(), 2);
        QTRY_COMPARE(f.requests.size(), 1);
        QVERIFY(f.offline.setEnabled(f.profile, first.id, false));
        QVERIFY(f.offline.protects(a.key()));
        QVERIFY(!f.offline.protects(b.key()));
        QCOMPARE(f.downloads.state(0), Downloads::State::Resolving);
        QCOMPARE(f.downloads.state(1), Downloads::State::Paused);
        f.store.replace(second.id, {a, c});
        QTRY_COMPARE(f.downloads.rowCount(), 3);
        QCOMPARE(f.store.itemsByKeys("downloadQueue", {c.key()}).first().extra["downloadFormat"].toString(),
                 "ogg");
        f.store.replace(second.id, {c});
        QTRY_COMPARE(f.downloads.state(0), Downloads::State::Paused);
        QVERIFY(!f.offline.protects(a.key()));
        QVERIFY(f.offline.setEnabled(f.profile, second.id, false));
        QCOMPARE(f.downloads.state(2), Downloads::State::Paused);
        QCOMPARE(f.store.count("downloadQueue"), 3);
    }

    void sharedSongUsesStrictestWifiPolicy_data() {
        QTest::addColumn<bool>("strictFirst");
        QTest::addColumn<bool>("alreadyResolving");
        QTest::newRow("strict first") << true << false;
        QTest::newRow("unrestricted first") << false << false;
        QTest::newRow("already resolving") << false << true;
    }

    void sharedSongUsesStrictestWifiPolicy() {
        QFETCH(bool, strictFirst);
        QFETCH(bool, alreadyResolving);
        Fixture f;
        f.add(first, {a, b});
        f.add(second, {a, c});
        QSignalSpy cancellations(&f.app, &App::cancelRequested);
        if (strictFirst)
            QVERIFY(f.offline.setEnabled(f.profile, second.id, true, "original", true));
        QVERIFY(f.offline.setEnabled(f.profile, first.id, true));
        if (alreadyResolving) {
            QTRY_COMPARE(f.requests.size(), 1);
            QCOMPARE(f.requests.first().at(1).value<MediaItem>().key(), a.key());
        }
        if (!strictFirst)
            QVERIFY(f.offline.setEnabled(f.profile, second.id, true, "original", true));
        QTRY_COMPARE(f.downloads.rowCount(), 3);
        QTRY_COMPARE(f.requests.size(), alreadyResolving ? 2 : 1);
        QCOMPARE(f.requests.last().at(1).value<MediaItem>().key(), b.key());
        QCOMPARE(cancellations.size(), alreadyResolving ? 1 : 0);
        if (alreadyResolving)
            QCOMPARE(cancellations.first().first(), f.requests.first().first());
        Source failed;
        failed.error = "Fixture transfer stopped";
        emit f.app.resolved(f.requests.last().first().toULongLong(), failed);
        QTRY_VERIFY(!f.downloads.waitingReason().isEmpty());
        QVERIFY(!f.policy.allowed());
        QVERIFY(f.offline.setEnabled(f.profile, second.id, false));
        QTRY_COMPARE(f.requests.size(), alreadyResolving ? 3 : 2);
        QCOMPARE(f.requests.last().at(1).value<MediaItem>().key(), a.key());
        const auto released = f.store.itemsByKeys("downloadQueue", {c.key()});
        QCOMPARE(released.size(), 1);
        QVERIFY(!released.first().extra.value("resume").toBool());
        QVERIFY(!f.store.setting("downloadWifiOnly").isValid());
    }

    void wifiPinSurvivesRestartAndNewSongs() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto root = dir.filePath("store");
        {
            Store store(root);
            store.save("playlists", first);
            store.replace(first.id, {a});
            App app(store);
            DownloadPolicy policy{QDBusConnection("missing-bus")};
            Downloads downloads(app, nullptr, &policy);
            PlaylistOffline offline(app, downloads);
            QVERIFY(offline.setEnabled(store.profileId(), first.id, true, "original", true));
            QTRY_COMPARE(downloads.rowCount(), 1);
            QVERIFY(store.setting("offlinePlaylists").toList().value(0).toMap().value("wifiOnly").toBool());
            QVERIFY(store.items("downloadQueue").first().extra.value("resume").toBool());
        }
        Store store(root);
        App app(store);
        QSignalSpy requests(&app, &App::resolveRequested);
        DownloadPolicy policy{QDBusConnection("missing-bus")};
        Downloads downloads(app, nullptr, &policy);
        PlaylistOffline offline(app, downloads);
        QVERIFY(offline.playlists().value(0).wifiOnly);
        QTRY_COMPARE(downloads.state(0), Downloads::State::Queued);
        QVERIFY(!policy.allowed());
        store.replace(first.id, {a, b});
        QTRY_COMPARE(downloads.rowCount(), 2);
        QCOMPARE(downloads.state(1), Downloads::State::Queued);
        QVERIFY(requests.isEmpty());
        downloads.togglePaused(0);
        QCOMPARE(downloads.state(0), Downloads::State::Paused);
        const auto held = store.itemsByKeys("downloadQueue", {a.key()}).first();
        QVERIFY(held.extra.value("downloadWifiOnly").toBool());
        QVERIFY(!held.extra.value("resume").toBool());
        QCOMPARE(downloads.state(1), Downloads::State::Queued);
        QVERIFY(!policy.allowed());
    }

    void manualRetryKeepsWifiWithStaleProgressMarker() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.filePath("store"));
        App app(store);
        DownloadPolicy policy{QDBusConnection("missing-bus")};
        {
            Downloads downloads(app, nullptr, &policy);
            downloads.enqueue(a);
            downloads.togglePaused(0);
        }
        const QDir directory(store.profileDir() + "/downloads");
        QCOMPARE(directory.entryList({"*.pending"}).size(), 1);
        auto retry = store.items("downloadQueue").first();
        retry.extra["downloadWifiOnly"] = true;
        store.save("downloadQueue", retry);
        Downloads downloads(app, nullptr, &policy);
        downloads.togglePaused(0);
        QCOMPARE(downloads.state(0), Downloads::State::Queued);
        QVERIFY(!policy.allowed());
    }

    void wifiPinLeavesManualJobAlone() {
        Fixture f;
        f.downloads.enqueue(a);
        QTRY_COMPARE(f.requests.size(), 1);
        const auto original = f.store.items("downloadQueue").first().toJson();
        f.add(first, {a, b});
        QVERIFY(f.offline.setEnabled(f.profile, first.id, true, "original", true));
        QTRY_COMPARE(f.downloads.rowCount(), 2);
        QCOMPARE(f.store.itemsByKeys("downloadQueue", {a.key()}).first().toJson(), original);
        QCOMPARE(f.downloads.state(0), Downloads::State::Resolving);
        f.downloads.togglePaused(0);
        QCOMPARE(f.downloads.state(1), Downloads::State::Queued);
        QVERIFY(!f.policy.allowed());
    }

    void releaseLargePlaylistWithOneQueueWrite() {
        Fixture f;
        f.downloads.enqueue(a);
        QTRY_COMPARE(f.requests.size(), 1);
        Items tracks;
        for (int i = 0; i < 100; ++i)
            tracks.append(song(QString::number(i).rightJustified(11, '0')));
        f.add(first, tracks);
        QVERIFY(f.offline.setEnabled(f.profile, first.id, true, "mp3"));
        QTRY_COMPARE(f.downloads.rowCount(), 101);
        QSignalSpy writes(&f.store, &Store::collectionChanged);
        QVERIFY(f.offline.setEnabled(f.profile, first.id, false));
        QCOMPARE(writes.size(), 1);
        QCOMPARE(writes.first().first().toString(), "downloadQueue");
        QCOMPARE(f.downloads.state(0), Downloads::State::Resolving);
        for (int row = 1; row < f.downloads.rowCount(); ++row)
            QCOMPARE(f.downloads.state(row), Downloads::State::Paused);
        QCOMPARE(f.requests.size(), 1);
        QCOMPARE(f.store.count("downloadQueue"), 101);
    }

    void deletionAndManualPauseStayRespected() {
        Fixture f;
        f.add(first, {a, b});
        QVERIFY(f.offline.setEnabled(f.profile, first.id, true));
        QTRY_COMPARE(f.downloads.rowCount(), 2);
        f.downloads.togglePaused(1);
        f.downloads.remove(0);
        f.store.replace(first.id, {b, a});
        QCoreApplication::processEvents();
        QCOMPARE(f.downloads.rowCount(), 1);
        f.store.replace(first.id, {c, b, a});
        QTRY_COMPARE(f.downloads.rowCount(), 2);
        QVERIFY(!f.store.contains("downloadQueue", a));
        f.offline.sync(f.profile, first.id);
        QTRY_COMPARE(f.downloads.rowCount(), 3);
        QVERIFY(f.store.contains("downloadQueue", a));
        QCOMPARE(f.downloads.state(0), Downloads::State::Paused);
    }

    void profileAndAccountScope() {
        Fixture f;
        const auto other = f.store.addProfile("Other");
        f.add(first, {a});
        f.store.setSetting("incognito", true);
        QVERIFY(!f.offline.setEnabled(f.profile, first.id, true));
        f.store.setSetting("incognito", false);
        QVERIFY(f.offline.setEnabled(f.profile, first.id, true));
        QTRY_COMPARE(f.requests.size(), 1);
        emit f.app.accountSessionChanged("fixture", false);
        QCOMPARE(f.downloads.state(0), Downloads::State::Paused);
        f.store.replace(first.id, {a, b});
        QVERIFY(f.store.switchProfile(other));
        f.add(first, {c});
        QVERIFY(!f.offline.setEnabled(f.profile, first.id, true));
        f.offline.sync(f.profile, first.id);
        QCoreApplication::processEvents();
        QCOMPARE(f.store.count("downloadQueue"), 0);
        QVERIFY(!f.offline.protects(a.key()));
        QVERIFY(!f.offline.playlists().first().enabled);
        QCOMPARE(f.requests.size(), 1);
    }

    void manageOnlyAfterConsent_data() {
        QTest::addColumn<bool>("profileWifi");
        QTest::addColumn<bool>("pinWifi");
        QTest::newRow("default") << false << false;
        QTest::newRow("playlist") << false << true;
        QTest::newRow("profile") << true << false;
    }

    void manageOnlyAfterConsent() {
        QFETCH(bool, profileWifi);
        QFETCH(bool, pinWifi);
        Fixture f;
        if (profileWifi)
            f.store.setSetting("downloadWifiOnly", true);
        f.add(first, {a});
        QWidget parent;
        QTimer::singleShot(0, &parent, [&] {
            auto *dialog = parent.findChild<QDialog *>();
            QVERIFY(dialog);
            QTimer::singleShot(0, dialog, &QDialog::reject);
            auto *format = dialog->findChild<QComboBox *>("offlinePlaylistFormat");
            auto *toggle = dialog->findChild<QPushButton *>("keepPlaylistOffline");
            auto *sync = dialog->findChild<QPushButton *>("syncMissingSongs");
            auto *wifiOnly = dialog->findChild<QCheckBox *>("offlinePlaylistWifiOnly");
            QVERIFY(format && toggle && sync && wifiOnly);
            QCOMPARE(wifiOnly->isEnabled(), !profileWifi);
            QCOMPARE(wifiOnly->isChecked(), profileWifi);
            QVERIFY(!sync->isEnabled());
            QVERIFY(format->isEnabled());
            QCOMPARE(f.store.count("downloadQueue"), 0);
            format->setCurrentIndex(format->findData("m4a"));
            if (pinWifi)
                wifiOnly->click();
            toggle->click();
            QCOMPARE(wifiOnly->isChecked(), profileWifi || pinWifi);
            QVERIFY(!wifiOnly->isEnabled());
            QVERIFY(!format->isEnabled());
        });
        f.offline.manage(&parent);
        QTRY_COMPARE(f.downloads.rowCount(), 1);
        QCOMPARE(f.store.items("downloadQueue").first().extra["downloadFormat"].toString(), "m4a");
        QCOMPARE(f.offline.playlists().first().wifiOnly, pinWifi);
        QCOMPARE(f.policy.allowed(), !profileWifi && !pinWifi);
        if (profileWifi) {
            f.store.setSetting("downloadWifiOnly", false);
            QTRY_COMPARE(f.requests.size(), 1);
        }
    }

    void queueWriteFailureKeepsNewSongsEligible() {
        Fixture f;
        f.add(first, {a});
        {
            auto db = QSqlDatabase::addDatabase("QSQLITE", f.dir.path());
            db.setDatabaseName(QDir(f.store.root()).filePath("videre.sqlite"));
            QVERIFY(db.open());
            QSqlQuery query(db);
            QVERIFY(query.exec("CREATE TRIGGER deny_queue BEFORE INSERT ON media "
                               "WHEN NEW.bucket='downloadQueue' BEGIN SELECT RAISE(FAIL,'fixture'); END"));
            QVERIFY(f.offline.setEnabled(f.profile, first.id, true));
            QCoreApplication::processEvents();
            QCOMPARE(f.store.count("downloadQueue"), 0);
            QVERIFY(query.exec("DROP TRIGGER deny_queue"));
        }
        QSqlDatabase::removeDatabase(f.dir.path());
        f.store.replace(first.id, {a, b});
        QTRY_COMPARE(f.store.count("downloadQueue"), 2);
    }

    void recreatedNameDoesNotCaptureRenamedPin() {
        Fixture f;
        f.add(first, {a});
        QVERIFY(f.offline.setEnabled(f.profile, first.id, true));
        QTRY_COMPARE(f.downloads.rowCount(), 1);
        auto renamed = second;
        renamed.extra["portablePlaylistId"] = recommendationPlaylistId(first);
        QString error;
        QVERIFY(
            f.store.replaceCollections(f.profile, {{"playlists", {renamed}}}, &error, first.id, second.id));
        const auto moved = f.offline.playlists();
        QCOMPARE(moved.size(), 1);
        QCOMPARE(moved.first().id, second.id);
        QVERIFY(moved.first().enabled);
        f.add(first, {b});
        QVERIFY(f.offline.setEnabled(f.profile, first.id, true));
        QTRY_COMPARE(f.downloads.rowCount(), 2);
        QVERIFY(f.store.replaceCollections(f.profile, {{"playlists", {renamed}}, {first.id, {}}}, &error));
        QTRY_VERIFY(!f.offline.protects(b.key()));
        QVERIFY(f.offline.setEnabled(f.profile, second.id, false));
        QVERIFY(!f.offline.protects(a.key()));
        QVERIFY(!f.offline.playlists().first().enabled);
    }

    void switchProfileDuringOptIn() {
        Fixture f;
        const auto other = f.store.addProfile("Other");
        f.add(first, {a});
        connect(&f.store, &Store::settingChanged, &f.app, [&](const QString &name) {
            if (name == "offlinePlaylists")
                QVERIFY(f.store.switchProfile(other));
        });
        QVERIFY(!f.offline.setEnabled(f.profile, first.id, true));
        QCOMPARE(f.store.profileId(), other);
        QCoreApplication::processEvents();
        QVERIFY(f.requests.isEmpty());
        QVERIFY(!f.offline.protects(a.key()));
    }

    void resumeNeedsCurrentPlaylistMembership_data() {
        QTest::addColumn<bool>("pinned");
        QTest::addColumn<bool>("member");
        QTest::newRow("disabled") << false << true;
        QTest::newRow("removed before startup") << true << false;
        QTest::newRow("active") << true << true;
    }

    void resumeNeedsCurrentPlaylistMembership() {
        QFETCH(bool, pinned);
        QFETCH(bool, member);
        QTemporaryDir dir;
        Store store(dir.filePath("store"));
        store.save("playlists", first);
        store.replace(first.id, {a});
        {
            App app(store);
            Downloads downloads(app);
            PlaylistOffline offline(app, downloads);
            QVERIFY(offline.setEnabled(store.profileId(), first.id, true));
            QTRY_COMPARE(downloads.rowCount(), 1);
            QVERIFY(store.items("downloadQueue").first().extra["resume"].toBool());
        }
        if (!pinned)
            store.setSetting("offlinePlaylists", {});
        if (!member)
            store.clear(first.id);
        App app(store);
        QSignalSpy requests(&app, &App::resolveRequested);
        Downloads downloads(app);
        PlaylistOffline offline(app, downloads);
        QCOMPARE(offline.protects(a.key()), pinned && member);
        if (pinned && member) {
            QTRY_COMPARE(requests.size(), 1);
        } else {
            QCoreApplication::processEvents();
            QCOMPARE(downloads.state(0), Downloads::State::Paused);
            QVERIFY(requests.isEmpty());
        }
    }

    void unrelatedRememberedSignInKeepsPlaylistResuming_data() {
        QTest::addColumn<QString>("account");
        QTest::addColumn<bool>("signedIn");
        QTest::addColumn<bool>("resume");
        QTest::newRow("unrelated restore") << QString("other") << true << true;
        QTest::newRow("unrelated sign-out") << QString("other") << false << false;
        QTest::newRow("selected account") << QString("selected") << true << false;
        QTest::newRow("download primary") << QString("primary") << true << false;
        QTest::newRow("download backup") << QString("backup") << true << false;
        QTest::newRow("song origin") << QString("origin") << true << false;
        QTest::newRow("new sign-in") << QString("new") << true << false;
    }

    void unrelatedRememberedSignInKeepsPlaylistResuming() {
        QFETCH(QString, account);
        QFETCH(bool, signedIn);
        QFETCH(bool, resume);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.filePath("store"));
        store.setInstances({{"selected", "Selected", QUrl("https://selected.invalid"), {}},
                            {"primary", "Primary", QUrl("https://primary.invalid"), {{"downloadPrimary", true}}},
                            {"backup", "Backup", QUrl("https://backup.invalid"), {{"downloadBackup", 1}}},
                            {"origin", "Origin", QUrl("https://origin.invalid"), {}},
                            {"other", "Other", QUrl("https://other.invalid"), {}},
                            {"new", "New", QUrl("https://new.invalid"), {}}});
        if (signedIn && account != "new")
            store.setSetting("accountSessionBindings", QVariantMap{{account, "remembered"}});
        auto track = a;
        track.instanceId = "origin";
        store.save("playlists", first);
        store.replace(first.id, {track});
        {
            App app(store);
            Downloads downloads(app);
            PlaylistOffline offline(app, downloads);
            QVERIFY(offline.setEnabled(store.profileId(), first.id, true));
            QTRY_COMPARE(downloads.rowCount(), 1);
        }

        App app(store);
        QSignalSpy requests(&app, &App::resolveRequested);
        QSignalSpy cancellations(&app, &App::cancelRequested);
        Downloads downloads(app);
        PlaylistOffline offline(app, downloads);
        QTRY_COMPARE(requests.size(), 1);
        QCOMPARE(downloads.state(0), Downloads::State::Resolving);
        emit app.accountSessionChanged(account, signedIn);
        QCOMPARE(downloads.state(0), resume ? Downloads::State::Resolving : Downloads::State::Paused);
        QCOMPARE(store.items("downloadQueue").first().extra["resume"].toBool(), resume);
        QCOMPARE(cancellations.size(), resume ? 0 : 1);
        store.setSetting("incognito", true);
        QCOMPARE(downloads.state(0), Downloads::State::Paused);
        QCOMPARE(cancellations.size(), 1);
    }

    void restartAndRename() {
        QTemporaryDir temp;
        Store store(temp.filePath("store"));
        store.save("playlists", first);
        store.replace(first.id, {a});
        {
            App app(store);
            Downloads downloads(app);
            PlaylistOffline offline(app, downloads);
            QVERIFY(offline.setEnabled(store.profileId(), first.id, true, "mp3"));
            QTRY_COMPARE(downloads.rowCount(), 1);
            downloads.remove(0);
        }
        store.replace(first.id, {b, a});
        App app(store);
        Downloads downloads(app);
        PlaylistOffline offline(app, downloads);
        QTRY_COMPARE(downloads.rowCount(), 1);
        QVERIFY(store.contains("downloadQueue", b));
        QVERIFY(!store.contains("downloadQueue", a));
        auto renamed = second;
        renamed.extra["portablePlaylistId"] = recommendationPlaylistId(first);
        QString error;
        QVERIFY(store.replaceCollections(store.profileId(), {{"playlists", {renamed}}}, &error, first.id,
                                         second.id));
        QTRY_VERIFY(offline.playlists().first().enabled);
        QCOMPARE(offline.playlists().first().format, "mp3");
        QVERIFY(store.replaceCollections(store.profileId(), {{"playlists", {}}, {second.id, {}}}, &error));
        QTRY_VERIFY(!offline.protects(b.key()));
        QCOMPARE(downloads.state(0), Downloads::State::Paused);
        store.save("playlists", second);
        store.replace(second.id, {c});
        QCoreApplication::processEvents();
        QVERIFY(!store.contains("downloadQueue", c));
    }
};

}

QTEST_MAIN(videre::PlaylistOfflineTest)
#include "playlist_offline_test.moc"
