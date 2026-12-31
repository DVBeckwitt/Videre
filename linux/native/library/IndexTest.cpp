#include "LibraryIndex.h"
#include "MusicMetadata.h"

#include <QDataStream>
#include <QImage>
#include <QScopeGuard>
#include <QSignalSpy>
#include <QSqlDatabase>
#include <QSqlQuery>
#include <QTemporaryDir>
#include <QTest>
#include <QThreadPool>
#include <unistd.h>
#include <utility>

using namespace videre::library;

namespace {

void writeBytes(const QString &path, const QByteArray &bytes)
{
    QFile output(path);
    QVERIFY2(output.open(QIODevice::WriteOnly), qPrintable(output.errorString()));
    QCOMPARE(output.write(bytes), bytes.size());
}

void writeWave(const QString &path, int seconds = 1, const QByteArray &position = {})
{
    constexpr int bytesPerSecond = 8000 * 2;
    const quint32 length = seconds * bytesPerSecond;
    QByteArray data;
    QDataStream stream(&data, QIODevice::WriteOnly);
    stream.setByteOrder(QDataStream::LittleEndian);
    QByteArray tags;
    if (!position.isEmpty()) {
        QDataStream info(&tags, QIODevice::WriteOnly);
        info.setByteOrder(QDataStream::LittleEndian);
        info.writeRawData("INFOIPRT", 8);
        info << quint32(position.size() + 1);
        info.writeRawData(position.constData(), position.size());
        info << quint8(0);
        if (tags.size() % 2)
            info << quint8(0);
    }
    stream.writeRawData("RIFF", 4);
    stream << quint32(36 + length + (tags.isEmpty() ? 0 : 8 + tags.size()));
    stream.writeRawData("WAVEfmt ", 8);
    stream << quint32(16) << quint16(1) << quint16(1) << quint32(8000) << quint32(bytesPerSecond)
           << quint16(2) << quint16(16);
    if (!tags.isEmpty()) {
        stream.writeRawData("LIST", 4);
        stream << quint32(tags.size());
        stream.writeRawData(tags.constData(), tags.size());
    }
    stream.writeRawData("data", 4);
    stream << length;
    writeBytes(path, data + QByteArray(length, '\0'));
}

class IndexTest : public QObject {
    Q_OBJECT

private slots:
    void restartAndInvalidate()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("Música #1");
        const auto album = folder + "/Album";
        QVERIFY(QDir().mkpath(album));
        const auto first = album + "/Café #1.WAV";
        const auto second = album + "/Song 2.wav";
        writeWave(first);
        writeWave(second, 2);
        writeBytes(album + "/set.CUE", "FILE \"Song 2.wav\" WAVE\n");
        writeBytes(album + "/list.m3u8", "Song 2.wav\n");
        writeBytes(album + "/notes.txt", "Album");
        const auto profile = dir.filePath("profile");
        Tracks before;
        {
            LibraryIndex index(profile);
            QSignalSpy errors(&index, &LibraryIndex::error);
            QSignalSpy changes(&index, &LibraryIndex::changed);
            QSignalSpy status(&index, &LibraryIndex::scanningChanged);
            QVERIFY(!index.automaticScan());
            index.addFolder(folder);
            QTRY_VERIFY(!index.scanning());
            QCOMPARE(errors.size(), 0);
            QCOMPARE(changes.size(), 1);
            QCOMPARE(status.size(), 2);
            QCOMPARE(index.folders(), QStringList{folder});
            QCOMPARE(index.collectionFiles(), QStringList({album + "/list.m3u8", album + "/set.CUE"}));
            QCOMPARE(index.tracks().size(), 2);
            QCOMPARE(index.tracks().front().path, first);
            QCOMPARE(index.tracks().back().durationMs, 2000);
            QCOMPARE(index.report().inspected, 2);
            QCOMPARE(index.report().reused, 0);
            QCOMPARE(index.report().skipped, 1);
            before = index.tracks();
        }
        LibraryIndex index(profile);
        QCOMPARE(index.folders(), QStringList{folder});
        QTRY_COMPARE(index.tracks().size(), 2);
        QVERIFY(index.tracks() == before);
        QCOMPARE(index.report().inspected, 0);
        QCOMPARE(index.report().reused, 2);
        writeWave(second, 3);
        index.refresh();
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.report().reused, 1);
        QCOMPARE(index.report().inspected, 1);
        QCOMPARE(index.tracks().back().durationMs, 3000);
        index.refresh(true);
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.report().inspected, 2);
        QCOMPARE(index.report().reused, 0);
        QVERIFY(QFile::remove(first));
        index.refresh();
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.tracks().size(), 1);
        QCOMPARE(index.tracks().front().path, second);
        index.removeFolder(folder);
        QVERIFY(index.folders().isEmpty());
        QVERIFY(index.tracks().isEmpty());
        QVERIFY(index.collectionFiles().isEmpty());
        QVERIFY(QFile::exists(second));
        LibraryIndex fresh(profile);
        QVERIFY(fresh.folders().isEmpty());
        fresh.addFolder(folder);
        QTRY_VERIFY(!fresh.scanning());
        QCOMPARE(fresh.report().inspected, 1);
    }

    void removingFolderReclaimsIndexPages()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        const auto profile = dir.filePath("profile");
        const auto database = profile + "/music-index.sqlite3";
        QVERIFY(QDir().mkpath(folder));
        const auto first = folder + "/000.wav";
        writeWave(first);
        constexpr int count = 128;
        for (int number = 1; number < count; ++number) {
            const auto other = folder + QString("/Song %1 – Café 夜.wav").arg(number);
            QVERIFY(QFile::copy(first, other));
        }
        {
            LibraryIndex index(profile);
            index.addFolder(folder);
            QTRY_COMPARE(index.tracks().size(), count);
        }
        const auto before = QFileInfo(database).size();
        QVERIFY(before > 0);
        {
            LibraryIndex index(profile);
            QTRY_COMPARE(index.report().reused, count);
            index.removeFolder(folder);
            QVERIFY(index.tracks().isEmpty());
            QVERIFY(QFileInfo(database).size() + QFileInfo(database + "-wal").size() < before);
        }
        const auto after = QFileInfo(database).size();
        QVERIFY(after > 0 && after < before);
        QCOMPARE(QDir(folder).entryList(QDir::Files).size(), count);
    }

    void reclaimsPreviouslyEmptiedLegacyIndexOnRestart()
    {
        QTemporaryDir profile;
        QVERIFY(profile.isValid());
        const auto cache = profile.filePath("music-index.sqlite3");
        {
            LibraryIndex index(profile.path());
            index.setAutomaticScan(true);
        }
        const auto cleanup = qScopeGuard([&] { QSqlDatabase::removeDatabase(cache); });
        auto connection = QSqlDatabase::addDatabase("QSQLITE", cache);
        connection.setDatabaseName(cache);
        QVERIFY(connection.open());
        {
            QSqlQuery statement(connection);
            QVERIFY(statement.exec("PRAGMA auto_vacuum=NONE"));
            QVERIFY(statement.exec("VACUUM"));
            QVERIFY(statement.exec("CREATE TABLE removed AS SELECT zeroblob(65536) AS metadata"));
            QVERIFY(statement.exec("DROP TABLE removed"));
            QVERIFY(statement.exec("PRAGMA freelist_count"));
            QVERIFY(statement.next());
            QVERIFY(statement.value(0).toInt() > 0);
        }
        connection.close();
        const auto before = QFileInfo(cache).size();
        {
            LibraryIndex index(profile.path());
            QVERIFY(index.folders().isEmpty());
            QVERIFY(index.automaticScan());
            QVERIFY(!index.scanning());
            QVERIFY(QFileInfo(cache).size() + QFileInfo(cache + "-wal").size() < before);
        }
        QVERIFY(connection.open());
        QSqlQuery check(connection);
        QVERIFY(check.exec("PRAGMA auto_vacuum"));
        QVERIFY(check.next());
        QCOMPARE(check.value(0).toInt(), 1);
        QVERIFY(check.exec("PRAGMA freelist_count"));
        QVERIFY(check.next());
        QCOMPARE(check.value(0).toInt(), 0);
    }

    void refreshLegacyPositionsOnce_data()
    {
        QTest::addColumn<quint8>("version");
        QTest::newRow("UTF16") << quint8(2);
        QTest::newRow("UTF8") << quint8(3);
    }

    void refreshLegacyPositionsOnce()
    {
        QFETCH(quint8, version);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        const auto profile = dir.filePath("profile");
        const auto cache = profile + "/music-index.sqlite3";
        QVERIFY(QDir().mkpath(folder));
        const auto mp3 = folder + "/01.MP3";
        const auto wave = folder + "/02.wav";
        const auto flac = folder + "/03.flac";
        const auto numberedWave = folder + "/04.wav";
        const auto blankMp3 = folder + "/05.mp3";
        writeWave(wave);
        writeWave(numberedWave, 1, "7/12");
        const auto header =
            QByteArray::fromHex("664c6143000000220190019000001000001001f402f0000001906ad00f47d8ad4f12005b22b2caa48f78");
        const auto frame = QByteArray::fromHex("fff8741800018f43000000000000f154");
        QByteArray tags;
        QDataStream out(&tags, QIODevice::WriteOnly);
        out.setByteOrder(QDataStream::LittleEndian);
        out << QByteArray("fixture") << quint32(2) << QByteArray("TRACKNUMBER=7/12") << QByteArray("DISCNUMBER=2/3");
        QVERIFY(tags.size() < 256);
        writeBytes(flac, header + QByteArray::fromHex("840000") + char(tags.size()) + tags + frame);
        writeBytes(mp3, (QByteArray::fromHex("fffb9000") + QByteArray(413, '\0')).repeated(40));
        QVERIFY(QFile::copy(mp3, blankMp3));
        const auto original = readMetadata(mp3);
        QVERIFY(original);
        auto changed = *original;
        changed.root = folder;
        changed.trackNumber = 7;
        changed.trackTotal = 12;
        changed.discNumber = 2;
        changed.discTotal = 3;
        QString error;
        QVERIFY2(writeTags(*original, changed, &error), qPrintable(error));
        Tracks originals;
        {
            LibraryIndex index(profile);
            index.addFolder(folder);
            QTRY_COMPARE(index.tracks().size(), 5);
            originals = index.tracks();
        }
        QCOMPARE(originals.at(3).trackNumber, 7);
        QCOMPARE(originals.at(3).trackTotal, 12);
        const auto cleanup = qScopeGuard([&] { QSqlDatabase::removeDatabase(cache); });
        auto connection = QSqlDatabase::addDatabase("QSQLITE", cache);
        connection.setDatabaseName(cache);
        QVERIFY(connection.open());
        {
            QSqlQuery statement(connection);
            QVERIFY(statement.exec("SELECT count(*) FROM tracks WHERE substr(metadata, 1, 1) = x'04'"));
            QVERIFY(statement.next());
            QCOMPARE(statement.value(0).toInt(), 5);
            statement.finish();
            QVERIFY(statement.prepare("UPDATE tracks SET metadata=? WHERE path=?"));
            for (const auto &track : std::as_const(originals)) {
                QByteArray metadata;
                QDataStream old(&metadata, QIODevice::WriteOnly);
                old.setVersion(QDataStream::Qt_6_0);
                old << version;
                for (const auto &field : {track.title, track.artist, track.album, track.albumArtist, track.genre,
                                          track.date, track.titleSort, track.artistSort, track.albumSort,
                                          track.albumArtistSort, track.releaseType, track.codec}) {
                    if (version == 2)
                        old << field;
                    else
                        old << field.toUtf8();
                }
                old << track.trackNumber << track.discNumber << track.sampleRateHz << track.bitrateBps
                    << track.channels << track.durationMs << track.embeddedArt << track.isExplicit
                    << false << false << false << false;
                statement.bindValue(0, metadata);
                statement.bindValue(1, track.path);
                QVERIFY(statement.exec());
                QCOMPARE(statement.numRowsAffected(), 1);
            }
        }
        connection.close();
        for (int pass = 0; pass < 2; ++pass) {
            LibraryIndex index(profile);
            QTRY_COMPARE(index.tracks().size(), 5);
            QCOMPARE(index.report().reused, pass == 0 ? 1 : 5);
            QCOMPARE(index.report().inspected, pass == 0 ? 4 : 0);
            QVERIFY(index.tracks() == originals);
            const auto &track = index.tracks().first();
            QCOMPARE(track.path, mp3);
            QCOMPARE(track.trackNumber, 7);
            QCOMPARE(track.trackTotal, 12);
            QCOMPARE(track.discNumber, 2);
            QCOMPARE(track.discTotal, 3);
            QCOMPARE(index.tracks().at(1).title, "02");
            const auto &lossless = index.tracks().at(2);
            QCOMPARE(lossless.path, flac);
            QCOMPARE(lossless.trackNumber, 7);
            QCOMPARE(lossless.trackTotal, 12);
            QCOMPARE(lossless.discNumber, 2);
            QCOMPARE(lossless.discTotal, 3);
        }
    }

    void readsEarlierCacheAlongsideNewAndDamagedRows()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        const auto profile = dir.filePath("profile");
        const auto cache = profile + "/music-index.sqlite3";
        QVERIFY(QDir().mkpath(folder));
        const auto legacy = folder + "/01.wav";
        const auto damaged = folder + "/02.wav";
        const auto advisory = folder + "/03.M4A";
        const auto current = folder + "/04 Café 夜.wav";
        for (const auto &path : {legacy, damaged, advisory, current})
            writeWave(path);
        {
            LibraryIndex index(profile);
            index.addFolder(folder);
            QTRY_COMPARE(index.tracks().size(), 4);
        }
        const auto cleanup = qScopeGuard([&] { QSqlDatabase::removeDatabase(cache); });
        auto connection = QSqlDatabase::addDatabase("QSQLITE", cache);
        connection.setDatabaseName(cache);
        QVERIFY(connection.open());
        {
            QSqlQuery statement(connection);
            QVERIFY(statement.exec("PRAGMA auto_vacuum=NONE"));
            QVERIFY(statement.exec("VACUUM"));
            QVERIFY(statement.exec("PRAGMA auto_vacuum"));
            QVERIFY(statement.next());
            QCOMPARE(statement.value(0).toInt(), 0);
            statement.finish();
            QByteArray row;
            QDataStream stream(&row, QIODevice::WriteOnly);
            stream.setVersion(QDataStream::Qt_6_0);
            stream << quint8(2) << QString("Café 夜") << QString("Ensemble") << QString("Album") << QString("Group")
                   << QString("Genre") << QString("2025") << QString("Sort") << QString("Artist order")
                   << QString("Album order") << QString("Group order") << QString("album") << QString("pcm_s16le")
                   << 0 << 0 << 8000 << 128000 << 1 << qint64(1000) << false << true
                   << true << -1.75 << false << true << 0.875 << false;
            QVERIFY(statement.prepare("UPDATE tracks SET metadata=? WHERE path=?"));
            for (const auto &path : {legacy, damaged, advisory}) {
                statement.bindValue(0, path == damaged ? QByteArray::fromHex("0300000001ff") : row);
                statement.bindValue(1, path);
                QVERIFY(statement.exec());
                QCOMPARE(statement.numRowsAffected(), 1);
            }
        }
        connection.close();
        {
            LibraryIndex index(profile);
            QTRY_COMPARE(index.tracks().size(), 4);
            QCOMPARE(index.report().reused, 2);
            QCOMPARE(index.report().inspected, 2);
            const auto &row = index.tracks().first();
            QCOMPARE(row.title, "Café 夜");
            QCOMPARE(row.albumArtistSort, "Group order");
            QVERIFY(row.isExplicit);
            QCOMPARE(row.trackNumber, 0);
            QCOMPARE(row.discNumber, 0);
            QCOMPARE(row.trackTotal, 0);
            QCOMPARE(row.discTotal, 0);
            QVERIFY(row.trackGainDb && *row.trackGainDb == -1.75);
            QVERIFY(row.trackPeak && *row.trackPeak == 0.875);
            QVERIFY(!row.albumGainDb && !row.albumPeak);
            QCOMPARE(index.tracks().at(1).title, "02");
            QCOMPARE(index.tracks().at(2).title, "03");
            QCOMPARE(index.tracks().at(3).title, "04 Café 夜");
        }
        {
            LibraryIndex index(profile);
            QTRY_COMPARE(index.report().reused, 4);
            index.setPrivateDirectory(folder);
            QVERIFY(index.folders().isEmpty());
            QVERIFY(index.tracks().isEmpty());
        }
        QVERIFY(connection.open());
        QSqlQuery mode(connection);
        QVERIFY(mode.exec("PRAGMA auto_vacuum"));
        QVERIFY(mode.next());
        QCOMPARE(mode.value(0).toInt(), 1);
        QVERIFY(mode.exec("SELECT count(*) FROM tracks"));
        QVERIFY(mode.next());
        QCOMPARE(mode.value(0).toInt(), 0);
        QVERIFY(QFile::exists(legacy));
    }

    void explicitFlagSurvivesRestart()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        QVERIFY(QDir().mkpath(folder));
        const QByteArray label = QByteArray(1, '\3') + "ITUNESADVISORY" + '\0' + '1';
        const auto frame = "TXXX" + QByteArray(3, '\0') + char(label.size()) + QByteArray(2, '\0') + label;
        const auto tag = QByteArray("ID3") + char(4) + QByteArray(5, '\0') + char(frame.size()) + frame;
        const auto silentMpegFrame = QByteArray::fromHex("fffb9000") + QByteArray(413, '\0');
        writeBytes(folder + "/explicit.mp3", tag + silentMpegFrame.repeated(40));
        const auto profile = dir.filePath("profile");
        {
            LibraryIndex index(profile);
            index.addFolder(folder);
            QTRY_VERIFY(!index.scanning());
            QCOMPARE(index.tracks().size(), 1);
            QVERIFY(index.tracks().front().isExplicit);
        }
        LibraryIndex reopened(profile);
        QTRY_COMPARE(reopened.tracks().size(), 1);
        QCOMPARE(reopened.report().reused, 1);
        QVERIFY(reopened.tracks().front().isExplicit);
    }

    void revisionsRequireCanonicalPaths()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        QVERIFY(QDir().mkpath(folder));
        const auto file = folder + "/track.wav";
        writeWave(file);
        QVERIFY(fileRevision(file));
        QVERIFY(!fileRevision("track.wav"));
        QVERIFY(!fileRevision("/" + file));
        QVERIFY(!fileRevision(folder + "//track.wav"));
        QVERIFY(!fileRevision(folder + "/./track.wav"));
        QVERIFY(!fileRevision(folder + "/../music/track.wav"));
        QVERIFY(!fileRevision(file + "/"));
        QVERIFY(!fileRevision(file + QChar::Null + "other"));
        const auto pipe = folder + "/pipe.wav";
        QCOMPARE(::mkfifo(QFile::encodeName(pipe).constData(), 0600), 0);
        QVERIFY(!fileRevision(pipe, true));
    }

    void privateProfilesAreExcludedEvenWhenParentIsIndexed()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto parent = dir.filePath("music");
        const auto storage = parent + "/app";
        const auto hidden = storage + "/other-profile/downloads";
        const auto visible = parent + "/app-archive";
        const auto database = storage + "/library";
        QVERIFY(QDir().mkpath(hidden));
        QVERIFY(QDir().mkpath(visible));
        writeWave(hidden + "/private.wav");
        writeWave(visible + "/public.wav");
        writeBytes(hidden + "/private.m3u", "private.wav\n");
        {
            LibraryIndex previous(database);
            previous.addFolder(hidden);
            previous.addFolder(parent);
            QTRY_VERIFY(!previous.scanning());
            QCOMPARE(previous.tracks().size(), 2);
        }
        LibraryIndex index(database);
        index.setPrivateDirectory(storage);
        QVERIFY(index.isPrivatePath(storage));
        QVERIFY(index.isPrivatePath(hidden + "/private.wav"));
        QVERIFY(!index.isPrivatePath(visible + "/public.wav"));
        QVERIFY(!index.isPrivatePath({}));
        QSignalSpy errors(&index, &LibraryIndex::error);
        index.addFolder(storage);
        index.addFolder(hidden);
        QCOMPARE(errors.size(), 2);
        QCOMPARE(index.folders(), QStringList{parent});
        QTRY_COMPARE(index.tracks().size(), 1);
        QCOMPARE(index.tracks().front().path, visible + "/public.wav");
        QVERIFY(index.collectionFiles().isEmpty());
        index.refresh(true);
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.report().inspected, 1);
        QVERIFY(index.collectionFiles().isEmpty());
    }

    void rejectsLinksInvalidFilesAndStaleRoots()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        const auto outside = dir.filePath("outside");
        QVERIFY(QDir().mkpath(folder));
        QVERIFY(QDir().mkpath(outside));
        writeWave(outside + "/song.wav");
        QVERIFY(QFile::link(outside + "/song.wav", folder + "/alias.wav"));
        QVERIFY(QFile::link(outside, folder + "/shortcut"));
        writeBytes(folder + "/empty.flac", {});
        writeBytes(folder + "/bad.mp3", "not music");
        writeWave(folder + "/track.wav");
        QVERIFY(!fileRevision(folder + "/alias.wav"));
        QVERIFY(!fileRevision(folder + "/shortcut/song.wav"));
        QVERIFY(!fileRevision(folder + "/empty.flac"));
        QVERIFY(fileRevision(folder + "/empty.flac", true));
        QVERIFY(!fileRevision(folder));
        LibraryIndex index(dir.filePath("profile"));
        QSignalSpy errors(&index, &LibraryIndex::error);
        index.addFolder(folder + "/shortcut");
        QCOMPARE(errors.size(), 1);
        QVERIFY(index.folders().isEmpty());
        index.addFolder(folder);
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.tracks().size(), 1);
        QCOMPARE(index.report().invalid, 2);
        QVERIFY(QDir().rename(folder, dir.filePath("gone")));
        QVERIFY(QFile::link(outside, folder));
        index.refresh();
        QTRY_VERIFY(!index.scanning());
        QVERIFY(index.tracks().isEmpty());
        QCOMPARE(index.report().unavailableFolders, QStringList{folder});
        QVERIFY(QFile::remove(folder));
        QVERIFY(QDir().rename(dir.filePath("gone"), folder));
        index.refresh();
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.report().reused, 1);
        QCOMPARE(index.tracks().size(), 1);
    }

    void detectsOnlyUniqueMovesAndUpdatesCovers()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        QVERIFY(QDir().mkpath(folder));
        const auto from = folder + "/track.wav";
        const auto to = folder + "/renamed.wav";
        writeWave(from);
        QImage cover(4, 4, QImage::Format_RGB32);
        cover.fill(Qt::green);
        QVERIFY(cover.save(folder + "/Front.png"));
        QVERIFY(cover.save(folder + "/Cover.PNG"));
        LibraryIndex index(dir.filePath("profile"));
        index.addFolder(folder);
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.tracks().size(), 1);
        QCOMPARE(index.tracks().front().coverPath, folder + "/Cover.PNG");
        QVERIFY(QFile::remove(folder + "/Cover.PNG"));
        index.refresh();
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.report().reused, 1);
        QCOMPARE(index.tracks().front().coverPath, folder + "/Front.png");
        QVERIFY(QFile::rename(from, to));
        index.refresh();
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.moves().size(), 1);
        QCOMPARE(index.moves().front().previousPath, from);
        QCOMPARE(index.moves().front().currentPath, to);
        QVERIFY(QFile::rename(to, from));
        QCOMPARE(::link(QFile::encodeName(from).constData(),
                        QFile::encodeName(folder + "/extra.wav").constData()), 0);
        index.refresh();
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.tracks().size(), 2);
        QVERIFY(index.moves().isEmpty());
    }

    void overlappingFoldersAndCancellation()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        const auto album = folder + "/album";
        QVERIFY(QDir().mkpath(album));
        writeWave(album + "/song.wav");
        LibraryIndex index(dir.filePath("profile"));
        QSignalSpy changes(&index, &LibraryIndex::changed);
        index.addFolder(folder);
        index.cancel();
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(changes.size(), 0);
        QVERIFY(index.tracks().isEmpty());
        index.refresh();
        index.addFolder(album);
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.tracks().size(), 1);
        QCOMPARE(index.folders().size(), 2);
        index.removeFolder(folder);
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.tracks().size(), 1);
        QCOMPARE(index.tracks().front().root, album);
        index.refresh(true);
        index.removeFolder(album);
        QTRY_VERIFY(!index.scanning());
        QVERIFY(index.tracks().isEmpty());
    }

    void reconnectsSelectedFolderAfterItGoesMissing()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        const auto offline = dir.filePath("offline");
        QVERIFY(QDir().mkpath(folder));
        writeWave(folder + "/song.wav");
        LibraryIndex index(dir.filePath("profile"));
        index.setAutomaticScan(true);
        index.addFolder(folder);
        QTRY_VERIFY(!index.scanning() && index.tracks().size() == 1);
        QVERIFY(QDir().rename(folder, offline));
        QTRY_VERIFY(!index.scanning() && index.report().unavailableFolders.contains(folder));
        QVERIFY(index.tracks().isEmpty());
        QSignalSpy scans(&index, &LibraryIndex::scanningChanged);
        writeWave(dir.filePath("unrelated.wav"));
        QVERIFY(QDir().mkpath(dir.filePath("unrelated")));
        QCoreApplication::processEvents();
        QCOMPARE(scans.size(), 0);
        QVERIFY(QDir().rename(offline, folder));
        QTRY_VERIFY(!index.scanning() && index.tracks().size() == 1);
        QVERIFY(index.report().unavailableFolders.isEmpty());
        QCOMPARE(index.report().reused, 1);
        writeWave(folder + "/second.wav");
        QTRY_COMPARE(index.tracks().size(), 2);
    }

    void startupRebindsMissingAncestorsWithoutScanningSiblings()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto volume = dir.filePath("volume");
        const auto folder = volume + "/music";
        const auto offline = dir.filePath("offline");
        const auto profile = dir.filePath("profile");
        QVERIFY(QDir().mkpath(folder));
        writeWave(folder + "/song.wav");
        {
            LibraryIndex index(profile);
            index.setAutomaticScan(true);
            index.addFolder(folder);
            QTRY_VERIFY(!index.scanning() && index.tracks().size() == 1);
        }
        QVERIFY(QDir().rename(volume, offline));
        LibraryIndex index(profile);
        QTRY_VERIFY(!index.scanning() && index.report().unavailableFolders.contains(folder));
        QSignalSpy scans(&index, &LibraryIndex::scanningChanged);
        QVERIFY(QDir().mkpath(dir.filePath("other-volume")));
        writeWave(dir.filePath("other.wav"));
        QCoreApplication::processEvents();
        QCOMPARE(scans.size(), 0);
        QVERIFY(QDir().mkpath(volume));
        QCoreApplication::processEvents();
        QTRY_VERIFY(!index.scanning());
        scans.clear();
        writeWave(volume + "/other.wav");
        QVERIFY(QDir().mkpath(volume + "/other"));
        QCoreApplication::processEvents();
        QCOMPARE(scans.size(), 0);
        QVERIFY(QDir().rename(offline + "/music", folder));
        QTRY_VERIFY(!index.scanning() && index.tracks().size() == 1);
        QCOMPARE(index.tracks().first().path, folder + "/song.wav");
        QCOMPARE(index.report().reused, 1);
    }

    void reconnectBeforeStartupWatchInstallation()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        const auto offline = dir.filePath("offline");
        const auto profile = dir.filePath("profile");
        QVERIFY(QDir().mkpath(folder));
        writeWave(folder + "/song.wav");
        {
            LibraryIndex index(profile);
            index.setAutomaticScan(true);
            QSignalSpy scans(&index, &LibraryIndex::changed);
            index.addFolder(folder);
            QTRY_VERIFY(!index.scanning());
            QCOMPARE(scans.size(), 1);
        }
        QVERIFY(QDir().rename(folder, offline));
        LibraryIndex index(profile);
        index.refresh();
        QCoreApplication::sendPostedEvents(&index, QEvent::MetaCall);
        QVERIFY(QThreadPool::globalInstance()->waitForDone(5000));
        QVERIFY(index.scanning());
        QVERIFY(QDir().rename(offline, folder));
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.tracks().size(), 1);
        QCOMPARE(index.report().reused, 1);

        QVERIFY(QDir().rename(folder, offline));
        QVERIFY(QFile::link(offline, folder));
        QSignalSpy scans(&index, &LibraryIndex::changed);
        QTRY_VERIFY(!index.scanning() && index.report().unavailableFolders.contains(folder));
        QCOMPARE(scans.size(), 1);
        QVERIFY(index.tracks().isEmpty());
        writeWave(offline + "/other.wav");
        QCoreApplication::processEvents();
        QVERIFY(!index.scanning());
        QCOMPARE(scans.size(), 1);
    }

    void removingOneFolderThenCancellingKeepsOthersMonitored()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto first = dir.filePath("first");
        const auto second = dir.filePath("second");
        QVERIFY(QDir().mkpath(first));
        QVERIFY(QDir().mkpath(second));
        LibraryIndex index(dir.filePath("profile"));
        index.setAutomaticScan(true);
        index.addFolder(first);
        index.addFolder(second);
        QTRY_VERIFY(!index.scanning());
        index.removeFolder(first);
        index.cancel();
        QTRY_VERIFY(!index.scanning());
        QSignalSpy scans(&index, &LibraryIndex::scanningChanged);
        writeWave(first + "/ignored.wav");
        QCoreApplication::processEvents();
        QCOMPARE(scans.size(), 0);
        writeWave(second + "/new.wav");
        QTRY_COMPARE(index.tracks().size(), 1);
        QCOMPARE(index.tracks().first().path, second + "/new.wav");
    }

    void changesBetweenEnumerationAndWatchInstallation_data()
    {
        QTest::addColumn<bool>("rewrite");
        QTest::newRow("new song") << false;
        QTest::newRow("existing song") << true;
    }

    void changesBetweenEnumerationAndWatchInstallation()
    {
        QFETCH(bool, rewrite);
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        const auto nested = folder + "/disc";
        QVERIFY(QDir().mkpath(nested));
        writeWave(nested + "/a.wav");
        LibraryIndex index(dir.filePath("profile"));
        index.setAutomaticScan(true);
        QSignalSpy scans(&index, &LibraryIndex::changed);
        index.addFolder(folder);
        QVERIFY(QThreadPool::globalInstance()->waitForDone(5000));
        QCOMPARE(scans.size(), 0);
        const auto changed = nested + (rewrite ? "/a.wav" : "/b.wav");
        writeWave(changed, 2);
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.tracks().size(), rewrite ? 1 : 2);
        QCOMPARE(index.tracks().last().path, changed);
        QCOMPARE(index.tracks().last().durationMs, 2000);
        scans.clear();
        index.refresh();
        QTRY_VERIFY(!index.scanning());
        QCoreApplication::processEvents();
        QCOMPARE(scans.size(), 1);
    }

    void rebindsReplacedFolder()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        const auto album = folder + "/album";
        const auto disc = album + "/disc";
        QVERIFY(QDir().mkpath(disc));
        writeWave(disc + "/before.wav");
        LibraryIndex index(dir.filePath("profile"));
        index.setAutomaticScan(true);
        index.addFolder(folder);
        QTRY_VERIFY(!index.scanning());
        QCOMPARE(index.tracks().size(), 1);
        QVERIFY(QDir().rename(album, dir.filePath("old-album")));
        QVERIFY(QDir().mkpath(disc));
        const auto replacement = disc + "/replacement.wav";
        writeWave(replacement);
        QTRY_VERIFY(!index.scanning() && index.tracks().size() == 1 && index.tracks().front().path == replacement);
        writeWave(disc + "/second.wav");
        QTRY_COMPARE(index.tracks().size(), 2);
    }

    void cancelAfterFolderMoveKeepsWatching()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        const auto album = folder + "/album";
        QVERIFY(QDir().mkpath(album));
        LibraryIndex index(dir.filePath("profile"));
        index.setAutomaticScan(true);
        index.addFolder(folder);
        QTRY_VERIFY(!index.scanning());
        bool canceled = false;
        connect(&index, &LibraryIndex::scanningChanged, &index, [&](bool active) {
            if (active && !canceled) {
                canceled = true;
                index.cancel();
            }
        });
        QVERIFY(QDir().rename(album, dir.filePath("old-album")));
        QVERIFY(QDir().mkpath(album));
        QTRY_VERIFY(canceled && !index.scanning());
        writeWave(album + "/new.wav");
        QTRY_COMPARE(index.tracks().size(), 1);
    }

    void enablingRefreshesMissedChanges()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        QVERIFY(QDir().mkpath(folder));
        LibraryIndex index(dir.filePath("profile"));
        index.addFolder(folder);
        QTRY_VERIFY(!index.scanning());
        writeWave(folder + "/song.wav");
        index.setAutomaticScan(true);
        QTRY_COMPARE(index.tracks().size(), 1);
    }

    void automaticRefreshFollowsNestedFileChanges()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto folder = dir.filePath("music");
        const auto album = folder + "/album";
        const auto profile = dir.filePath("profile");
        QVERIFY(QDir().mkpath(album));
        {
            LibraryIndex index(profile);
            index.addFolder(folder);
            QTRY_VERIFY(!index.scanning());
            index.setAutomaticScan(true);
            const auto file = album + "/song.wav";
            writeWave(file);
            QTRY_COMPARE(index.tracks().size(), 1);
            writeWave(file, 2);
            QTRY_VERIFY(index.tracks().size() == 1 && index.tracks().front().durationMs == 2000);
            QVERIFY(QFile::remove(file));
            QTRY_VERIFY(index.tracks().isEmpty());
        }
        LibraryIndex reopened(profile);
        QVERIFY(reopened.automaticScan());
        reopened.setAutomaticScan(false);
        QVERIFY(!reopened.automaticScan());
        LibraryIndex isolated(dir.filePath("other"));
        QVERIFY(isolated.folders().isEmpty());
    }
};

}

QTEST_GUILESS_MAIN(IndexTest)
#include "IndexTest.moc"
