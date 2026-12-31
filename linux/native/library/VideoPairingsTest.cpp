#include "VideoPairings.h"
#include "FileRevision.h"

#include <QTemporaryDir>
#include <QTest>
#include <limits>

using namespace videre::library;

namespace {

const QString firstId = "device:" + QString(64, 'a');
const QString secondId = "device:" + QString(64, 'b');

void writeFile(const QString &path, const QByteArray &data)
{
    QFile file(path);
    QVERIFY2(file.open(QIODevice::WriteOnly), qPrintable(file.errorString()));
    QCOMPARE(file.write(data), data.size());
    QVERIFY(file.flush());
}

class VideoPairingsTest : public QObject {
    Q_OBJECT

private slots:
    void persistsWithoutCrossingProfiles()
    {
        QTemporaryDir profile;
        QTemporaryDir other;
        QTemporaryDir media;
        QVERIFY(profile.isValid() && other.isValid() && media.isValid());
        const auto path = media.filePath("Nuit #1 100% 夜.mp4");
        writeFile(path, "unchanged video fixture");
        const auto revision = fileRevision(path);
        QVERIFY(revision);
        const VideoPairing pairing{path, *revision, -maxVideoOffsetMs, 123456};
        QString error = "previous error";
        const auto database = profile.filePath("video-pairings.sqlite3");
        {
            VideoPairings store(profile.path());
            QVERIFY(!store.get(firstId, &error));
            QVERIFY(error.isEmpty());
            QVERIFY(store.move(firstId, secondId, &error));
            QVERIFY(!QFile::exists(database));
            QVERIFY2(store.replace(firstId, {}, pairing, &error), qPrintable(error));
            QVERIFY(error.isEmpty());
        }
        struct stat status {};
        QCOMPARE(::stat(QFile::encodeName(database).constData(), &status), 0);
        QCOMPARE(int(status.st_mode & 0777), 0600);
        VideoPairings reopened(profile.path());
        QVERIFY(reopened.get(firstId, &error) == pairing);
        QVERIFY(error.isEmpty());
        VideoPairings isolated(other.path());
        QVERIFY(!isolated.get(firstId, &error));
        QVERIFY(error.isEmpty());
        const VideoPairing independent{path, *revision};
        QVERIFY(isolated.replace(firstId, {}, independent, &error));
        QVERIFY(reopened.replace(firstId, pairing, {}, &error));
        QVERIFY(!reopened.get(firstId, &error));
        QVERIFY(isolated.get(firstId, &error) == independent);
        QVERIFY(fileRevision(path) == revision);
        QVERIFY(other.remove());
        QVERIFY(!isolated.replace(firstId, {}, independent, &error));
        QVERIFY(!error.isEmpty());
        QVERIFY(!QFileInfo::exists(other.path()));
    }

    void rejectsStaleChangesAndAllowsMissingVideoRemoval()
    {
        QTemporaryDir profile;
        QTemporaryDir media;
        QVERIFY(profile.isValid() && media.isValid());
        const auto path = media.filePath("video.webm");
        writeFile(path, "first file");
        const auto revision = fileRevision(path);
        QVERIFY(revision);
        VideoPairings store(profile.path());
        VideoPairings concurrent(profile.path());
        const VideoPairing first{path, *revision, 0, 20100};
        auto updated = first;
        updated.offsetMs = maxVideoOffsetMs;
        QString error;
        QVERIFY(store.replace(firstId, {}, first, &error));
        QVERIFY(!concurrent.replace(firstId, {}, updated, &error));
        QVERIFY(!error.isEmpty());
        QVERIFY(concurrent.replace(firstId, first, updated, &error));
        QVERIFY(!store.replace(firstId, first, {}, &error));
        QVERIFY(!store.replace(firstId, first, first, &error));
        QVERIFY(store.get(firstId, &error) == updated);
        writeFile(path, "different file");
        QVERIFY(!store.replace(firstId, updated, first, &error));
        QVERIFY(!error.isEmpty());
        const auto replacementRevision = fileRevision(path);
        QVERIFY(replacementRevision);
        const VideoPairing replacement{path, *replacementRevision};
        QVERIFY(store.replace(firstId, updated, replacement, &error));
        QVERIFY(QFile::remove(path));
        QVERIFY(store.get(firstId, &error) == replacement);
        QVERIFY(error.isEmpty());
        QVERIFY(!store.replace(firstId, replacement, replacement, &error));
        QVERIFY(store.replace(firstId, replacement, {}, &error));
        QVERIFY(!store.get(firstId, &error));
        QVERIFY(error.isEmpty());
    }

    void moveNeverOverwritesAnotherPairing()
    {
        QTemporaryDir profile;
        QTemporaryDir media;
        QVERIFY(profile.isValid() && media.isValid());
        const auto path = media.filePath("video.mkv");
        writeFile(path, "fixture");
        const auto revision = fileRevision(path);
        QVERIFY(revision);
        const VideoPairing first{path, *revision, -3200, 95000};
        const VideoPairing second{path, *revision, 200, 95000};
        VideoPairings store(profile.path());
        QString error;
        QVERIFY(store.replace(firstId, {}, first, &error));
        QVERIFY(store.replace(secondId, {}, second, &error));
        QVERIFY(!store.move(firstId, secondId, &error));
        QVERIFY(!error.isEmpty());
        QVERIFY(store.get(firstId) == first);
        QVERIFY(store.get(secondId) == second);
        QVERIFY(store.replace(secondId, second, {}, &error));
        QVERIFY(store.move(firstId, firstId, &error));
        QVERIFY(store.move(firstId, secondId, &error));
        QVERIFY(store.move(firstId, secondId, &error));
        QVERIFY(!store.get(firstId, &error));
        QVERIFY(error.isEmpty());
        QVERIFY(VideoPairings(profile.path()).get(secondId) == first);
        QVERIFY(fileRevision(path) == revision);
    }

    void invalidIdsAndMetadataAreRejected()
    {
        QTemporaryDir profile;
        QTemporaryDir media;
        QVERIFY(profile.isValid() && media.isValid());
        const auto path = media.filePath("video.mp4");
        writeFile(path, "video");
        const auto revision = fileRevision(path);
        QVERIFY(revision);
        const VideoPairing original{path, *revision};
        VideoPairings store(profile.path());
        QString error;
        for (const auto &bad : {QString(), firstId.chopped(1), firstId + '\n', firstId.toUpper(),
                                QString("device:") + QString(64, 'z')}) {
            QVERIFY(!store.get(bad, &error));
            QVERIFY(!error.isEmpty());
            QVERIFY(!store.replace(bad, {}, original, &error));
            QVERIFY(!store.move(firstId, bad, &error));
        }
        auto invalid = original;
        for (qint64 offset : {-maxVideoOffsetMs - 1, maxVideoOffsetMs + 1, std::numeric_limits<qint64>::min()}) {
            invalid.offsetMs = offset;
            QVERIFY(!store.replace(firstId, {}, invalid, &error));
            QVERIFY(!error.isEmpty());
        }
        invalid = original;
        invalid.durationMs = -1;
        QVERIFY(!store.replace(firstId, {}, invalid, &error));
        invalid = original;
        invalid.path = media.filePath("link.mp4");
        QVERIFY(QFile::link(path, invalid.path));
        QVERIFY(!store.replace(firstId, {}, invalid, &error));
        invalid.path = "video.mp4";
        QVERIFY(!store.replace(firstId, {}, invalid, &error));
        QVERIFY(!store.get(firstId, &error));
        QVERIFY(error.isEmpty());
    }

    void interruptedFirstSaveCanBeRetried()
    {
        QTemporaryDir profile;
        QTemporaryDir media;
        QVERIFY(profile.isValid() && media.isValid());
        const auto path = media.filePath("video.mp4");
        writeFile(path, "video");
        const auto revision = fileRevision(path);
        QVERIFY(revision);
        const VideoPairing pairing{path, *revision};
        const auto database = profile.filePath("video-pairings.sqlite3");
        writeFile(database, {});
        QVERIFY(QFile::setPermissions(database, QFile::ReadOwner | QFile::WriteOwner));
        VideoPairings store(profile.path());
        QString error;
        QVERIFY(!store.get(firstId, &error));
        QVERIFY(error.isEmpty());
        QVERIFY(store.replace(firstId, {}, pairing, &error));
        QVERIFY(store.get(firstId) == pairing);
    }

    void damagedAndLinkedStorageRemainUntouched()
    {
        QTemporaryDir profile;
        QTemporaryDir media;
        QVERIFY(profile.isValid() && media.isValid());
        const auto path = media.filePath("video.mp4");
        writeFile(path, "video");
        const auto revision = fileRevision(path);
        QVERIFY(revision);
        const VideoPairing pairing{path, *revision};
        VideoPairings store(profile.path());
        const auto database = profile.filePath("video-pairings.sqlite3");
        QString error;
        QVERIFY(QFile::link(path, database));
        QVERIFY(!store.replace(firstId, {}, pairing, &error));
        QVERIFY(!error.isEmpty());
        QVERIFY(fileRevision(path) == revision);
        QVERIFY(QFile::remove(database));
        writeFile(database, "damaged database");
        QVERIFY(QFile::setPermissions(database, QFile::ReadOwner | QFile::WriteOwner));
        const auto before = fileRevision(database);
        QVERIFY(before);
        QVERIFY(!store.get(firstId, &error));
        QVERIFY(!error.isEmpty());
        QVERIFY(!store.replace(firstId, {}, pairing, &error));
        QVERIFY(!error.isEmpty());
        QVERIFY(fileRevision(database) == before);
    }
};

}

QTEST_GUILESS_MAIN(VideoPairingsTest)
#include "VideoPairingsTest.moc"
