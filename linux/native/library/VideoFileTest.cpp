#include "VideoFile.h"

#include "FileRevision.h"
#include "MusicMetadata.h"

#include <QBuffer>
#include <QDataStream>
#include <QJsonDocument>
#include <QTemporaryDir>
#include <QtTest>
#include <cerrno>
#include <fcntl.h>
#include <limits>
#include <unistd.h>

using namespace videre::library;

namespace {

QByteArray video(char luma = 32) {
    const QByteArray header("YUV4MPEG2 W4 H4 F25:1 Ip A1:1 C420jpeg\n");
    const auto frame = "FRAME\n" + QByteArray(16, luma) + QByteArray(8, char(128));
    return header + frame.repeated(25);
}

bool save(const QString &path, const QByteArray &data) {
    QFile output(path);
    return output.open(QIODevice::WriteOnly) && output.write(data) == data.size() && output.flush();
}

QByteArray words(std::initializer_list<quint32> values) {
    QByteArray bytes;
    QDataStream output(&bytes, QIODevice::WriteOnly);
    for (auto value : values)
        output << value;
    return bytes;
}

QByteArray atom(const QByteArray &type, const QByteArray &data) {
    return words({quint32(data.size() + 8)}) + type + data;
}

QByteArray coveredAudio(const QByteArray &image) {
    constexpr quint32 rate = 8000;
    constexpr quint32 samples = 400;
    const auto type = atom("ftyp", "M4A " + words({0}) + "isom");
    const auto audio = atom("mdat", QByteArray(samples * 2, '\0'));
    const auto header = atom("mdhd", words({0, 0, 0, rate, samples, 0}));
    const auto handler = atom("hdlr", words({0, 0}) + "soun" + QByteArray(12, '\0'));
    const auto pcm = atom("sowt", words({0, 1, 0, 0, (1u << 16) | 16, 0, rate << 16}));
    const auto table =
        atom("stbl", atom("stsd", words({0, 1}) + pcm) + atom("stts", words({0, 1, samples, 1})) +
                         atom("stsc", words({0, 1, 1, samples, 1})) + atom("stsz", words({0, 2, samples})) +
                         atom("stco", words({0, 1, quint32(type.size() + 8)})));
    const auto track = atom("trak", atom("mdia", header + handler + atom("minf", table)));
    const auto tags = atom("hdlr", words({0, 0}) + "mdirappl" + QByteArray(9, '\0'));
    const auto cover = atom("covr", atom("data", words({14, 0}) + image));
    return type + audio + atom("moov", track + atom("udta", atom("meta", words({0}) + tags + atom("ilst", cover))));
}

}

class VideoFileTest final : public QObject {
    Q_OBJECT

private slots:
    void pinnedPlaybackSurvivesPathReuse() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto path = dir.filePath("動画 #1.y4m");
        const auto data = video();
        QVERIFY(save(path, data));
        QString error = "previous error";
        qint64 duration = -1;
        const auto revision = inspectVideo(path, &error, &duration);
        QVERIFY2(revision, qPrintable(error));
        QVERIFY(error.isEmpty());
        QVERIFY(revision == fileRevision(path));
        QCOMPARE(duration, 1000);
        const VideoPairing pair{path, *revision, -230, duration};
        auto source = openVideo(pair, &error);
        QVERIFY2(source, qPrintable(error));
        QVERIFY(source->lease);
        QVERIFY(source->url.isLocalFile());
        QCOMPARE(source->item.durationMs, duration);
        QCOMPARE(source->extra.value("offsetMs").toInteger(), -230);
        QVERIFY(source->item.url.isEmpty() && source->item.title.isEmpty());
        QVERIFY(!source->url.toLocalFile().contains(dir.path()));
        QVERIFY(!QJsonDocument(source->extra).toJson().contains(dir.path().toUtf8()));
        const auto handle = source->url.toLocalFile();
        bool ok = false;
        const auto fd = QFileInfo(handle).fileName().toInt(&ok);
        QVERIFY(ok);
        QCOMPARE(handle, QStringLiteral("/proc/self/fd/%1").arg(fd));
        const auto flags = ::fcntl(fd, F_GETFD);
        QVERIFY(flags >= 0 && (flags & FD_CLOEXEC));
        const auto independent = openVideo(pair, &error);
        QVERIFY2(independent, qPrintable(error));
        QVERIFY(independent->url != source->url);

        auto copy = *source;
        source.reset();
        const auto displaced = dir.filePath("original.y4m");
        QVERIFY(QFile::rename(path, displaced));
        QVERIFY(save(path, video(70)));
        QVERIFY(!openVideo(pair, &error));
        QVERIFY(!error.isEmpty());
        QFile opened(copy.url.toLocalFile());
        QVERIFY(opened.open(QIODevice::ReadOnly));
        QCOMPARE(opened.readAll(), data);
        opened.close();
        copy.lease.reset();
        const auto closed = ::fcntl(fd, F_GETFD);
        const auto reason = errno;
        QCOMPARE(closed, -1);
        QCOMPARE(reason, EBADF);
    }

    void rejectsNonVideoAndNestedInputs() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto path = dir.filePath("invalid.mp4");
        const auto good = dir.filePath("clip.y4m");
        QVERIFY(save(good, video()));
        const QList<QByteArray> inputs{{},
                                       "invalid",
                                       video().left(video().indexOf("FRAME")),
                                       "#EXTM3U\n#EXTINF:1,Other\n" + good.toUtf8() + "\n",
                                       "ffconcat version 1.0\nfile '" + good.toUtf8() + "'\n"};
        for (const auto &data : inputs) {
            QVERIFY(save(path, data));
            QString error;
            qint64 duration = -1;
            QVERIFY(!inspectVideo(path, &error, &duration));
            QVERIFY(!error.isEmpty());
            QCOMPARE(duration, 0);
        }
    }

    void rejectsAlbumArtwork() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto path = dir.filePath("covered.m4a");
        QImage cover(16, 16, QImage::Format_RGB32);
        cover.fill(Qt::blue);
        QBuffer encoded;
        QVERIFY(encoded.open(QIODevice::WriteOnly));
        QVERIFY(cover.save(&encoded, "PNG"));
        QVERIFY(save(path, coveredAudio(encoded.data())));
        QString error;
        const auto audio = readMetadata(path, &error);
        QVERIFY2(audio, qPrintable(error));
        QVERIFY(audio->embeddedArt);
        QVERIFY(!inspectVideo(path, &error));
        QVERIFY(!error.isEmpty());
    }

    void rejectsLinksAndChangedFiles() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto parent = dir.filePath("video");
        QVERIFY(QDir().mkpath(parent));
        const auto path = parent + "/clip.y4m";
        QVERIFY(save(path, video()));
        const auto revision = inspectVideo(path);
        QVERIFY(revision);
        const VideoPairing pair{path, *revision};
        const auto linked = dir.filePath("link.y4m");
        QVERIFY(QFile::link(path, linked));
        QVERIFY(!inspectVideo(linked));
        QVERIFY(!openVideo({linked, *revision}));
        const auto linkedDirectory = dir.filePath("alias");
        QVERIFY(QFile::link(parent, linkedDirectory));
        QVERIFY(!inspectVideo(linkedDirectory + "/clip.y4m"));
        QVERIFY(!openVideo({linkedDirectory + "/clip.y4m", *revision}));
        QVERIFY(!inspectVideo(parent));
        QVERIFY(!inspectVideo(parent + "/../video/clip.y4m"));
        const auto hardlink = dir.filePath("duplicate.y4m");
        QCOMPARE(::link(QFile::encodeName(path), QFile::encodeName(hardlink)), 0);
        QVERIFY(!inspectVideo(hardlink));
        const auto linkedRevision = fileRevision(path);
        QVERIFY(linkedRevision);
        QVERIFY(!openVideo({path, *linkedRevision}));
        QVERIFY(QFile::remove(hardlink));
        QVERIFY(save(path, video() + "changed"));
        QString error;
        QVERIFY(!openVideo(pair, &error));
        QVERIFY(!error.isEmpty());
        QVERIFY(QFile::remove(path));
        QVERIFY(!openVideo(pair, &error));
        QVERIFY(!error.isEmpty());
    }

    void boundsOffsetsWithoutClampingToDuration() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto path = dir.filePath("clip.y4m");
        QVERIFY(save(path, video()));
        const auto revision = inspectVideo(path);
        QVERIFY(revision);
        QString error;
        QVERIFY(!openVideo({path, *revision, 0, -1}, &error));
        QVERIFY(!error.isEmpty());
        for (qint64 offset : {-maxVideoOffsetMs, maxVideoOffsetMs}) {
            const auto source = openVideo({path, *revision, offset, 1000}, &error);
            QVERIFY2(source, qPrintable(error));
            QCOMPARE(source->extra.value("offsetMs").toInteger(), offset);
            QCOMPARE(source->item.durationMs, 1000);
        }
        for (qint64 offset : {-maxVideoOffsetMs - 1, maxVideoOffsetMs + 1, std::numeric_limits<qint64>::min()}) {
            QVERIFY(!openVideo({path, *revision, offset}, &error));
            QVERIFY(!error.isEmpty());
        }
    }
};

QTEST_GUILESS_MAIN(VideoFileTest)
#include "VideoFileTest.moc"
