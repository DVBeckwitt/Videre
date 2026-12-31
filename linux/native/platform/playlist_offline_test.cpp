#include "playlist_offline.h"
#include "downloads.h"
#include "recommendations/preferences.h"

#include <QComboBox>
#include <QDialog>
#include <QPushButton>
#include <QTemporaryDir>
#include <QTest>
#include <QSignalSpy>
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
    Downloads downloads{app};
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
