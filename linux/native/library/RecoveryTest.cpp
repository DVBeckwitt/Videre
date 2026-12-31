#include "recovery.h"
#include "core/cover.h"

#include <QJsonDocument>
#include <QTemporaryDir>
#include <QTest>
#include <QUuid>
#include <limits>

namespace videre::library {
namespace {

const auto shortcutKey = QStringLiteral("musicPlaylistShortcuts");
const auto deletedAt = QDateTime::fromString("2024-02-29T13:14:15.016Z", Qt::ISODateWithMs);

MediaItem playlist(const QString &title) {
    MediaItem item;
    item.kind = Kind::Playlist;
    item.id = "playlist:" + title;
    item.title = title;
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

QJsonArray serialized(const Items &items) {
    QJsonArray result;
    for (const auto &item : items)
        result.append(item.toJson());
    return result;
}

}

class RecoveryTest final : public QObject {
    Q_OBJECT

  private slots:
    void restartPreservesCoverMetadataAndRepeatedRows() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        auto header = playlist("Café");
        header.description = "Side B";
        QImage cover(16, 16, QImage::Format_RGB32);
        cover.fill(Qt::green);
        QBuffer buffer;
        QVERIFY(buffer.open(QIODevice::WriteOnly));
        QVERIFY(cover.save(&buffer, "JPEG"));
        header.extra = {{"cover", QString::fromLatin1(buffer.data().toBase64())},
                        {"music", true},
                        {"folder", "Music/Folk"},
                        {"portablePlaylistId", "local:original"}};
        MediaItem local;
        local.kind = Kind::LocalAudio;
        local.id = "device:" + QString(64, 'a');
        local.url = QUrl::fromLocalFile(dir.filePath("unmounted #1.flac"));
        local.extra = {{"libraryPath", true}, {"revision", "saved revision"}};
        const Items tracks{song("A"), local, song("A")};
        QString id, error;
        {
            Store store(dir.path());
            store.save("playlists", header);
            store.setSetting(shortcutKey, QStringList{header.id});
            store.replace(header.id, tracks);
            QVERIFY2(deletePlaylist(store, header.id, &error, deletedAt), qPrintable(error));
            QCOMPARE(store.count("playlists"), 0);
            QCOMPARE(store.count(header.id), 0);
            QVERIFY(store.setting(shortcutKey).toStringList().isEmpty());
            const auto deleted = deletedPlaylists(store, deletedAt);
            QCOMPARE(deleted.size(), 1);
            id = deleted.first().id;
            QVERIFY(!QUuid(id).isNull());
            QCOMPARE(QUuid(id).toString(QUuid::WithoutBraces), id);
            QCOMPARE(deleted.first().count, 3);
            QCOMPARE(deleted.first().title, header.title);
            QCOMPARE(serialized(store.items("deletedPlaylist:" + id)), serialized(tracks));
            QVERIFY(!QJsonDocument(store.exportProfile()).toJson().contains(id.toUtf8()));
        }
        Store store(dir.path());
        const auto later = deletedAt.addDays(1);
        QCOMPARE(deletedPlaylists(store, later).size(), 1);
        auto imported = playlist("Imported");
        imported.extra["portablePlaylistId"] = header.extra.value("portablePlaylistId");
        store.save("playlists", imported);
        QVERIFY(!restorePlaylist(store, id, "Recovered", &error, later));
        QVERIFY(!error.isEmpty());
        QCOMPARE(serialized(store.items("playlists")), serialized({imported}));
        QCOMPARE(store.count("deletedPlaylist:" + id), 3);
        store.remove("playlists", imported);
        QVERIFY2(restorePlaylist(store, id, "  Recovered  ", &error, later), qPrintable(error));
        header.title = "Recovered";
        header.id = "playlist:Recovered";
        const auto restored = store.items("playlists");
        QCOMPARE(serialized(restored), serialized({header}));
        QCOMPARE(playlistCover(restored.first()).size(), cover.size());
        QCOMPARE(store.setting(shortcutKey).toStringList(), QStringList{header.id});
        QCOMPARE(serialized(store.items(header.id)), serialized(tracks));
        QCOMPARE(store.count("deletedPlaylists"), 0);
        QCOMPARE(store.count("deletedPlaylist:" + id), 0);
        QVERIFY(!restorePlaylist(store, id, "Another", &error, later));
        QVERIFY(!error.isEmpty());
        QCOMPARE(store.count("playlist:Another"), 0);
    }

    void restoresEmptyPlaylistsToOriginalSlots_data() {
        QTest::addColumn<bool>("newestFirst");
        QTest::newRow("newest first") << true;
        QTest::newRow("oldest first") << false;
    }

    void restoresEmptyPlaylistsToOriginalSlots() {
        QFETCH(bool, newestFirst);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const Items headers{playlist("A"), playlist("B"), playlist("C"), playlist("D"), playlist("E")};
        store.replace("playlists", headers);
        const QStringList shortcuts{"playlist:B", "playlist:A", "playlist:D", "playlist:E", "playlist:C"};
        store.setSetting(shortcutKey, shortcuts);
        const auto later = deletedAt.addSecs(1);
        QVERIFY(deletePlaylist(store, "playlist:B", nullptr, deletedAt));
        QVERIFY(deletePlaylist(store, "playlist:D", nullptr, later));
        const auto deleted = deletedPlaylists(store, later);
        QCOMPARE(deleted.size(), 2);
        QCOMPARE(deleted.first().title, "D");
        QCOMPARE(deleted.last().title, "B");
        QCOMPARE(deleted.first().count, 0);
        const auto first = deleted.at(newestFirst ? 0 : 1);
        const auto next = deleted.at(newestFirst ? 1 : 0);
        QVERIFY(restorePlaylist(store, first.id, first.title, nullptr, later));
        auto partial = headers;
        partial.removeAt(newestFirst ? 1 : 3);
        QCOMPARE(serialized(store.items("playlists")), serialized(partial));
        auto visible = shortcuts;
        visible.removeOne("playlist:" + next.title);
        QCOMPARE(store.setting(shortcutKey).toStringList(), visible);
        QVERIFY(restorePlaylist(store, next.id, next.title, nullptr, later));
        QCOMPARE(serialized(store.items("playlists")), serialized(headers));
        QCOMPARE(store.setting(shortcutKey).toStringList(), shortcuts);
    }

    void tracksOnlyAndRecreatedNamesNeverOverwrite() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        store.replace("playlist:Mix", {song("original")});
        QVERIFY(deletePlaylist(store, "playlist:Mix", nullptr, deletedAt));
        const auto deleted = deletedPlaylists(store, deletedAt);
        QCOMPARE(deleted.size(), 1);
        const auto id = deleted.first().id;
        store.replace("playlist:Mix", {song("new")});
        QString error;
        QVERIFY(!restorePlaylist(store, id, "mix", &error, deletedAt));
        QVERIFY(!error.isEmpty());
        QCOMPARE(serialized(store.items("playlist:Mix")), serialized({song("new")}));
        store.save("playlists", playlist("Mix"));
        QVERIFY(deletePlaylist(store, "playlist:Mix", nullptr, deletedAt.addSecs(1)));
        const auto later = deletedAt.addSecs(2);
        const auto both = deletedPlaylists(store, later);
        QCOMPARE(both.size(), 2);
        const auto newer = both.first().id;
        QVERIFY(newer != id);
        store.save("playlists", playlist("Empty"));
        QVERIFY(!restorePlaylist(store, id, "empty", &error, later));
        QVERIFY(store.contains("playlists", playlist("Empty")));
        QVERIFY(restorePlaylist(store, newer, "Mix", &error, later));
        for (const auto &name : QStringList{"MIX", " ", "bad\nname", QString(257, 'x')})
            QVERIFY(!restorePlaylist(store, id, name, &error, later));
        QVERIFY(restorePlaylist(store, id, "Original mix", &error, later));
        QVERIFY(store.contains("playlists", playlist("Original mix")));
        QCOMPARE(serialized(store.items("playlist:Original mix")), serialized({song("original")}));
        QCOMPARE(serialized(store.items("playlist:Mix")), serialized({song("new")}));
        QVERIFY(!restorePlaylist(store, newer, "Stale", &error, later));
    }

    void purgeRespectsProfilesExpiryAndRemainingSlots() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto owner = store.profileId();
        const auto expiry = deletedAt.addDays(30);
        store.replace("playlists",
                      {playlist("A"), playlist("B"), playlist("C"), playlist("D"), playlist("E")});
        store.save("playlist:B", song("early"));
        store.save("playlist:D", song("later"));
        QVERIFY(deletePlaylist(store, "playlist:B", nullptr, deletedAt));
        QVERIFY(deletePlaylist(store, "playlist:D", nullptr, deletedAt.addDays(1)));
        const auto pending = deletedPlaylists(store, expiry.addMSecs(-1));
        QCOMPARE(pending.size(), 2);
        const auto old = pending.last();
        QCOMPARE(old.deletedAt, deletedAt);
        QCOMPARE(old.expiresAt, expiry);
        QVERIFY(store.switchProfile(store.addProfile("Other")));
        QVERIFY(deletedPlaylists(store, deletedAt).isEmpty());
        QVERIFY(!restorePlaylist(store, old.id, "B", nullptr, deletedAt));
        QVERIFY(purgePlaylists(store, nullptr, expiry.addDays(2)));
        QVERIFY(store.switchProfile(owner));
        QCOMPARE(deletedPlaylists(store, expiry.addMSecs(-1)).size(), 2);
        QCOMPARE(deletedPlaylists(store, expiry).size(), 1);
        QVERIFY(!restorePlaylist(store, old.id, "B", nullptr, expiry));
        QVERIFY(purgePlaylists(store, nullptr, expiry));
        QCOMPARE(store.count("deletedPlaylist:" + old.id), 0);
        QCOMPARE(store.count("deletedPlaylists"), 1);
        const auto newer = pending.first();
        QVERIFY(restorePlaylist(store, newer.id, "D", nullptr, newer.expiresAt.addMSecs(-1)));
        QCOMPARE(serialized(store.items("playlists")),
                 serialized({playlist("A"), playlist("C"), playlist("D"), playlist("E")}));
        QCOMPARE(serialized(store.items("playlist:D")), serialized({song("later")}));
    }

    void invalidClockLeavesActiveSongsAlone() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const Items tracks{song("keep"), song("keep")};
        store.replace("playlist:Keep", tracks);
        for (const auto time : {qint64(-1), std::numeric_limits<qint64>::max()}) {
            const auto now = QDateTime::fromMSecsSinceEpoch(time).toUTC();
            QString error;
            QVERIFY(!deletePlaylist(store, "playlist:Keep", &error, now));
            QVERIFY(!error.isEmpty());
            QCOMPARE(serialized(store.items("playlist:Keep")), serialized(tracks));
            QCOMPARE(store.count("deletedPlaylists"), 0);
        }
    }

    void invalidTimestampCannotPurgeArchivedSongs() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const Items tracks{song("keep"), song("keep")};
        store.replace("playlist:Keep", tracks);
        QVERIFY(deletePlaylist(store, "playlist:Keep", nullptr, deletedAt));
        auto records = store.items("deletedPlaylists");
        QCOMPARE(records.size(), 1);
        records.first().extra["deletedAt"] = 0.5;
        store.replace("deletedPlaylists", records);
        QString error;
        QVERIFY(!purgePlaylists(store, &error, deletedAt));
        QVERIFY(!error.isEmpty());
        QCOMPARE(serialized(store.items("deletedPlaylists")), serialized(records));
        QCOMPARE(serialized(store.items("deletedPlaylist:" + records.first().id)), serialized(tracks));
    }

    void missingArchivedRowsCannotBecomeAnEmptyPlaylist() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        store.save("playlist:Lost", song("lost"));
        QVERIFY(deletePlaylist(store, "playlist:Lost", nullptr, deletedAt));
        const auto pending = deletedPlaylists(store, deletedAt);
        QCOMPARE(pending.size(), 1);
        const auto id = pending.first().id;
        const auto archive = serialized(store.items("deletedPlaylists"));
        store.clear("deletedPlaylist:" + id);
        QString error;
        QVERIFY(!restorePlaylist(store, id, "Lost", &error, deletedAt));
        QVERIFY(!error.isEmpty());
        QCOMPARE(serialized(store.items("deletedPlaylists")), archive);
        QCOMPARE(store.count("playlists"), 0);
        QCOMPARE(store.count("playlist:Lost"), 0);
    }

    void rejectsUnrelatedCollectionsAndMissingPlaylists() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto item = song("keep");
        store.save("favorites", item);
        const auto saved = serialized(store.items("favorites"));
        QCOMPARE(saved.size(), 1);
        QVERIFY(saved.first().toObject().value("extra").toObject().value("savedAt").toInteger() > 0);
        store.save("history", item);
        auto remote = playlist("Remote");
        remote.id = "PLremote";
        remote.isPublic = true;
        store.save("playlists", remote);
        for (const auto &bucket : {"favorites", "history", "playlists", "playlist:", "playlist:Missing",
                                   "PLremote", "deletedPlaylists"}) {
            QString error;
            QVERIFY(!deletePlaylist(store, bucket, &error, deletedAt));
            QVERIFY(!error.isEmpty());
            QVERIFY(!restorePlaylist(store, bucket, "Recovered", &error, deletedAt));
        }
        QCOMPARE(serialized(store.items("playlists")), serialized({remote}));
        QCOMPARE(serialized(store.items("favorites")), saved);
        QCOMPARE(serialized(store.items("history")), serialized({item}));
        QVERIFY(deletedPlaylists(store, deletedAt).isEmpty());
    }
};

}

QTEST_GUILESS_MAIN(videre::library::RecoveryTest)
#include "RecoveryTest.moc"
