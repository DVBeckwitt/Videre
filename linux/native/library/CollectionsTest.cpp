#include "Collections.h"
#include "FileRevision.h"
#include "LocalDocuments.h"

#include <QTemporaryDir>
#include <QtTest>
#include <sys/file.h>
#include <sys/xattr.h>

using namespace videre::library;

class CollectionsTest : public QObject {
    Q_OBJECT
    QTemporaryDir temp;
    Tracks tracks;

    QString create(const QString &name, const QByteArray &data) {
        QFile file(temp.filePath(name));
        if (!QDir().mkpath(QFileInfo(file).absolutePath()) || !file.open(QIODevice::WriteOnly) ||
            file.write(data) != data.size())
            qFatal("Could not create a test document");
        return file.fileName();
    }

  private slots:
    void initTestCase() {
        QVERIFY(temp.isValid());
        for (const auto &name :
             QStringList{"#Side.flac", "Folder #1/Disc one.flac", "Café.mp3", "Other/Café.mp3"}) {
            Track track;
            track.path = create(name, "audio");
            track.root = temp.path();
            track.revision = fileRevision(track.path).value();
            track.durationMs = 125500;
            track.artist = "Studio";
            tracks.append(track);
        }
    }

    void roundTrip() {
        const auto path = temp.filePath("Mix.m3u8");
        const Tracks selected{tracks[1], tracks[0], tracks[2], tracks[1]};
        const auto data = exportPlaylist(selected, path);
        QVERIFY(data);
        QString error;
        QVERIFY2(writeDocument(path, *data, {}, &error), qPrintable(error));
        QCOMPARE(readCollections({path}, tracks).playlists.first().members,
                 QStringList({tracks[1].path, tracks[0].path, tracks[2].path, tracks[1].path}));
        const auto old = fileRevision(path);
        QVERIFY(old);
        QVERIFY(!writeDocument(path, "oops", {}, &error));
        QVERIFY(writeDocument(path, "Folder #1/Disc one.flac", old, &error));
        QVERIFY(!writeDocument(path, "oops", old, &error));
        QCOMPARE(readDocument(path, 1024).value(), "Folder #1/Disc one.flac");
    }

    void exactAndPortable() {
        const auto doc = create(
            "names.m3u8",
            "https://test.invalid/Caf%C3%A9.mp3\nfile://remote/path.mp3\nC:\\Users\\Music\\Disc one.flac\n"
            "C:\\Users\\Music\\Café.mp3\nC:\\Users\\Music\\Other\\Café.mp3\n" +
                QUrl::fromLocalFile(tracks[0].path).toEncoded() + "\n");
        const auto exact = readCollections({doc}, tracks);
        QCOMPARE(exact.playlists.first().members, QStringList{tracks[0].path});
        QCOMPARE(exact.unmatched, 5);
        const auto portable = readCollections({doc}, tracks, true);
        QCOMPARE(portable.playlists.first().members,
                 QStringList({tracks[1].path, tracks[3].path, tracks[0].path}));
        QCOMPARE(portable.unmatched, 3);
    }

    void portableAlbumTracksRequireUniqueSuffixes() {
        Tracks albums;
        QStringList expected;
        const QByteArray ambiguous("D:/Album 1/Disc 1/01.flac\n");
        QByteArray list = ambiguous;
        for (int artist = 0; artist < 100; ++artist) {
            for (int album = 0; album < 5; ++album) {
                for (int number = 1; number <= 10; ++number) {
                    const auto path = QString("Ensemble %1/Album %2/Disc 1/%3.flac")
                                          .arg(artist)
                                          .arg(album)
                                          .arg(number, 2, 10, QLatin1Char('0'));
                    Track track;
                    track.path = temp.filePath(path);
                    albums.append(track);
                    expected.append(track.path);
                    list.append("D:/Music/").append(path.toUpper().toUtf8()).append('\n');
                }
            }
        }
        list.append(ambiguous);
        list.append("D:/Unknown/Album 1/Disc 1/01.flac\n");
        list.append("D:/../Ensemble 0/Album 0/Disc 1/01.flac\n");
        list.append("D:/Ensemble 0/Album 0/Disc 1/01.flac\n");
        expected.append(expected.constFirst());
        const auto doc = create("portable-albums.m3u8", list);
        const auto result = readCollections({doc}, albums, true);
        QCOMPARE(result.unreadable, 0);
        QCOMPARE(result.unmatched, 4);
        QCOMPARE(result.playlists.size(), 1);
        QCOMPARE(result.playlists.first().members, expected);
    }

    void portableCollisions() {
        auto alternate = tracks[3];
        alternate.root = QFileInfo(alternate.path).absolutePath();
        auto path = temp.filePath("portable.m3u8");
        QVERIFY(!exportPlaylist({tracks[2], alternate}, path, true));
        QVERIFY(exportPlaylist({alternate, alternate}, path, true));
        QVERIFY(exportPlaylist({tracks[2], alternate}, path, false));
    }

    void boundedAndLegacy() {
        const auto legacy = create("legacy.m3u", "Caf\xe9.mp3\r\n");
        QCOMPARE(readCollections({legacy}, tracks).playlists.first().members, QStringList{tracks[2].path});
        const auto utf8 = create("utf.m3u8", "Caf\xe9.mp3\r\n");
        QCOMPARE(readCollections({utf8}, tracks).unreadable, 1);
        const auto oversize = create("long.m3u8", QByteArray(4100, 'x'));
        QCOMPARE(readCollections({oversize}, tracks).unreadable, 1);
        const auto duplicate = create("duplicate.pls", "[playlist]\nFile1=Café.mp3\nFile1=#Side.flac\n");
        QCOMPARE(readCollections({duplicate}, tracks).unreadable, 1);
        const auto ordered =
            create("ordered.pls", "[playlist]\nFile2=#Side.flac\nFile1=Café.mp3\nFile3=Café.mp3\n");
        QCOMPARE(readCollections({ordered}, tracks).playlists.first().members,
                 QStringList({tracks[2].path, tracks[0].path, tracks[2].path}));
    }

    void noLinksOrChangedFiles() {
        const auto link = temp.filePath("linked.m3u");
        QVERIFY(QFile::link(tracks.first().path, link));
        QVERIFY(!readDocument(link, 1024));
        QString error;
        QVERIFY(!writeDocument(link, "oops", {}, &error));
        QCOMPARE(readDocument(tracks.first().path, 1024).value(), "audio");
        const auto empty = create("empty.m3u", {});
        const auto approved = fileRevision(empty, true);
        QVERIFY(approved);
        QVERIFY(writeDocument(empty, "text", approved, &error));
        QFile restricted(empty);
        QVERIFY(restricted.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ReadGroup));
        QVERIFY(writeDocument(empty, "next", fileRevision(empty), &error));
        QVERIFY(restricted.permissions().testFlag(QFile::ReadGroup));
        QVERIFY(!restricted.permissions().testFlag(QFile::ReadOther));
    }

    void atomicExportPreservesAttributesAndRejectsConcurrentChanges() {
        const auto path = create("shared.m3u8", "before");
        const auto encoded = QFile::encodeName(path);
        const int attribute = ::setxattr(encoded, "user.videre", "playlist", 8, 0);
        QVERIFY(attribute == 0 || errno == ENOTSUP);
        QString error;
        QVERIFY2(writeDocument(path, "after", fileRevision(path), &error), qPrintable(error));
        if (attribute == 0) {
            QByteArray value(8, '\0');
            QCOMPARE(::getxattr(encoded, "user.videre", value.data(), value.size()), 8);
            QCOMPARE(value, "playlist");
        }
        QFile lock(path);
        QVERIFY(lock.open(QIODevice::ReadOnly));
        QCOMPARE(::flock(lock.handle(), LOCK_EX | LOCK_NB), 0);
        QVERIFY(!writeDocument(path, "conflict", fileRevision(path), &error));
        lock.close();
        const auto linked = temp.filePath("link.m3u8");
        QCOMPARE(::link(encoded, QFile::encodeName(linked)), 0);
        QVERIFY(!writeDocument(path, "change shared", fileRevision(path), &error));
        QCOMPARE(readDocument(linked, 100).value(), "after");
        QVERIFY(QFile::remove(linked));
        const auto displaced = temp.filePath("preserved.m3u8");
        const auto revision = fileRevision(path);
        bool replaced = false;
        const auto writer = [&](QFile &, QFile &output, QString *) {
            if (output.write("new") != 3 || !QFile::rename(path, displaced))
                return false;
            replaced = create("shared.m3u8", "another writer") == path;
            return replaced;
        };
        QVERIFY(!saveFile(path, revision, writer, &error));
        QVERIFY(replaced);
        QCOMPARE(readDocument(path, 100).value(), "another writer");
        QCOMPARE(readDocument(displaced, 100).value(), "after");
        QVERIFY(QDir(temp.path()).entryList({".videre-*"}, QDir::Files | QDir::Hidden).isEmpty());
    }

    void cueFrames() {
        const auto cue = create("Set.cue", "TITLE \"Concert\"\n"
                                           "PERFORMER \"Band\"\n"
                                           "FILE \"Folder #1\\Disc one.flac\" WAVE\n"
                                           "  TRACK 01 AUDIO\n"
                                           "    TITLE \"First\"\n"
                                           "    INDEX 01 00:00:01\n"
                                           "  TRACK 02 AUDIO\n"
                                           "    TITLE \"Second\"\n"
                                           "    PERFORMER \"Guest\"\n"
                                           "    INDEX 00 00:01:60\n"
                                           "    INDEX 01 00:01:74\n");
        auto numbered = tracks;
        numbered[1].trackTotal = 9;
        const auto result = readCollections({cue}, numbered);
        QCOMPARE(result.cues.size(), 2);
        const Track &first = result.cues.first();
        QCOMPARE(first.title, "First");
        QCOMPARE(first.trackNumber, 1);
        QCOMPARE(first.trackTotal, 0);
        QCOMPARE(first.album, "Concert");
        QCOMPARE(first.artist, "Band");
        QCOMPARE(first.cueStartUs, 13333);
        QCOMPARE(first.cueEndUs, 1986666);
        QCOMPARE(first.durationMs, 1973);
        QCOMPARE(first.revision, tracks[1].revision);
        QCOMPARE(first.cueRevision, fileRevision(cue));
        QCOMPARE(result.cues.last().artist, "Guest");
        QCOMPARE(result.cues.last().durationMs, 123513);
        QVERIFY(!exportPlaylist(result.cues, temp.filePath("invalid.m3u8")));
    }

    void invalidCue() {
        const QByteArray start = "FILE \"#Side.flac\" FLAC\nTRACK 01 AUDIO\nINDEX 01 00:00:01\n";
        for (const auto &tail : QList<QByteArray>{"TRACK 02 AUDIO\nINDEX 01 00:00:00", "INDEX 01 00:00:02",
                                                  "TRACK 02 AUDIO\nINDEX 01 00:00:75", "TRACK 02 AUDIO\n",
                                                  "FILE \"#Side.flac\" WAVE"}) {
            auto path = create("broken.cue", start + tail);
            QVERIFY(readCollections({path}, tracks).cues.isEmpty());
        }
        const auto traversal = create("Folder #1/outside.cue",
                                      "FILE \"../#Side.flac\" WAVE\nTRACK 1 AUDIO\nINDEX 01 00:00:00\n");
        QVERIFY(readCollections({traversal}, tracks).cues.isEmpty());
    }
};

QTEST_GUILESS_MAIN(CollectionsTest)
#include "CollectionsTest.moc"
