#include "core/store.h"
#include "extras/transfer/portable.h"
#include "extras/transfer/takeout.h"

#include <archive.h>
#include <archive_entry.h>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QTemporaryDir>
#include <QTest>
#include <QtEndian>
#include <memory>

using namespace videre;
using namespace videre::transfer;

namespace {
using Files = QList<QPair<QByteArray, QByteArray>>;
const QByteArray libraryPath = "Takeout/YouTube and YouTube Music/music-library-songs.csv";
const QByteArray playlistFolder = "Takeout/YouTube and YouTube Music/playlists/";
const QByteArray library = "Video ID,Song Title,Artist Names,Album Title,Artwork URL,Account\n"
                           "abcdefghijk,Café,Artist,Album,https://example.test/image,Private\n"
                           "zyxwvutsrqp,Other,別の歌手,Record,,\n";
const QByteArray liked = "Video ID,Time Added\r\nzyxwvutsrqp,2025-11-01\r\nabcdefghijk,2025-10-01\r\n";
constexpr int mib = 1024 * 1024;

QByteArray zip(const Files &files, bool compress = true) {
    using Writer = std::unique_ptr<archive, decltype(&archive_write_free)>;
    Writer writer(archive_write_new(), archive_write_free);
    QByteArray data(mib, Qt::Uninitialized);
    size_t size = 0;
    auto check = [&](bool success) {
        if (!success)
            qFatal("Could not create synthetic ZIP: %s", archive_error_string(writer.get()));
    };
    check(archive_write_set_format_zip(writer.get()) == ARCHIVE_OK);
    check(archive_write_set_bytes_in_last_block(writer.get(), 1) == ARCHIVE_OK);
    if (compress)
        check(archive_write_zip_set_compression_deflate(writer.get()) == ARCHIVE_OK);
    else
        check(archive_write_zip_set_compression_store(writer.get()) == ARCHIVE_OK);
    check(archive_write_open_memory(writer.get(), data.data(), data.size(), &size) == ARCHIVE_OK);
    for (const auto &[name, contents] : files) {
        using Entry = std::unique_ptr<archive_entry, decltype(&archive_entry_free)>;
        Entry entry(archive_entry_new(), archive_entry_free);
        archive_entry_set_pathname_utf8(entry.get(), name.constData());
        archive_entry_set_filetype(entry.get(), AE_IFREG);
        archive_entry_set_perm(entry.get(), 0600);
        archive_entry_set_size(entry.get(), contents.size());
        check(archive_write_header(writer.get(), entry.get()) == ARCHIVE_OK);
        check(archive_write_data(writer.get(), contents.constData(), contents.size()) == contents.size());
        check(archive_write_finish_entry(writer.get()) == ARCHIVE_OK);
    }
    check(archive_write_close(writer.get()) == ARCHIVE_OK);
    data.truncate(size);
    return data;
}

QByteArray entries(int count, int labelSize = 5) {
    QByteArray result("Video ID,Song Title,Artist Name\n");
    const QByteArray name(labelSize, 'x');
    for (int i = 0; i < count; ++i)
        result += QByteArray::number(i).rightJustified(11, '0') + ',' + name + ",Artist\n";
    return result;
}
}

class TakeoutTest : public QObject {
    Q_OBJECT

    QTemporaryDir dir;

    Takeout read(const QByteArray &data, const QString &name = "export.zip") {
        QFile file(dir.filePath(name));
        if (!file.open(QIODevice::WriteOnly) || file.write(data) != data.size())
            qFatal("Could not write synthetic input");
        file.close();
        return readTakeout(file.fileName());
    }

private slots:
    void initTestCase() { QVERIFY(dir.isValid()); }

    void utf8AndDialect() {
        for (const char delimiter : {',', ';', '\t'}) {
            QByteArray data("\xef\xbb\xbfVideo_ID|Song Title|ARTIST-NAMES|album title\r\n"
                            "abcdefghijk|\"Café, \"\"水\"\"\n🌍\"|\"أغنية; \t آهنگ\"|\"Uno, dos\"\r\n");
            data.replace('|', delimiter);
            const auto result = read(data, "Été-videos.CSV");
            QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
            QCOMPARE(result.collections.size(), 1);
            const auto &collection = result.collections.first();
            QCOMPARE(collection.name, "Été");
            QCOMPARE(collection.kind, CollectionKind::Playlist);
            QVERIFY(!collection.missingLabels);
            QCOMPARE(collection.songs.size(), 1);
            const auto &song = collection.songs.first();
            QCOMPARE(song.title, "Café, \"水\" 🌍");
            QCOMPARE(song.artist, "أغنية;   آهنگ");
            QCOMPARE(song.album, "Uno, dos");
        }
    }

    void identifiersAndDuplicates() {
        QByteArray data("Video ID,Song URL,Song Title,Artist Name,Album Title\n"
                        ",https://music.youtube.com/watch?v=abcdefghijk,First,,\n"
                        "zyxwvutsrqp,https://www.youtube.com/watch?v=zyxwvutsrqp&list=LM,Next,,\n"
                        "abcdefghijk,,Ignored,Artist,Record\n"
                        "abcdefghijk,https://m.youtube.com/watch?v=zyxwvutsrqp,Conflict,,\n");
        const QList<QByteArray> unsupported{"short",
                                            "file:///music",
                                            "https://youtube.com.example.test/watch?v=abcdefghijk",
                                            "https://example@youtube.com/watch?v=abcdefghijk",
                                            "http://youtube.com/watch?v=abcdefghijk",
                                            "https://youtube.com:444/watch?v=abcdefghijk",
                                            "https://youtube.com/watch?v=abcdefghijk&v=zyxwvutsrqp",
                                            "https://youtube.com/watch?v=%FF",
                                            "https://youtube.com/watch?v=abcdefghijk#fragment",
                                            "https://youtube.com/watch/../watch?v=abcdefghijk",
                                            "https://youtube.com/embed/abcdefghijk"};
        for (const auto &url : unsupported)
            data += ',' + url + ",Rejected,,\n";
        const auto result = read(data, "songs.csv");
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        const auto &list = result.collections.first();
        QCOMPARE(list.songs.size(), 2);
        QCOMPARE(list.skipped, unsupported.size() + 1);
        QCOMPARE(list.duplicates, 1);
        QCOMPARE(list.songs.first().id, "abcdefghijk");
        QCOMPARE(list.songs.first().title, "First");
        QCOMPARE(list.songs.first().artist, "Artist");
        QCOMPARE(list.songs.first().album, "Record");
        QCOMPARE(list.songs.last().id, "zyxwvutsrqp");
        QVERIFY(list.missingLabels);
    }

    void retainedMetadata() {
        const auto data = QByteArray("Video ID,Song Title,Artist Names\nabcdefghijk,") +
                          QByteArray("🌎").repeated(1030) + ',' + QByteArray(1030, 'a');
        const auto result = read(data, "Music-library-songs.csv");
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        const auto &song = result.collections.first().songs.first();
        QCOMPARE(song.title, QString::fromUtf8("🌎").repeated(1024));
        QCOMPARE(song.artist, QString(1024, 'a'));
    }

    void playlistMetadata() {
        const auto data =
            QByteArray("Playlist ID,Title,Description\r\nPLabc,\"Friday, night\",ignored\r\n\r\n"
                       "Video ID\r\nabcdefghijk\r\ninvalid\r\nzyxwvutsrqp");
        const auto result = read(data, "My liked music.csv");
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        const auto &collection = result.collections.first();
        QCOMPARE(collection.name, "Friday, night");
        QCOMPARE(collection.kind, CollectionKind::Playlist);
        QCOMPARE(collection.songs.size(), 2);
        QCOMPARE(collection.songs.first().title, "abcdefghijk");
        QCOMPARE(collection.skipped, 1);
        QVERIFY(collection.missingLabels);
    }

    void archiveScopeAndLabels() {
        for (const bool compress : {false, true}) {
            const auto data =
                zip({{"outside/Liked Music.csv", library},
                     {playlistFolder + "Liked Music-videos.csv", liked},
                     {"Takeout/YouTube/uploads.csv", library},
                     {playlistFolder + "L’été-videos.csv", "Video ID,Song Title\nabcdefghijk,Custom\n"},
                     {playlistFolder + "Liked Videos.csv", liked},
                     {playlistFolder + "Disliked Music.csv", liked},
                     {libraryPath, library}},
                    compress);
            const auto result = read(data, "download.CSV");
            QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
            QCOMPARE(result.collections.size(), 5);
            const auto &favorite = result.collections.first();
            QCOMPARE(favorite.kind, CollectionKind::LikedMusic);
            QCOMPARE(favorite.songs.size(), 2);
            QCOMPARE(favorite.songs.first().title, "Other");
            QCOMPARE(favorite.songs.first().artist, "別の歌手");
            QCOMPARE(favorite.songs.last().album, "Album");
            QVERIFY(!favorite.missingLabels);
            QCOMPARE(result.collections.at(1).name, "L’été");
            QCOMPARE(result.collections.at(1).songs.first().title, "Custom");
            QCOMPARE(result.collections.at(1).songs.first().artist, "Artist");
            QCOMPARE(result.collections.at(2).kind, CollectionKind::LikedVideos);
            QCOMPARE(result.collections.at(3).kind, CollectionKind::Playlist);
            QCOMPARE(result.collections.at(4).kind, CollectionKind::MusicLibrary);
        }
    }

    void distinguishCollections() {
        const auto result = read(zip({{"a/Party.csv", liked},
                                      {"b/party.csv", library},
                                      {"c/Party (1).csv", liked},
                                      {"videos.csv", "Video ID,Title\nabcdefghijk,Upload\n"}}));
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.collections.size(), 3);
        QCOMPARE(result.collections.first().name, "Party (2)");
        QCOMPARE(result.collections.at(1).name, "party (3)");
        QCOMPARE(result.collections.last().name, "Party (1)");
        QCOMPARE(result.collections.first().songs.first().id, "zyxwvutsrqp");
        QCOMPARE(result.collections.at(1).songs.first().id, "abcdefghijk");
    }

    void malformedCsv() {
        const QList<QByteArray> invalid{"Channel ID,Channel Title\nUCexample,Unrelated",
                                        "Video ID,Title\nabcdefghijk,Upload",
                                        "Song URL,Song Title,Title\nabcdefghijk,Song,Different",
                                        "Song URL,Song URL\n",
                                        "Song URL,Song Title\nabcdefghijk,\"Unfinished",
                                        "Song URL,Song Title\nabcdefghijk,\"Test\"junk",
                                        "Song URL,Song Title\nabcdefghijk,Te\"st",
                                        "Song URL,Song Title\nabcdefghijk,\xff",
                                        "Song URL,Song Title\nabcdefghijk," + QByteArray(65537, 'a'),
                                        "Song URL,Song Title\n" + QByteArray(128, ','),
                                        "Song URL,Song Title\n" + QByteArray(100000, '\n')};
        for (const auto &data : invalid) {
            const auto result = read(data, "unknown.csv");
            QVERIFY2(!result.error.isEmpty(), data.left(40).constData());
            QVERIFY(result.collections.isEmpty());
        }
        QVERIFY(!read(library, "unknown.txt").error.isEmpty());
        QVERIFY(!read(zip({{"songs.csv", library}, {"more.csv", invalid.at(4)}})).error.isEmpty());
    }

    void archiveBounds() {
        for (const auto &fileName : {"large.zip", "large.csv"}) {
            QFile file(dir.filePath(fileName));
            QVERIFY(file.open(QIODevice::WriteOnly));
            QVERIFY(file.resize((fileName == QByteArray("large.zip") ? 64 : 10) * mib + 1));
            file.close();
            const auto result = readTakeout(file.fileName());
            QVERIFY2(result.error.contains("MiB"), qPrintable(result.error));
        }
        const QByteArray large(9 * mib, 'x');
        QVERIFY(read(zip({{"one.csv", large}, {"two.csv", large}})).error.contains("MiB"));
        QVERIFY(read(zip({{"one.csv", QByteArray(10 * mib + 1, 'x')}})).error.contains("MiB"));
        Files many;
        for (int i = 0; i < 257; ++i)
            many.append({QByteArray::number(i) + ".csv", library});
        QVERIFY(read(zip(many)).error.contains("256"));
        const auto data = zip({{"file.csv", library}});
        const auto end = data.lastIndexOf("PK\x05\x06");
        QVERIFY(end > 20);
        for (int field : {4, 8, 10, 12, 16, 20}) {
            auto broken = data;
            qToLittleEndian<quint16>(0xffff, broken.data() + end + field);
            QVERIFY(!read(broken).error.isEmpty());
        }
        auto count = data;
        qToLittleEndian<quint16>(4097, count.data() + end + 8);
        qToLittleEndian<quint16>(4097, count.data() + end + 10);
        QVERIFY(read(count).error.contains("4,096"));
        auto zip64 = data;
        qToLittleEndian<quint32>(0x07064b50, zip64.data() + end - 20);
        QVERIFY(!read(zip64).error.isEmpty());
    }

    void archivePathsAndIntegrity() {
        const QList<QByteArray> invalid{
            "../file.csv", "ok/../file.csv", "/file.csv",      "./file.csv",
            "a\\b.csv",    "C:/file.csv",    "line\nfile.csv", QByteArray(1021, 'a') + ".csv"};
        for (const auto &path : invalid)
            QVERIFY2(!read(zip({{path, library}})).error.isEmpty(), path.constData());
        QVERIFY(!read(zip({{"a.csv", library}, {"a.csv", liked}})).error.isEmpty());
        const auto data = zip({{"file.csv", library}}, false);
        const auto central = data.indexOf("PK\x01\x02");
        const auto text = data.indexOf("Artist,Album");
        QVERIFY(central > text && text > 0);
        for (const qsizetype at :
             QList<qsizetype>{6, 30, text, central + 8, central + 16, central + 24, central + 46}) {
            auto changed = data;
            changed[at] = char(changed.at(at) ^ 1);
            QVERIFY2(!read(changed).error.isEmpty(), qPrintable(QString::number(at)));
        }
        auto method = data;
        qToLittleEndian<quint16>(12, method.data() + 8);
        qToLittleEndian<quint16>(12, method.data() + central + 10);
        QVERIFY(!read(method).error.isEmpty());
        QVERIFY(!read(data.chopped(10)).error.isEmpty());
    }

    void collectionLimits() {
        const auto count = read(entries(10001), "songs.csv");
        QVERIFY2(count.error.contains("10,000"), qPrintable(count.error));
        const auto bytes = read(entries(5000, 1024), "songs.csv");
        QVERIFY2(bytes.error.contains("5 MiB"), qPrintable(bytes.error));
    }

    void storeAndAndroidRoundTrip() {
        auto result = read(zip({{playlistFolder + "Liked Music.csv", liked}, {libraryPath, library}}));
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QTemporaryDir db;
        QVERIFY(db.isValid());
        QString error;
        {
            Store store(db.path());
            const auto favorites = takeoutProfile(result.collections.first(), {});
            const auto playlist = takeoutProfile(result.collections.first(), "Road");
            for (int n = 0; n < 2; ++n) {
                QVERIFY2(store.importProfile(favorites, false, &error), qPrintable(error));
                QVERIFY2(store.importProfile(playlist, false, &error), qPrintable(error));
            }
            QCOMPARE(store.count("playlists"), 1);
            QCOMPARE(store.count("playlist:Road"), 2);
            QCOMPARE(store.count("favorites"), 2);
        }
        Store store(db.path());
        const auto saved = store.items("favorites");
        QCOMPARE(saved.size(), 2);
        QCOMPARE(saved.first().id, "zyxwvutsrqp");
        QCOMPARE(saved.first().author, "別の歌手");
        QCOMPARE(saved.last().title, "Café");
        QCOMPARE(saved.last().kind, Kind::Song);
        QVERIFY(saved.first().thumbnail.isEmpty() && saved.first().url.isEmpty());
        QStringList skipped;
        const auto data = encode(store.exportProfile(), Format::Android, error, skipped);
        QVERIFY2(error.isEmpty(), qPrintable(error));
        QVERIFY(skipped.isEmpty());
        QVERIFY(!data.contains("example.test") && !data.contains("Private"));
        const auto decoded = decode(data);
        QVERIFY2(decoded.error.isEmpty(), qPrintable(decoded.error));
        QVERIFY(store.switchProfile(store.addProfile("Restored")));
        QVERIFY2(store.importProfile(decoded.profile, true, &error), qPrintable(error));
        QCOMPARE(store.items("favorites").first().title, "Other");
        QCOMPARE(store.items("playlist:Road").last().id, "abcdefghijk");
    }

    void largeLibrary() {
        const auto data = zip({{libraryPath, entries(10000)}});
        const auto result = read(data);
        QVERIFY2(result.error.isEmpty(), qPrintable(result.error));
        QCOMPARE(result.collections.first().songs.size(), 10000);
        QTemporaryDir db;
        Store store(db.path());
        QString error;
        const auto profile = takeoutProfile(result.collections.first(), {});
        QVERIFY2(store.importProfile(profile, false, &error), qPrintable(error));
        QCOMPARE(store.count("favorites"), 10000);
        QCOMPARE(store.items("favorites", 1, 9999).first().id, "00000009999");
    }
};

QTEST_GUILESS_MAIN(TakeoutTest)
#include "takeout_test.moc"
