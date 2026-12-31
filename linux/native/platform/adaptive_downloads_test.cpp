#include "platform/downloads.h"
#include "platform/download_mux.h"
#include "core/sources.h"

#include <QCryptographicHash>
#include <QFile>
#include <QHostAddress>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLockFile>
#include <QProcess>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QThreadPool>
#include <limits>
#include <QtTest>

using namespace videre;

namespace {

using State = Downloads::State;
using Mode = Downloads::VideoMode;
constexpr qsizetype partialBytes = 32 * 1024;

QByteArray contents(const QString &path) {
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray{};
}

MediaItem videoItem() {
    MediaItem item;
    item.kind = Kind::Video;
    item.id = "abcdefghijk";
    item.title = "Adaptive video";
    return item;
}

class Tracks final : public QTcpServer {
public:
    Tracks(const QByteArray &video, const QByteArray &audio) : video_(video), audio_(audio) {
        connect(this, &QTcpServer::newConnection, this, [this] {
            auto *client = nextPendingConnection();
            connect(client, &QTcpSocket::readyRead, client, [this, client, buffer = QByteArray{}]() mutable {
                buffer += client->readAll();
                if (buffer.contains("\r\n\r\n"))
                    respond(client, buffer);
            });
        });
    }

    Source source() {
        Source source;
        source.instanceId = "fixture";
        source.lease = std::make_shared<int>(++generation_);
        lease = source.lease;
        const auto prefix = QString("http://127.0.0.1:%1/lease-%2/").arg(serverPort()).arg(generation_);
        Stream high;
        high.url = QUrl(prefix + "high");
        high.mime = "video/mp4";
        high.label = "1080p";
        high.videoOnly = true;
        high.size = video_.size();
        auto low = high;
        low.url = QUrl(prefix + "low");
        low.label = "360p";
        Stream audio;
        audio.url = QUrl(prefix + "audio");
        audio.mime = "audio/mp4";
        audio.language = "en";
        audio.label = "128 kb/s";
        audio.audioOnly = true;
        audio.size = audio_.size();
        source.formats = {high, low, audio};
        source.url = high.url;
        source.audioUrl = audio.url;
        return source;
    }

    bool holdAudio = false;
    QList<QByteArray> paths;
    QByteArray lastRequest;
    std::weak_ptr<void> lease;

private:
    void respond(QTcpSocket *client, const QByteArray &request) {
        lastRequest = request.toLower();
        const auto path = request.split(' ').value(1);
        paths.append(path);
        const bool audio = path.endsWith("/audio");
        const auto &bytes = audio ? audio_ : video_;
        const bool resume = audio && lastRequest.contains("\r\nrange: bytes=");
        QByteArray response = resume ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n";
        response += audio ? "Content-Type: audio/mp4\r\nETag: \"audio-v1\"\r\n"
                          : "Content-Type: video/mp4\r\nETag: \"video-v1\"\r\n";
        if (resume)
            response += "Content-Range: bytes " + QByteArray::number(partialBytes) + "-" +
                        QByteArray::number(bytes.size() - 1) + "/" + QByteArray::number(bytes.size()) +
                        "\r\n";
        const auto offset = resume ? partialBytes : 0;
        response +=
            "Content-Length: " + QByteArray::number(bytes.size() - offset) + "\r\nConnection: close\r\n\r\n";
        if (audio && holdAudio) {
            client->write(response + bytes.left(partialBytes));
            return;
        }
        client->write(response + bytes.mid(offset));
        client->disconnectFromHost();
    }

    QByteArray video_;
    QByteArray audio_;
    int generation_ = 0;
};

void startDownload(App &app, Downloads &downloads, Source source) {
    QSignalSpy requests(&app, &App::resolveRequested);
    if (downloads.rowCount())
        downloads.togglePaused(0);
    else
        emit app.downloadRequested(videoItem());
    QTRY_COMPARE(requests.size(), 1);
    const auto args = requests.first();
    source.item = args.at(1).value<MediaItem>();
    QCOMPARE(source.item.key(), videoItem().key());
    QVERIFY(!args.at(2).toBool());
    QVERIFY(args.at(3).toBool());
    emit app.resolved(args.first().toULongLong(), source);
}

QJsonObject inspectMedia(const QString &path, bool packets = false) {
    QProcess probe;
    QStringList options{"-v", "error", "-show_chapters", "-show_format", "-show_streams", "-of", "json"};
    if (packets)
        options += {"-select_streams", "a:0", "-show_packets", "-show_data_hash", "SHA256"};
    options.append(path);
    probe.start("ffprobe", options);
    if (!probe.waitForFinished() || probe.exitStatus() != QProcess::NormalExit || probe.exitCode())
        return {};
    return QJsonDocument::fromJson(probe.readAllStandardOutput()).object();
}

QStringList packetHashes(const QJsonObject &media) {
    QStringList hashes;
    for (const auto &packet : media["packets"].toArray())
        hashes.append(packet.toObject()["data_hash"].toString());
    return hashes;
}

MediaItem chapteredItem() {
    auto item = videoItem();
    item.durationMs = 4000;
    item.extra["chapters"] =
        QJsonArray{QJsonObject{{"startMs", 2375}, {"title", "Fin"}},
                   QJsonObject{{"startMs", 0},
                               {"title", QString("  Intro = #1; C:\\source\r\n[CHAPTER]") + QChar::Null}},
                   QJsonObject{{"startMs", 2375}, {"title", "Duplicate"}},
                   QJsonObject{{"startMs", 4000}, {"title", "At end"}},
                   QJsonObject{{"startMs", -1}, {"title", "Negative"}},
                   QJsonObject{{"startMs", 1000}, {"title", " "}}};
    return item;
}

MediaItem taggedItem() {
    auto item = chapteredItem();
    item.title = QString("  Song = ") + QChar::Null + "♯1  ";
    item.author = QString("  Art") + QChar::Null + "ist ";
    item.album = QString(" Album ") + QChar::Null;
    return item;
}

void verifyAudioTags(const QJsonObject &media) {
    const auto streams = media["streams"].toArray();
    QCOMPARE(streams.size(), 1);
    const auto streamTags = streams.first().toObject()["tags"].toObject();
    const auto formatTags = media["format"].toObject()["tags"].toObject();
    QMap<QString, QString> tags;
    for (const auto &entries : {streamTags, formatTags})
        for (auto it = entries.constBegin(); it != entries.constEnd(); ++it) {
            QVERIFY(!it.value().toString().contains("Source-only"));
            tags.insert(it.key().toLower(), it.value().toString());
        }
    QCOMPARE(tags.value("title"), QString("Song = ♯1"));
    QCOMPARE(tags.value("artist"), QString("Artist"));
    QCOMPARE(tags.value("album"), QString("Album"));
    QVERIFY(media["chapters"].toArray().isEmpty());
}

void verifyChapters(const QJsonObject &media) {
    const auto chapters = media["chapters"].toArray();
    QCOMPARE(chapters.size(), 2);
    const auto first = chapters.first().toObject();
    const auto last = chapters.last().toObject();
    QCOMPARE(first["tags"].toObject()["title"].toString(), QString("Intro = #1; C:\\source\n[CHAPTER]"));
    QCOMPARE(first["start_time"].toString().toDouble(), 0.0);
    QCOMPARE(first["end_time"].toString().toDouble(), 2.375);
    QCOMPARE(last["tags"].toObject()["title"].toString(), QString("Fin"));
    QCOMPARE(last["start_time"].toString().toDouble(), 2.375);
    QCOMPARE(last["end_time"].toString().toDouble(), 4.0);
}

void verifyStreams(const QString &path, const QString &audioCodec) {
    QProcess probe;
    probe.start("ffprobe",
                {"-v", "error", "-count_packets", "-show_entries",
                 "format=format_name:stream=codec_type,codec_name,nb_read_packets", "-of", "json", path});
    QVERIFY2(probe.waitForFinished(), qPrintable(probe.errorString()));
    QCOMPARE(probe.exitStatus(), QProcess::NormalExit);
    QVERIFY2(probe.exitCode() == 0, probe.readAllStandardError().constData());
    const auto report = QJsonDocument::fromJson(probe.readAllStandardOutput()).object();
    QVERIFY(report["format"].toObject()["format_name"].toString().contains("matroska"));
    const auto streams = report["streams"].toArray();
    QCOMPARE(streams.size(), 2);
    QMap<QString, QString> codecs;
    for (const auto &value : streams) {
        const auto stream = value.toObject();
        QVERIFY(stream["nb_read_packets"].toVariant().toInt() > 0);
        codecs.insert(stream["codec_type"].toString(), stream["codec_name"].toString());
    }
    QCOMPARE(codecs.value("video"), QString("mpeg4"));
    QCOMPARE(codecs.value("audio"), audioCodec);
}

void verifyMux(const MediaItem &item) {
    QVERIFY(item.url.isLocalFile());
    const QFileInfo file(item.url.toLocalFile());
    QCOMPARE(file.suffix(), QString("mkv"));
    QVERIFY(file.size() > 0);
    QCOMPARE(item.extra.value("downloadBytes").toInteger(), file.size());
    verifyStreams(file.filePath(), "aac");
}

QStringList entries(const QDir &directory) {
    return directory.entryList(QDir::AllEntries | QDir::Hidden | QDir::NoDotAndDotDot);
}

}

class AdaptiveDownloadsTest : public QObject {
    Q_OBJECT
    QTemporaryDir fixtures_;
    QByteArray video_;
    QByteArray audio_;

private slots:
    void initTestCase() {
        QVERIFY(fixtures_.isValid());
        QProcess encoder;
        QStringList options{"-v", "error", "-nostdin", "-filter_threads", "1"};
        options += {"-f", "lavfi", "-i", "testsrc2=size=96x64:rate=12:duration=4"};
        options += {"-f", "lavfi", "-i", "anoisesrc=color=white:sample_rate=48000:duration=4:seed=1"};
        options += {"-f", "lavfi", "-i", "anullsrc=sample_rate=48000:channel_layout=stereo:duration=4"};
        options += {"-map", "0:v", "-c:v", "mpeg4", "-threads:v", "1", fixtures_.filePath("video.mp4")};
        options += {"-map",       "0:v",        "-c:v",
                    "libvpx-vp9", "-threads:v", "1",
                    "-deadline",  "realtime",   fixtures_.filePath("video.webm")};
        options += {"-map",
                    "0:v",
                    "-map",
                    "2:a",
                    "-c:v",
                    "mpeg4",
                    "-c:a",
                    "aac",
                    "-threads",
                    "1",
                    fixtures_.filePath("progressive.mp4")};
        options += {"-map",
                    "0:v",
                    "-map",
                    "1:a",
                    "-af",
                    "atrim=end=2",
                    "-c:v",
                    "mpeg4",
                    "-c:a",
                    "aac",
                    "-threads",
                    "1",
                    fixtures_.filePath("short-audio.mp4")};
        const auto silent = [&](const QString &encoderName, const QString &name) {
            options += {"-map",
                        "2:a",
                        "-c:a",
                        encoderName,
                        "-threads:a",
                        "1",
                        "-metadata",
                        "comment=Source-only global",
                        "-metadata:s:a:0",
                        "title=Source-only stream",
                        fixtures_.filePath(name)};
        };
        silent("aac", "silent.m4a");
        silent("libopus", "silent.webm");
        silent("libmp3lame", "silent.mp3");
        options += {"-map",       "1:a",  "-c:a",
                    "libmp3lame", "-b:a", "192k",
                    "-threads:a", "1",    fixtures_.filePath("noise.mp3")};
        options += {
            "-map", "1:a", "-c:a", "aac", "-b:a", "128k", "-threads:a", "1", fixtures_.filePath("audio.mp4")};
        options += {"-map", "1:a", "-c:a", "libopus", "-threads:a", "1", fixtures_.filePath("audio.webm")};
        encoder.start("ffmpeg", options);
        QVERIFY2(encoder.waitForFinished(), qPrintable(encoder.errorString()));
        QCOMPARE(encoder.exitStatus(), QProcess::NormalExit);
        QVERIFY2(encoder.exitCode() == 0, encoder.readAllStandardError().constData());
        video_ = contents(fixtures_.filePath("video.mp4"));
        audio_ = contents(fixtures_.filePath("audio.mp4"));
        QVERIFY(!video_.isEmpty());
        QVERIFY(audio_.size() > partialBytes);
    }

    void muxFormatAndChapters_data() {
        QTest::addColumn<QString>("video");
        QTest::addColumn<QString>("audio");
        QTest::addColumn<QString>("extension");
        QTest::newRow("Matroska") << QString("video.mp4") << QString("silent.m4a") << QString("mkv");
        QTest::newRow("MP4") << QString("video.mp4") << QString("silent.m4a") << QString("mp4");
        QTest::newRow("WebM") << QString("video.webm") << QString("silent.webm") << QString("webm");
        QTest::newRow("progressive") << QString("progressive.mp4") << QString() << QString("mp4");
    }

    void muxFormatAndChapters() {
        QFETCH(QString, video);
        QFETCH(QString, audio);
        QFETCH(QString, extension);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        const auto output = temp.filePath("combined.mkv");
        const auto format = downloadFormat(extension);
        QCOMPARE(downloadExtension(format), extension);
        const auto audioPath = audio.isEmpty() ? QString{} : fixtures_.filePath(audio);
        const std::atomic_bool cancelled = false;
        QCOMPARE(muxDownload(fixtures_.filePath(video), audioPath, output, cancelled, nullptr, format,
                             chapteredItem()),
                 QString{});
        const auto media = inspectMedia(output);
        const auto expected = extension == "mkv" ? QString("matroska") : extension;
        QVERIFY(media["format"].toObject()["format_name"].toString().contains(expected));
        QMap<QString, QString> codecs;
        for (const auto &stream : media["streams"].toArray())
            codecs.insert(stream.toObject()["codec_type"].toString(),
                          stream.toObject()["codec_name"].toString());
        QCOMPARE(codecs.value("video"), extension == "webm" ? QString("vp9") : QString("mpeg4"));
        QCOMPARE(codecs.value("audio"), extension == "webm" ? QString("opus") : QString("aac"));
        verifyChapters(media);
    }

    void explicitMusicFormats_data() {
        QTest::addColumn<QString>("input");
        QTest::addColumn<QString>("extension");
        QTest::addColumn<QString>("codec");
        QTest::addColumn<bool>("copy");
        QTest::newRow("copy AAC") << QString("silent.m4a") << QString("m4a") << QString("aac") << true;
        QTest::newRow("copy Opus") << QString("silent.webm") << QString("ogg") << QString("opus") << true;
        QTest::newRow("copy MP3") << QString("silent.mp3") << QString("mp3") << QString("mp3") << true;
        QTest::newRow("convert AAC") << QString("silent.webm") << QString("m4a") << QString("aac") << false;
        QTest::newRow("convert Opus") << QString("silent.m4a") << QString("ogg") << QString("opus") << false;
        QTest::newRow("extract MP3") << QString("progressive.mp4") << QString("mp3") << QString("mp3")
                                     << false;
    }

    void explicitMusicFormats() {
        QFETCH(QString, input);
        QFETCH(QString, extension);
        QFETCH(QString, codec);
        QFETCH(bool, copy);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        const auto source = fixtures_.filePath(input);
        const auto path = temp.filePath("output." + extension);
        const auto format = downloadFormat(extension);
        QCOMPARE(downloadExtension(format), extension);
        const std::atomic_bool cancelled = false;
        QCOMPARE(muxDownload({}, source, path, cancelled, nullptr, format, taggedItem()), QString{});
        const auto media = inspectMedia(path, true);
        verifyAudioTags(media);
        const auto streams = media["streams"].toArray();
        QCOMPARE(streams.size(), 1);
        QCOMPARE(streams.first().toObject()["codec_name"].toString(), codec);
        QVERIFY(media["chapters"].toArray().isEmpty());
        const auto hashes = packetHashes(media);
        QVERIFY(!hashes.isEmpty() && !hashes.first().isEmpty());
        if (copy)
            QCOMPARE(hashes, packetHashes(inspectMedia(source, true)));
    }

    void explicitQualityReencodesMatchingCodec_data() {
        QTest::addColumn<QString>("name");
        QTest::addColumn<QString>("extension");
        QTest::newRow("AAC") << QString("audio.mp4") << QString("m4a");
        QTest::newRow("Opus") << QString("audio.webm") << QString("ogg");
        QTest::newRow("MP3") << QString("noise.mp3") << QString("mp3");
    }

    void explicitQualityReencodesMatchingCodec() {
        QFETCH(QString, name);
        QFETCH(QString, extension);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        const auto source = fixtures_.filePath(name);
        const auto original = packetHashes(inspectMedia(source, true));
        QVERIFY(!original.isEmpty());
        const std::atomic_bool cancelled = false;
        qint64 previousSize = 0;
        for (const auto quality : {MusicQuality::DataSaver, MusicQuality::Balanced}) {
            const auto rate = static_cast<int>(quality);
            const auto output = temp.filePath(QString::number(rate) + "." + extension);
            QCOMPARE(muxDownload({}, source, output, cancelled, nullptr, downloadFormat(extension),
                                 taggedItem(), quality),
                     QString{});
            const auto media = inspectMedia(output, true);
            verifyAudioTags(media);
            const auto hashes = packetHashes(media);
            QVERIFY(!hashes.isEmpty() && hashes != original);
            if (extension == "mp3")
                QCOMPARE(media["streams"].toArray().first().toObject()["bit_rate"].toString().toInt(), rate);
            const auto size = QFileInfo(output).size();
            QVERIFY(size > previousSize);
            previousSize = size;
        }
    }

    void editAudioSegments_data() {
        QTest::addColumn<QString>("name");
        QTest::addColumn<QString>("extension");
        QTest::addColumn<QString>("codec");
        QTest::newRow("AAC") << QString("audio.mp4") << QString("m4a") << QString("aac");
        QTest::newRow("Opus") << QString("audio.webm") << QString("ogg") << QString("opus");
        QTest::newRow("MP3") << QString("noise.mp3") << QString("mp3") << QString("mp3");
    }

    void editAudioSegments() {
        QFETCH(QString, name);
        QFETCH(QString, extension);
        QFETCH(QString, codec);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        const auto source = fixtures_.filePath(name);
        const auto before = contents(source);
        const auto output = temp.filePath("edited." + extension);
        auto item = taggedItem();
        item.durationMs = 600000;
        const std::atomic_bool cancelled = false;
        bool retryLocal = true;
        qint64 durationMs = 0;
        const QList<QPair<qint64, qint64>> cuts{{2500, 3000}, {1000, 2000}, {500, 1500}, {500, 1500}};
        QCOMPARE(muxDownload({}, source, output, cancelled, &retryLocal, downloadFormat(extension), item,
                             MusicQuality::Highest, cuts, &durationMs),
                 QString{});
        QVERIFY(!retryLocal);
        const auto media = inspectMedia(output);
        verifyAudioTags(media);
        const auto stream = media["streams"].toArray().first().toObject();
        QCOMPARE(stream["codec_name"].toString(), codec);
        const auto measured = stream["duration"].toString(media["format"].toObject()["duration"].toString());
        QCOMPARE(durationMs, qRound64(measured.toDouble() * 1000));
        QVERIFY(qAbs(durationMs - 2000) <= 150);
        QCOMPARE(contents(source), before);
    }

    void cutUsesLocalAudioTimeline() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        const auto source = fixtures_.filePath("short-audio.mp4");
        const auto output = temp.filePath("edited.m4a");
        const std::atomic_bool cancelled = false;
        qint64 durationMs = 0;
        QCOMPARE(muxDownload({}, source, output, cancelled, nullptr, DownloadFormat::M4a, taggedItem(),
                             MusicQuality::Balanced, {{-100, 500}}, &durationMs),
                 QString{});
        QVERIFY(qAbs(durationMs - 1500) <= 150);
        verifyAudioTags(inspectMedia(output));
        const auto tail = temp.filePath("middle.ogg");
        QCOMPARE(muxDownload({}, source, tail, cancelled, nullptr, DownloadFormat::Opus, taggedItem(),
                             MusicQuality::DataSaver, {{1500, std::numeric_limits<qint64>::max()}, {0, 500}},
                             &durationMs),
                 QString{});
        QVERIFY(qAbs(durationMs - 1000) <= 150);
        verifyAudioTags(inspectMedia(tail));
    }

    void invalidAndCancelledEditsPreserveInput() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        const auto source = fixtures_.filePath("audio.mp4");
        const auto before = contents(source);
        const auto output = temp.filePath("edited.m4a");
        using Cuts = QList<QPair<qint64, qint64>>;
        const auto reject = [&](const Cuts &cuts, bool cancel = false) {
            const std::atomic_bool cancelled = cancel;
            bool retryLocal = false;
            qint64 durationMs = -1;
            QVERIFY(!muxDownload({}, source, output, cancelled, &retryLocal, DownloadFormat::M4a,
                                 taggedItem(), MusicQuality::Highest, cuts, &durationMs)
                         .isEmpty());
            QVERIFY(retryLocal);
            QCOMPARE(durationMs, 0);
            QVERIFY(!QFileInfo::exists(output));
            QCOMPARE(contents(source), before);
        };
        reject({{0, 2500}, {2500, 9000}});
        reject({{400, 400}});
        reject({{9000, 10000}});
        reject({{0, 500}, {1200, 1000}});
        reject(Cuts(maxDownloadCuts + 1, {50, 100}));
        reject({{1000, 2000}}, true);
        const std::atomic_bool cancelled = false;
        qint64 durationMs = 0;
        QCOMPARE(muxDownload({}, source, output, cancelled, nullptr, DownloadFormat::M4a, taggedItem(),
                             MusicQuality::Highest, {{1000, 2000}}, &durationMs),
                 QString{});
        QVERIFY(qAbs(durationMs - 3000) <= 150);
        QCOMPARE(contents(source), before);
    }

    void sponsorConsentAndPublication_data() {
        QTest::addColumn<QString>("scenario");
        for (const char *name : {"edit", "none", "unchecked", "revoked", "incognito", "private", "off",
                                 "prompt", "malformed", "per request", "disabled while converting",
                                 "retry verified", "retry changed", "restricted resolution"})
            QTest::newRow(name) << QString(name);
    }

    void sponsorConsentAndPublication() {
        QFETCH(QString, scenario);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Tracks server(video_, audio_);
        QVERIFY(server.listen(QHostAddress::LocalHost));
        Store store(temp.filePath("store"));
        store.setSetting("downloadNotifications", false);
        store.setSetting("sponsorBlock", true);
        store.setSetting("downloadRemoveSponsors", scenario != "off" && scenario != "per request");
        if (scenario == "malformed")
            store.setSetting("downloadRemoveSponsors", QString("true"));
        store.setSetting(
            "sponsorBlockPolicies",
            QVariantMap{{"sponsor", scenario == "prompt" ? "prompt" : "skip"}, {"music_offtopic", "off"}});
        if (scenario == "restricted resolution")
            store.setSetting("downloadRemoveSponsors", false);
        if (scenario == "incognito")
            store.setSetting("incognito", true);
        auto song = taggedItem();
        song.kind = Kind::Song;
        song.isPublic = true;
        song.instanceId = "fixture";
        if (scenario == "private")
            song.extra["authenticated"] = true;
        App app(store);
        Downloads downloads(app);
        QSignalSpy requests(&app, &App::resolveRequested);
        QJsonObject publication;
        connect(&store, &Store::collectionChanged, &downloads, [&](const QString &collection) {
            if (collection != "downloads")
                return;
            const QDir directory(store.profileDir() + "/downloads");
            const auto records = directory.entryList({"*.pending"});
            if (records.size() == 1)
                publication = QJsonDocument::fromJson(contents(directory.filePath(records.first()))).object();
        });
        if (scenario == "per request") {
            auto current = song;
            current.id = "12345678901";
            app.enqueue({current, song});
            QVERIFY(downloads.enqueueUpcoming(store.profileId(), {song}, "original", MusicQuality::Highest,
                                              false, true));
        } else {
            downloads.enqueue(song);
        }
        QTRY_COMPARE(requests.size(), 1);
        const auto first = requests.first();
        auto source = server.source();
        source.url = source.audioUrl;
        source.audioUrl.clear();
        source.item = first.at(1).value<MediaItem>();
        const bool expected = scenario != "private" && scenario != "incognito" && scenario != "off" &&
                              scenario != "prompt" && scenario != "malformed" &&
                              scenario != "restricted resolution";
        if (scenario == "restricted resolution")
            source.item.extra["private"] = true;
        QCOMPARE(source.item.extra.contains("downloadSponsorCategories"), expected);
        QCOMPARE(source.item.extra.value("downloadSponsorExplicit").toBool(), scenario == "per request");
        if (expected)
            QCOMPARE(source.item.extra.value("downloadSponsorCategories").toArray(), QJsonArray{"sponsor"});
        const auto cuts =
            QJsonArray{QJsonObject{{"category", "sponsor"}, {"startMs", 1000}, {"endMs", 2000}}};
        if (scenario != "unchecked")
            source.extra["downloadSponsorSegments"] = scenario == "none" ? QJsonArray{} : cuts;
        if (scenario == "revoked")
            store.setSetting("sponsorBlock", false);
        bool stopped = false;
        if (scenario == "disabled while converting" || scenario == "retry verified" ||
            scenario == "retry changed") {
            connect(&downloads, &Downloads::dataChanged, &app, [&] {
                if (!stopped && downloads.state(0) == State::Muxing) {
                    stopped = true;
                    store.setSetting("sponsorBlock", false);
                }
            });
        }
        emit app.resolved(first.first().toULongLong(), source);
        if (scenario == "unchecked" || scenario == "revoked") {
            QCOMPARE(downloads.state(0), scenario == "unchecked" ? State::Failed : State::Paused);
            QVERIFY(server.paths.isEmpty());
            QCOMPARE(store.count("downloads"), 0);
            return;
        }
        if (scenario == "disabled while converting" || scenario == "retry verified" ||
            scenario == "retry changed") {
            QTRY_VERIFY(stopped);
            QVERIFY(QThreadPool::globalInstance()->waitForDone(10000));
            QCoreApplication::processEvents();
            QCOMPARE(downloads.state(0), State::Paused);
            QCOMPARE(store.count("downloads"), 0);
            const QDir parts(store.profileDir() + "/downloads");
            const auto staged = parts.entryList({"*.part"});
            QCOMPARE(staged.size(), 1);
            QCOMPARE(contents(parts.filePath(staged.first())), audio_);
            if (scenario == "disabled while converting")
                return;
            store.setSetting("sponsorBlock", true);
            downloads.togglePaused(0);
            QTRY_COMPARE(requests.size(), 2);
            if (scenario == "retry changed")
                source.formats.last().size += 1;
            emit app.resolved(requests.last().first().toULongLong(), source);
        }
        QTRY_COMPARE(downloads.state(0), State::Ready);
        QCOMPARE(server.paths.count("/lease-1/audio"), scenario == "retry changed" ? 2 : 1);
        QCOMPARE(server.paths.size(), server.paths.count("/lease-1/audio"));
        const auto saved = downloads.media(0);
        if (scenario == "restricted resolution") {
            QVERIFY(!saved.isPublic);
            QVERIFY(!saved.extra.value("isListed").toBool(true));
        }
        const bool edited = expected && scenario != "none";
        QCOMPARE(saved.extra.value("sponsorSegmentsRemoved").toBool(), edited);
        const auto lookup = PlaybackSources::forApp(app).download;
        QVERIFY(lookup(saved));
        QCOMPARE(bool(lookup(song)), !edited);
        if (edited) {
            QVERIFY(publication.value("finalizing").toBool());
            QCOMPARE(publication.value("sourceExtension").toString(), QString("m4a"));
            QCOMPARE(publication.value("sourceDurationMs").toInteger(), song.durationMs);
            auto stale = saved;
            stale.extra.remove("sponsorSegmentsRemoved");
            QVERIFY(!lookup(stale));
            stale = saved;
            stale.extra["sponsorEditId"] = "previous-export";
            QVERIFY(!lookup(stale));
            stale = saved;
            stale.durationMs = song.durationMs;
            QVERIFY(!lookup(stale));
            auto automatic = song;
            automatic.extra["sponsorSegmentsRemoved"] = true;
            automatic.durationMs = saved.durationMs;
            QVERIFY(!lookup(automatic));
        }
        const auto path = saved.url.toLocalFile();
        if (edited) {
            const auto result = inspectMedia(path);
            verifyAudioTags(result);
            QVERIFY(qAbs(saved.durationMs - 3000) <= 150);
            const auto seconds = result["format"].toObject().value("duration").toString().toDouble();
            QVERIFY(qAbs(seconds - 3) <= 0.15);
        } else {
            QCOMPARE(contents(path), audio_);
        }
        QCOMPARE(contents(fixtures_.filePath("audio.mp4")), audio_);
    }

    void retryOriginalAfterInterruptedEditedPublication() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.filePath("store"));
        store.setSetting("downloadNotifications", false);
        auto song = videoItem();
        song.kind = Kind::Song;
        song.isPublic = true;
        song.durationMs = 3000;
        const QDir directory(store.profileDir() + "/downloads");
        QVERIFY(directory.mkpath("."));
        const auto hash = QCryptographicHash::hash(song.key().toUtf8(), QCryptographicHash::Sha256).toHex();
        const auto stem = directory.filePath(QString::fromLatin1(hash));
        const auto original = fixtures_.filePath("audio.webm");
        const auto sourceBytes = QFileInfo(original).size();
        QVERIFY(sourceBytes > 0);
        QVERIFY(QFile::copy(original, stem + ".part"));
        const QJsonObject marker{{"item", song.toJson()},
                                 {"format", "original"},
                                 {"finalizing", true},
                                 {"removeSponsors", true},
                                 {"edited", true},
                                 {"extension", "ogg"},
                                 {"total", sourceBytes * 3 / 4},
                                 {"sourceExtension", "webm"},
                                 {"sourceDurationMs", 4000},
                                 {"audioBytes", sourceBytes}};
        const auto bytes = QJsonDocument(marker).toJson();
        QFile pending(stem + ".pending");
        QVERIFY(pending.open(QIODevice::WriteOnly | QIODevice::NewOnly));
        QCOMPARE(pending.write(bytes), bytes.size());
        pending.close();

        App app(store);
        QSignalSpy requests(&app, &App::resolveRequested);
        Downloads downloads(app);
        QCOMPARE(downloads.state(0), State::Paused);
        QVERIFY(downloads.canRetryWithoutSponsorBlock(0));
        downloads.retryWithoutSponsorBlock(0);
        QCOMPARE(downloads.state(0), State::Ready);
        QVERIFY(requests.isEmpty());
        const auto saved = downloads.media(0);
        QCOMPARE(saved.url.toLocalFile(), stem + ".webm");
        QCOMPARE(saved.durationMs, 4000);
        QCOMPARE(contents(saved.url.toLocalFile()), contents(original));
        QVERIFY(!saved.extra.contains("sponsorSegmentsRemoved"));
        QVERIFY(!saved.extra.contains("sponsorEditId"));
        QVERIFY(!pending.exists());
        QVERIFY(!QFile::exists(stem + ".part"));
        QVERIFY(!QFile::exists(stem + ".ogg"));
    }

    void retryWithoutSponsorBlockResumesPartialAudio() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Tracks server(video_, audio_);
        QVERIFY(server.listen(QHostAddress::LocalHost));
        Store store(temp.filePath("store"));
        store.setSetting("downloadNotifications", false);
        store.setSetting("sponsorBlock", true);
        store.setSetting("downloadRemoveSponsors", true);
        App app(store);
        Downloads downloads(app);
        QSignalSpy requests(&app, &App::resolveRequested);
        auto song = taggedItem();
        song.kind = Kind::Song;
        song.isPublic = true;
        song.instanceId = "fixture";
        const auto resolve = [&](bool edit) {
            auto source = server.source();
            source.url = source.audioUrl;
            source.audioUrl.clear();
            source.item = requests.last().at(1).value<MediaItem>();
            QCOMPARE(source.item.extra.contains("downloadSponsorCategories"), edit);
            if (edit)
                source.extra["downloadSponsorSegments"] = QJsonArray{};
            emit app.resolved(requests.last().first().toULongLong(), source);
        };
        server.holdAudio = true;
        downloads.enqueue(song);
        QTRY_COMPARE(requests.size(), 1);
        resolve(true);
        const QDir directory(store.profileDir() + "/downloads");
        QTRY_COMPARE(directory.entryList({"*.part"}).size(), 1);
        const auto audioPath = directory.filePath(directory.entryList({"*.part"}).first());
        QTRY_COMPARE(QFileInfo(audioPath).size(), partialBytes);
        downloads.togglePaused(0);
        QCOMPARE(downloads.state(0), State::Paused);
        server.holdAudio = false;
        downloads.retryWithoutSponsorBlock(0);
        QTRY_COMPARE(requests.size(), 2);
        resolve(false);
        QTRY_COMPARE(downloads.state(0), State::Ready);
        QCOMPARE(server.paths.size(), 2);
        QVERIFY(
            server.lastRequest.contains("\r\nrange: bytes=" + QByteArray::number(partialBytes) + "-\r\n"));
        QVERIFY(server.lastRequest.contains("\r\nif-range: \"audio-v1\"\r\n"));
        QCOMPARE(contents(downloads.media(0).url.toLocalFile()), audio_);
    }

    void musicPreferenceConvertsSelectedTrack() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Tracks server(video_, contents(fixtures_.filePath("silent.m4a")));
        QVERIFY(server.listen(QHostAddress::LocalHost));
        Store store(temp.filePath("store"));
        store.setSetting("downloadNotifications", false);
        store.setSetting("downloadMusicFormat", "mp3");
        store.setSetting("downloadMusicQuality", int(MusicQuality::DataSaver));
        store.setSetting("downloadVideoMode", int(Mode::AudioOnly));
        App app(store);
        Downloads downloads(app);
        auto source = server.source();
        source.url = source.audioUrl;
        source.audioUrl.clear();
        QSignalSpy requests(&app, &App::resolveRequested);
        emit app.downloadRequested(taggedItem());
        QTRY_COMPARE(requests.size(), 1);
        const auto args = requests.first();
        source.item = args.at(1).value<MediaItem>();
        QCOMPARE(source.item.extra.value("downloadAudioKbps").toInt(), 64);
        QVERIFY(args.at(2).toBool() && args.at(3).toBool());
        emit app.resolved(args.first().toULongLong(), source);
        QTRY_COMPARE(downloads.state(0), State::Ready);
        QCOMPARE(server.paths, QList<QByteArray>{"/lease-1/audio"});
        const auto path = downloads.media(0).url.toLocalFile();
        QCOMPARE(QFileInfo(path).suffix(), QString("mp3"));
        const auto saved = inspectMedia(path);
        verifyAudioTags(saved);
        const auto streams = saved["streams"].toArray();
        QCOMPARE(streams.size(), 1);
        QCOMPARE(streams.first().toObject()["codec_name"].toString(), QString("mp3"));
        QCOMPARE(streams.first().toObject()["bit_rate"].toString().toInt(), 64000);
        const auto original = contents(path);
        const auto copy = temp.filePath("Copy.mp3");
        downloads.exportMedia(0, copy);
        QTRY_COMPARE(contents(copy), original);
        const auto exported = temp.filePath("Export.m4a");
        downloads.exportMedia(0, exported);
        QTRY_VERIFY(QFileInfo(exported).size() > 0);
        const auto converted = inspectMedia(exported);
        verifyAudioTags(converted);
        QCOMPARE(converted["streams"].toArray().first().toObject()["codec_name"].toString(), QString("aac"));
        QCOMPARE(contents(path), original);

        QFile existing(temp.filePath("Existing.m4a"));
        QVERIFY(existing.open(QFile::WriteOnly));
        QCOMPARE(existing.write("preserve"), 8);
        existing.close();
        const auto other = store.addProfile("Other");
        downloads.exportMedia(0, existing.fileName());
        QCOMPARE(contents(existing.fileName()), QByteArray("preserve"));
        const auto cancelled = temp.filePath("Cancelled.m4a");
        downloads.exportMedia(0, cancelled);
        QVERIFY(store.switchProfile(other));
        QVERIFY(QThreadPool::globalInstance()->waitForDone(10000));
        QCoreApplication::processEvents();
        QVERIFY(!QFileInfo::exists(cancelled));
        QCOMPARE(contents(existing.fileName()), QByteArray("preserve"));
        QCOMPARE(contents(path), original);
    }

    void offlineAfterRestart_data() {
        QTest::addColumn<bool>("smaller");
        QTest::newRow("preferred pair") << false;
        QTest::newRow("smallest video and fallback audio") << true;
    }

    void offlineAfterRestart() {
        QFETCH(bool, smaller);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Tracks server(video_, audio_);
        QVERIFY(server.listen(QHostAddress::LocalHost));
        const auto root = temp.filePath("store");
        QUrl saved;
        {
            Store store(root);
            store.setSetting("downloadNotifications", false);
            store.setSetting("downloadVideoMode", int(smaller ? Mode::Smaller : Mode::Best));
            App app(store);
            Downloads downloads(app);
            auto source = server.source();
            if (smaller)
                source.audioUrl.clear();
            startDownload(app, downloads, std::move(source));
            QTRY_COMPARE(downloads.state(0), State::Ready);
            const QList<QByteArray> expected{smaller ? "/lease-1/low" : "/lease-1/high", "/lease-1/audio"};
            QCOMPARE(server.paths, expected);
            QVERIFY(server.lease.expired());
            QCOMPARE(store.count("downloads"), 1);
            const auto item = downloads.media(0);
            verifyMux(item);
            saved = item.url;
            const QFileInfo file(saved.toLocalFile());
            QTRY_COMPARE(entries(file.dir()), QStringList{file.fileName()});
        }
        server.close();
        Store store(root);
        App app(store);
        Downloads downloads(app);
        QCOMPARE(downloads.rowCount(), 1);
        QCOMPARE(downloads.media(0).url, saved);
        QSignalSpy network(&app, &App::resolveRequested);
        QSignalSpy playback(&app, &App::playRequested);
        app.play(videoItem());
        QTRY_COMPARE(playback.size(), 1);
        QCOMPARE(playback.first().first().value<Source>().url, saved);
        QVERIFY(network.isEmpty());
        app.stop();
        downloads.remove(0);
        QCOMPARE(store.count("downloads"), 0);
        QVERIFY(entries(QFileInfo(saved.toLocalFile()).dir()).isEmpty());
    }

    void interruptedAudio_data() {
        QTest::addColumn<bool>("changed");
        QTest::newRow("paused, new lease") << false;
        QTest::newRow("interrupted, changed audio language") << true;
    }

    void interruptedAudio() {
        QFETCH(bool, changed);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Tracks server(video_, audio_);
        QVERIFY(server.listen(QHostAddress::LocalHost));
        server.holdAudio = true;
        const auto root = temp.filePath("store");
        {
            Store store(root);
            store.setSetting("downloadNotifications", false);
            App app(store);
            Downloads downloads(app);
            startDownload(app, downloads, server.source());
            QTRY_COMPARE(server.paths.size(), 2);
            const QDir directory(store.profileDir() + "/downloads");
            QTRY_COMPARE(directory.entryList({"*.audio.part"}).size(), 1);
            const auto audioPath = directory.filePath(directory.entryList({"*.audio.part"}).first());
            QTRY_COMPARE(QFileInfo(audioPath).size(), partialBytes);
            QVERIFY(!server.lease.expired());
            if (!changed) {
                downloads.togglePaused(0);
                QCOMPARE(downloads.state(0), State::Paused);
            }
            QCOMPARE(contents(audioPath), audio_.left(partialBytes));
            QCOMPARE(store.count("downloads"), 0);
            const auto files = directory.entryList({"*.pending"});
            QCOMPARE(files.size(), 1);
            const auto pending = contents(directory.filePath(files.first()));
            QVERIFY(!pending.isEmpty());
            QVERIFY(!pending.contains("lease-1"));
            QVERIFY(!pending.contains("127.0.0.1"));
        }
        QVERIFY(server.lease.expired());
        server.holdAudio = false;
        Store store(root);
        App app(store);
        Downloads downloads(app);
        QCOMPARE(downloads.rowCount(), 1);
        QCOMPARE(downloads.state(0), State::Paused);
        auto source = server.source();
        if (changed)
            source.formats.last().language = "fr";
        startDownload(app, downloads, std::move(source));
        QTRY_COMPARE(downloads.state(0), State::Ready);
        QList<QByteArray> expected{"/lease-1/high", "/lease-1/audio"};
        if (changed)
            expected.append("/lease-2/high");
        expected.append("/lease-2/audio");
        QCOMPARE(server.paths, expected);
        if (changed) {
            QVERIFY(!server.lastRequest.contains("\r\nrange:"));
            QVERIFY(!server.lastRequest.contains("\r\nif-range:"));
        } else {
            QVERIFY(server.lastRequest.contains("\r\nrange: bytes=" + QByteArray::number(partialBytes) +
                                                "-\r\n"));
            QVERIFY(server.lastRequest.contains("\r\nif-range: \"audio-v1\"\r\n"));
        }
        verifyMux(downloads.media(0));
    }

    void rejectedPair_data() {
        QTest::addColumn<QString>("invalid");
        for (const auto *condition :
             {"missing", "unmatched", "different port", "headers", "query", "unleased", "not audio"})
            QTest::newRow(condition) << QString(condition);
    }

    void rejectedPair() {
        QFETCH(QString, invalid);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Tracks server(video_, audio_);
        QVERIFY(server.listen(QHostAddress::LocalHost));
        Tracks other(video_, audio_);
        QVERIFY(other.listen(QHostAddress::LocalHost));
        Store store(temp.filePath("store"));
        App app(store);
        Downloads downloads(app);
        auto source = server.source();
        auto &audio = source.formats.last();
        if (invalid == "missing") {
            source.formats.removeLast();
            source.audioUrl.clear();
        } else if (invalid == "unmatched") {
            source.audioUrl.setPath("/not-advertised");
        } else if (invalid == "different port") {
            audio.url.setPort(other.serverPort());
            source.audioUrl = audio.url;
        } else if (invalid == "headers") {
            audio.headers.insert("X-Test", "header");
        } else if (invalid == "query") {
            audio.url.setQuery("test=1");
            source.audioUrl = audio.url;
        } else if (invalid == "unleased") {
            source.lease.reset();
        } else {
            audio.mime = "video/mp4";
        }
        startDownload(app, downloads, std::move(source));
        QTRY_COMPARE(downloads.state(0), State::Failed);
        QVERIFY(server.paths.isEmpty());
        QVERIFY(other.paths.isEmpty());
        QCOMPARE(store.count("downloads"), 0);
        downloads.remove(0);
        QVERIFY(entries(QDir(store.profileDir() + "/downloads")).isEmpty());
    }

    void interruptMux_data() {
        QTest::addColumn<QString>("action");
        QTest::newRow("pause and remux locally") << QString("pause");
        QTest::newRow("remove while worker is active") << QString("remove");
        QTest::newRow("switch profile during mux") << QString("switch");
    }

    void interruptMux() {
        QFETCH(QString, action);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Tracks server(video_, audio_);
        QVERIFY(server.listen(QHostAddress::LocalHost));
        Store store(temp.filePath("store"));
        store.setSetting("downloadNotifications", false);
        App app(store);
        Downloads downloads(app);
        const QDir directory(store.profileDir() + "/downloads");
        const auto profile = store.profileId();
        const auto other = store.addProfile("Other");
        bool interrupted = false;
        connect(&downloads, &Downloads::dataChanged, &downloads, [&] {
            if (interrupted || downloads.state(0) != State::Muxing)
                return;
            interrupted = true;
            if (action == "remove")
                downloads.remove(0);
            else if (action == "switch")
                QVERIFY(store.switchProfile(other));
            else
                downloads.togglePaused(0);
        });
        startDownload(app, downloads, server.source());
        QTRY_VERIFY(interrupted);
        QCOMPARE(store.count("downloads"), 0);
        QVERIFY(server.lease.expired());
        if (action == "switch") {
            QCOMPARE(store.profileId(), other);
            QCOMPARE(downloads.rowCount(), 0);
            QTRY_VERIFY(directory.entryList({".mux-*"}, QDir::Hidden | QDir::Dirs).isEmpty());
            QVERIFY(entries(QDir(store.profileDir() + "/downloads")).isEmpty());
            QCOMPARE(store.count("downloads"), 0);
            QVERIFY(store.switchProfile(profile));
            QCOMPARE(downloads.rowCount(), 1);
        }
        if (action != "remove") {
            QCOMPARE(downloads.state(0), State::Paused);
            QCOMPARE(directory.entryList({"*.part"}).size(), 2);
            QSignalSpy resolve(&app, &App::resolveRequested);
            server.close();
            downloads.togglePaused(0);
            QTRY_COMPARE(downloads.state(0), State::Ready);
            QVERIFY(resolve.isEmpty());
            verifyMux(downloads.media(0));
            downloads.remove(0);
        }
        QTRY_VERIFY(entries(directory).isEmpty());
        QCOMPARE(downloads.rowCount(), 0);
        QCOMPARE(store.count("downloads"), 0);
        QCOMPARE(server.paths.size(), 2);
    }

    void switchProfileWhileSaving() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Tracks server(video_, audio_);
        QVERIFY(server.listen(QHostAddress::LocalHost));
        Store store(temp.filePath("store"));
        const auto profile = store.profileId();
        const auto other = store.addProfile("Other");
        store.setSetting("downloadNotifications", false);
        App app(store);
        Downloads downloads(app);
        connect(&store, &Store::collectionChanged, &downloads, [&](const QString &collection) {
            if (collection == "downloads" && store.profileId() == profile)
                QVERIFY(store.switchProfile(other));
        });
        startDownload(app, downloads, server.source());
        QTRY_COMPARE(store.profileId(), other);
        QCOMPARE(downloads.rowCount(), 0);
        QCOMPARE(store.count("downloads"), 0);
        QVERIFY(entries(QDir(store.profileDir() + "/downloads")).isEmpty());
        QVERIFY(store.switchProfile(profile));
        QCOMPARE(downloads.rowCount(), 1);
        QCOMPARE(downloads.state(0), State::Ready);
        verifyMux(downloads.media(0));
        QTRY_COMPARE(entries(QDir(store.profileDir() + "/downloads")).size(), 1);
    }

    void cleanupAfterInterruptedPublication() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Tracks server(video_, audio_);
        QVERIFY(server.listen(QHostAddress::LocalHost));
        Store store(temp.filePath("store"));
        store.setSetting("downloadNotifications", false);
        App app(store);
        const QDir directory(store.profileDir() + "/downloads");
        QString pending;
        QByteArray record;
        MediaItem saved;
        {
            Downloads downloads(app);
            connect(&store, &Store::collectionChanged, &downloads, [&](const QString &collection) {
                if (collection != "downloads")
                    return;
                const auto files = directory.entryList({"*.pending"});
                QCOMPARE(files.size(), 1);
                pending = directory.filePath(files.first());
                record = contents(pending);
            });
            startDownload(app, downloads, server.source());
            QTRY_COMPARE(downloads.state(0), State::Ready);
            saved = downloads.media(0);
            QVERIFY(QJsonDocument::fromJson(record).object()["finalizing"].toBool());
            QTRY_COMPARE(entries(directory).size(), 1);
        }
        QFile interrupted(pending);
        QVERIFY(interrupted.open(QIODevice::WriteOnly | QIODevice::NewOnly));
        QCOMPARE(interrupted.write(record), record.size());
        interrupted.close();
        const auto stem = directory.filePath(QFileInfo(pending).completeBaseName());
        QVERIFY(QFile::copy(fixtures_.filePath("video.mp4"), stem + ".part"));
        QVERIFY(QFile::copy(fixtures_.filePath("audio.mp4"), stem + ".audio.part"));
        const QDir active(directory.filePath(".mux-active"));
        QVERIFY(active.mkpath("."));
        QLockFile lock(active.filePath(".videre-mux.lock"));
        QVERIFY(lock.tryLock(0));
        const auto staged = active.filePath("combined.mkv");
        QVERIFY(QFile::copy(saved.url.toLocalFile(), staged));
        Downloads recovered(app);
        QCOMPARE(recovered.rowCount(), 1);
        QCOMPARE(recovered.media(0).url, saved.url);
        QCOMPARE(contents(staged), contents(saved.url.toLocalFile()));
        QCOMPARE(entries(directory).size(), 2);
        QVERIFY(!QFile::exists(pending));
        QVERIFY(!QFile::exists(stem + ".part"));
        QVERIFY(!QFile::exists(stem + ".audio.part"));
    }

    void failedMuxCanRetry() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Tracks broken(video_, "invalid MP4");
        QVERIFY(broken.listen(QHostAddress::LocalHost));
        Store store(temp.filePath("store"));
        store.setSetting("downloadNotifications", false);
        App app(store);
        Downloads downloads(app);
        const QDir directory(store.profileDir() + "/downloads");
        startDownload(app, downloads, broken.source());
        QTRY_COMPARE(downloads.state(0), State::Failed);
        QCOMPARE(broken.paths.size(), 2);
        QCOMPARE(store.count("downloads"), 0);
        QVERIFY(downloads.media(0).url.isEmpty());
        QTRY_COMPARE(entries(directory).size(), 1);
        QVERIFY(entries(directory).first().endsWith(".pending"));
        Tracks replacement(video_, audio_);
        QVERIFY(replacement.listen(QHostAddress::LocalHost));
        startDownload(app, downloads, replacement.source());
        QTRY_COMPARE(downloads.state(0), State::Ready);
        QCOMPARE(replacement.paths.size(), 2);
        verifyMux(downloads.media(0));
    }

    void localMuxFailureDoesNotPublish() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        const auto video = fixtures_.filePath("video.mp4");
        const auto audio = fixtures_.filePath("audio.mp4");
        const auto output = temp.filePath("output.mkv");
        std::atomic_bool cancelled = true;
        bool retryLocal = true;
        QVERIFY(!muxDownload(video, audio, output, cancelled, &retryLocal).isEmpty());
        QVERIFY(!retryLocal);
        QVERIFY(!QFile::exists(output));
        cancelled = false;
        QVERIFY(!muxDownload(audio, audio, output, cancelled, &retryLocal).isEmpty());
        QVERIFY(!retryLocal);
        QVERIFY(!QFile::exists(output));
        QVERIFY(QFile::copy(video, output));
        QVERIFY(!muxDownload(video, audio, output, cancelled, &retryLocal).isEmpty());
        QVERIFY(retryLocal);
        QCOMPARE(contents(output), video_);
    }

    void mixedContainers() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        const auto output = temp.filePath("output.mkv");
        const std::atomic_bool cancelled = false;
        bool retryLocal = true;
        QCOMPARE(muxDownload(fixtures_.filePath("video.mp4"), fixtures_.filePath("audio.webm"), output,
                             cancelled, &retryLocal),
                 QString{});
        QVERIFY(!retryLocal);
        verifyStreams(output, "opus");
    }
};

QTEST_MAIN(AdaptiveDownloadsTest)

#include "adaptive_downloads_test.moc"
