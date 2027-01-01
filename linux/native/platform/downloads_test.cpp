#include "platform/downloads.h"
#include "core/sources.h"

#include <QComboBox>
#include <QCryptographicHash>
#include <QFileDialog>
#include <QHostAddress>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QPushButton>
#include <QSqlQuery>
#include <QTableView>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QTimer>
#include <QtTest>
#include <cstring>
#include <limits>

using namespace videre;

namespace {

QByteArray contents(const QString &path) {
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray{};
}

QByteArray silentWav() {
    return QByteArray::fromHex("524946462800000057415645666d74201000000001000100401f0000803e000"
                               "002001000646174610400000000000000");
}

class Reply final : public QNetworkReply {
public:
    Reply(int status, QByteArray body, QByteArray type, Headers headers = {}) : body_(std::move(body)) {
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
        setRawHeader("Content-Type", type);
        for (auto it = headers.cbegin(); it != headers.cend(); ++it)
            setRawHeader(it.key(), it.value());
        open(QIODevice::ReadOnly);
        setFinished(true);
    }

    void abort() override {}
    qint64 bytesAvailable() const override { return body_.size() + QIODevice::bytesAvailable(); }

    qint64 readData(char *data, qint64 size) override {
        const auto count = qMin<qint64>(body_.size(), size);
        std::memcpy(data, body_.constData(), count);
        body_.remove(0, count);
        return count;
    }

private:
    QByteArray body_;
};

MediaItem video() {
    MediaItem item;
    item.kind = Kind::Video;
    item.title = "Test video";
    item.id = "abcdefghijk";
    return item;
}

Source progressiveSource(QTcpServer &server, const MediaItem &item, const QByteArray &bytes) {
    QObject::connect(&server, &QTcpServer::newConnection, &server, [&server, bytes] {
        auto *socket = server.nextPendingConnection();
        QObject::connect(socket, &QTcpSocket::readyRead, socket, [socket, bytes, headers = QByteArray{}]() mutable {
            headers += socket->readAll();
            if (!headers.contains("\r\n\r\n"))
                return;
            socket->write("HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Length: " +
                          QByteArray::number(bytes.size()) + "\r\nConnection: close\r\n\r\n" + bytes);
            socket->disconnectFromHost();
        });
    });
    Source source;
    source.item = item;
    source.lease = std::make_shared<int>(1);
    source.url = QUrl(QString("http://127.0.0.1:%1/media").arg(server.serverPort()));
    return source;
}

}

class DownloadsTest : public QObject {
    Q_OBJECT

    enum class CopyProblem { Missing, Truncated, MissingImport, Temporary };

private slots:
    void profileQuota_data() {
        QTest::addColumn<bool>("declared");
        QTest::addColumn<bool>("resume");
        QTest::addColumn<bool>("fits");
        QTest::newRow("declared too large") << true << false << false;
        QTest::newRow("undeclared too large") << false << false << false;
        QTest::newRow("full size on resume") << true << true << false;
        QTest::newRow("declared exact") << true << false << true;
        QTest::newRow("undeclared exact") << false << false << true;
        QTest::newRow("resume exact") << true << true << true;
    }

    void profileQuota() {
        QFETCH(bool, declared);
        QFETCH(bool, resume);
        QFETCH(bool, fits);
        QTemporaryDir temp;
        QFile file(temp.filePath("quota.part"));
        QVERIFY(file.open(QFile::WriteOnly));
        QCOMPARE(file.write("abc"), 3);
        file.close();
        DownloadProgress previous{3, 6, 0, "\"tag\"", "mp4"};
        previous.maximumBytes = fits ? 6 : 5;
        DownloadTransfer transfer(file.fileName(), previous, this);
        QSignalSpy completed(&transfer, &DownloadTransfer::finished);
        Headers headers;
        if (declared)
            headers["Content-Length"] = resume ? "3" : "6";
        if (resume)
            headers["Content-Range"] = "bytes 3-5/6";
        transfer.start(new Reply(resume ? 206 : 200, resume ? "def" : "abcdef", "video/mp4", headers));
        QCOMPARE(completed.size(), 1);
        const auto error = completed.first().first().toString();
        if (fits) {
            QVERIFY2(error.isEmpty(), qPrintable(error));
            QCOMPARE(contents(file.fileName()), QByteArray("abcdef"));
        } else {
            QVERIFY2(error.contains("storage limit"), qPrintable(error));
            QCOMPARE(contents(file.fileName()), declared ? QByteArray("abc") : QByteArray{});
            if (declared)
                QCOMPARE(transfer.progress().etag, previous.etag);
        }
    }

    void episodeCapAppliesOnlyToNewEpisodeJobs() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.path());
        Items saved;
        for (int i = 0; i < 1000; ++i) {
            MediaItem item;
            item.kind = Kind::Episode;
            item.id = QString::number(i);
            saved.append(item);
        }
        store.replace("downloadQueue", saved);
        App app(store);
        Downloads model(app);
        QCOMPARE(model.rowCount(), 1000);
        QSignalSpy notices(&app, &App::notification);
        auto episode = saved.front();
        episode.id = "extra";
        model.enqueue(episode);
        QCOMPARE(model.rowCount(), 1000);
        QVERIFY(!notices.isEmpty());
        QVERIFY(notices.last().first().toString().contains("1000"));
        model.enqueue(video());
        QCOMPARE(model.rowCount(), 1001);
        QCOMPARE(store.count("downloadQueue"), 1001);
    }

    void preflightPreservesExistingPartialAndValidator_data() {
        QTest::addColumn<bool>("episode");
        QTest::newRow("visible free space") << false;
        QTest::newRow("episode size limit") << true;
    }

    void preflightPreservesExistingPartialAndValidator() {
        QFETCH(bool, episode);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        QFile file(temp.filePath("transfer.part"));
        QVERIFY(file.open(QFile::WriteOnly));
        QCOMPARE(file.write("abc"), 3);
        file.close();
        DownloadProgress old{3, 6, 0, "\"original\"", "mp4"};
        if (episode)
            old.content = DownloadProgress::Content::VideoEpisode;
        DownloadTransfer transfer(file.fileName(), old, this);
        QSignalSpy opened(&transfer, &DownloadTransfer::opened);
        QSignalSpy done(&transfer, &DownloadTransfer::finished);
        const auto size = QByteArray::number(std::numeric_limits<qint64>::max());
        transfer.start(new Reply(200, "new", "video/mp4", {{"Content-Length", size}, {"ETag", "\"new\""}}));
        QCOMPARE(done.size(), 1);
        QVERIFY(!done.first().first().toString().isEmpty());
        QCOMPARE(opened.size(), 0);
        QCOMPARE(contents(file.fileName()), QByteArray("abc"));
        DownloadTransfer retry(file.fileName(), transfer.progress(), this);
        QNetworkRequest request;
        retry.configureRequest(request);
        QCOMPARE(request.rawHeader("If-Range"), QByteArray("\"original\""));
        QCOMPARE(request.rawHeader("Range"), QByteArray("bytes=3-"));
    }

    void trackTypeMatchesExplicitMp4Hint() {
        using Content = DownloadProgress::Content;
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        for (auto type : {Content::AudioTrack, Content::VideoTrack}) {
            for (const auto *suffix : {"m4a", "mp4"}) {
                DownloadProgress progress;
                progress.content = type;
                progress.extension = suffix;
                const bool matches = (type == Content::AudioTrack) == (progress.extension == "m4a");
                DownloadTransfer transfer(temp.filePath("track.part"), progress, this);
                QSignalSpy done(&transfer, &DownloadTransfer::finished);
                transfer.start(new Reply(200, "abc", "application/mp4", {{"Content-Length", "3"}}));
                QCOMPARE(done.size(), 1);
                QCOMPARE(done.first().first().toString().isEmpty(), matches);
            }
        }
    }

    void invalidResponses_data() {
        QTest::addColumn<int>("status");
        QTest::addColumn<QByteArray>("type");
        QTest::addColumn<QByteArray>("range");
        QTest::addColumn<QByteArray>("tag");
        QTest::newRow("range offset")
            << 206 << QByteArray("video/mp4") << QByteArray("bytes 1-5/6") << QByteArray("\"old\"");
        QTest::newRow("object changed")
            << 206 << QByteArray("video/mp4") << QByteArray("bytes 3-5/6") << QByteArray("\"new\"");
        QTest::newRow("incomplete range")
            << 206 << QByteArray("video/mp4") << QByteArray("bytes 3-4/6") << QByteArray("\"old\"");
        QTest::newRow("html response") << 200 << QByteArray("text/html") << QByteArray{} << QByteArray{};
        QTest::newRow("server error") << 503 << QByteArray("video/mp4") << QByteArray{} << QByteArray{};
    }

    void invalidResponses() {
        QFETCH(int, status);
        QFETCH(QByteArray, type);
        QFETCH(QByteArray, range);
        QFETCH(QByteArray, tag);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        QFile partial(temp.filePath("download.part"));
        QVERIFY(partial.open(QIODevice::WriteOnly));
        QCOMPARE(partial.write("abc"), 3);
        partial.close();
        DownloadProgress progress{3, 6, 0, "\"old\"", "mp4"};
        DownloadTransfer transfer(partial.fileName(), progress, this);
        QSignalSpy done(&transfer, &DownloadTransfer::finished);
        transfer.start(new Reply(status, "def", type, {{"Content-Range", range}, {"ETag", tag}}));
        QCOMPARE(done.size(), 1);
        QVERIFY(!done.first().first().toString().isEmpty());
        QCOMPARE(contents(partial.fileName()), QByteArray("abc"));
    }

    void publisherMediaAliases_data() {
        QTest::addColumn<QByteArray>("type");
        QTest::addColumn<QString>("suffix");
        QTest::newRow("aac plus") << QByteArray("audio/aacp") << QString("aac");
        QTest::newRow("aac") << QByteArray("audio/x-aac") << QString("aac");
        QTest::newRow("m4a") << QByteArray("AUDIO/M4A; codecs=mp4a.40.2") << QString("m4a");
        QTest::newRow("audiobook") << QByteArray("audio/m4b") << QString("m4b");
        QTest::newRow("wave") << QByteArray("audio/wave") << QString("wav");
        QTest::newRow("3gp") << QByteArray("audio/3gpp") << QString("3gp");
        QTest::newRow("3g2") << QByteArray("audio/3gpp2") << QString("3g2");
        QTest::newRow("m4v") << QByteArray("video/x-m4v") << QString("m4v");
        QTest::newRow("mp4") << QByteArray("application/mp4") << QString("mp4");
    }

    void publisherMediaAliases() {
        QFETCH(QByteArray, type);
        QFETCH(QString, suffix);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        const auto path = temp.filePath("episode.part");
        DownloadProgress progress;
        if (type == "application/mp4")
            progress.extension = "mp4";
        DownloadTransfer transfer(path, progress, this);
        QSignalSpy done(&transfer, &DownloadTransfer::finished);
        transfer.start(new Reply(200, "data", type, {{"Content-Length", "4"}}));
        QCOMPARE(done.size(), 1);
        QCOMPARE(done.first().first().toString(), QString{});
        QCOMPARE(transfer.progress().extension, suffix);
        QCOMPARE(contents(path), QByteArray("data"));
    }

    void episodeTransfersCheckTypeAndSize() {
        using Content = DownloadProgress::Content;
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        const auto path = temp.filePath("episode.part");
        const auto check = [&](Content content, const QByteArray &type, QString suffix, qint64 length,
                               bool opened) {
            DownloadProgress progress;
            progress.content = content;
            progress.extension = suffix;
            DownloadTransfer transfer(path, progress, this);
            QSignalSpy started(&transfer, &DownloadTransfer::opened);
            QSignalSpy done(&transfer, &DownloadTransfer::finished);
            transfer.start(new Reply(200, "media", type, {{"Content-Length", QByteArray::number(length)}}));
            QCOMPARE(started.size(), opened ? 1 : 0);
            QCOMPARE(done.size(), 1);
            QCOMPARE(done.first().first().toString().isEmpty(), opened && length == 5);
            if (opened)
                QCOMPARE(transfer.progress().extension, suffix);
        };
        constexpr qint64 gibibyte = 1024LL * 1024 * 1024;
        check(Content::AudioEpisode, "video/mp4", "m4a", 5, false);
        check(Content::VideoEpisode, "audio/m4a", "mp4", 5, false);
        check(Content::AudioEpisode, "application/mp4", {}, 5, false);
        check(Content::AudioEpisode, "application/mp4", "m4a", 5, true);
        check(Content::AudioEpisode, "audio/mpeg", "mp3", gibibyte, true);
        check(Content::VideoEpisode, "video/mp4", "mp4", gibibyte + 1, false);
        check(Content::Media, "video/mp4", "mp4", gibibyte + 1, true);
        DownloadProgress progress;
        progress.content = Content::AudioEpisode;
        progress.bytes = gibibyte - 2;
        QVERIFY(progress.canAppend(2));
        QVERIFY(!progress.canAppend(3));
    }

    void fullResponseReplacesPartial() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        QFile partial(temp.filePath("download.part"));
        QVERIFY(partial.open(QIODevice::WriteOnly));
        QCOMPARE(partial.write("abc"), 3);
        partial.close();
        DownloadProgress progress{3, 6, 0, "W/\"weak\"", "mp4"};
        DownloadTransfer transfer(partial.fileName(), progress, this);
        QNetworkRequest request;
        transfer.configureRequest(request);
        QVERIFY(!request.hasRawHeader("Range"));
        QSignalSpy done(&transfer, &DownloadTransfer::finished);
        transfer.start(new Reply(200, "new file", "video/mp4", {{"Content-Length", "8"}}));
        QCOMPARE(done.size(), 1);
        QCOMPARE(done.first().first().toString(), QString{});
        QCOMPARE(contents(partial.fileName()), QByteArray("new file"));
    }

    void restartResumesWithValidatorAndOfflineFile_data() {
        QTest::addColumn<int>("mode");
        QTest::addColumn<QByteArray>("target");
        QTest::newRow("best") << int(Downloads::VideoMode::Best) << QByteArray("/best");
        QTest::newRow("smaller") << int(Downloads::VideoMode::Smaller) << QByteArray("/small");
        QTest::newRow("audio") << int(Downloads::VideoMode::AudioOnly) << QByteArray("/audio");
    }

    void restartResumesWithValidatorAndOfflineFile() {
        QFETCH(int, mode);
        QFETCH(QByteArray, target);
        const bool audioOnly = mode == int(Downloads::VideoMode::AudioOnly);
        const auto mime = audioOnly ? QByteArray("audio/mp4") : QByteArray("video/mp4");
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        store.setSetting("downloadNotifications", false);
        store.setSetting("downloadVideoMode", mode);
        App app(store);
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        const QByteArray first(128 * 1024, 'x');
        const QByteArray last("completed");
        const auto length = QByteArray::number(first.size() + last.size());
        QList<QByteArray> requests;
        connect(&server, &QTcpServer::newConnection, this, [&] {
            auto *client = server.nextPendingConnection();
            connect(client, &QTcpSocket::readyRead, client, [&, client, buffer = QByteArray{}]() mutable {
                buffer += client->readAll();
                if (!buffer.contains("\r\n\r\n"))
                    return;
                requests.append(buffer);
                if (requests.size() == 1) {
                    client->write("HTTP/1.1 200 OK\r\nContent-Type: " + mime +
                                  "\r\nETag: "
                                  "\"version\"\r\nContent-Length: " +
                                  length + "\r\n\r\n" + first);
                } else {
                    client->write("HTTP/1.1 206 Partial Content\r\nContent-Type: " + mime +
                                  "\r\nETag: "
                                  "\"version\"\r\nContent-Length: " +
                                  QByteArray::number(last.size()) + "\r\nContent-Range: bytes " +
                                  QByteArray::number(first.size()) + "-" +
                                  QByteArray::number(first.size() + last.size() - 1) + "/" + length +
                                  "\r\n\r\n" + last);
                    client->disconnectFromHost();
                }
            });
        });
        std::weak_ptr<void> lease;
        connect(&app, &App::resolveRequested, this,
                [&](quint64 id, MediaItem item, bool audio, bool download) {
                    QVERIFY(download);
                    QCOMPARE(audio, audioOnly);
                    QCOMPARE(item.kind, Kind::Video);
                    QVERIFY(item.url.isEmpty());
                    Source source;
                    source.item = item;
                    const auto base = QString("http://127.0.0.1:%1/temporary-route").arg(server.serverPort());
                    Stream stream;
                    stream.url = QUrl(base + "/best");
                    stream.label = "720p";
                    stream.mime = "video/mp4";
                    source.formats.append(stream);
                    stream.url = QUrl(base + "/small");
                    stream.label = "360p";
                    source.formats.append(stream);
                    stream.url = QUrl(base + "/audio");
                    stream.audioOnly = true;
                    stream.mime = "audio/mp4";
                    stream.label = "128 kb/s";
                    source.formats.append(stream);
                    source.url = audioOnly ? stream.url : source.formats.first().url;
                    source.lease = std::make_shared<int>(1);
                    lease = source.lease;
                    QMetaObject::invokeMethod(
                        &app, [&, id, source] { emit app.resolved(id, source); }, Qt::QueuedConnection);
                });
        QDir directory(store.profileDir() + "/downloads");
        {
            Downloads downloads(app);
            emit app.downloadRequested(video());
            QTRY_COMPARE(requests.size(), 1);
            QVERIFY(requests.first().startsWith("GET /temporary-route" + target + " "));
            QTRY_COMPARE(directory.entryList({"*.part"}).size(), 1);
            QTRY_COMPARE(QFileInfo(directory.filePath(directory.entryList({"*.part"}).first())).size(),
                         first.size());
            QVERIFY(!lease.expired());
            QCOMPARE(store.count("downloads"), 0);
            const auto pending = contents(directory.filePath(directory.entryList({"*.pending"}).first()));
            QVERIFY(!pending.contains("temporary-route"));
        }
        QVERIFY(lease.expired());
        store.setSetting("downloadVideoMode", int(Downloads::VideoMode::Best));
        {
            Downloads downloads(app);
            QCOMPARE(downloads.rowCount(), 1);
            QCOMPARE(downloads.state(0), Downloads::State::Paused);
            downloads.togglePaused(0);
            QTRY_COMPARE(requests.size(), 2);
            QVERIFY(requests.last().startsWith("GET /temporary-route" + target + " "));
            QVERIFY(requests.last().toLower().contains("range: bytes=131072-"));
            QVERIFY(requests.last().toLower().contains("if-range: \"version\""));
            QTRY_COMPARE(downloads.state(0), Downloads::State::Ready);
            QCOMPARE(store.count("downloads"), 1);
            QVERIFY(lease.expired());
        }
        Downloads offline(app);
        QCOMPARE(offline.rowCount(), 1);
        const auto item = offline.media(0);
        QCOMPARE(item.id, video().id);
        QCOMPARE(item.kind, audioOnly ? Kind::Song : Kind::Video);
        QCOMPARE(QFileInfo(item.url.toLocalFile()).suffix(), audioOnly ? QString("m4a") : QString("mp4"));
        QVERIFY(item.extra.value("downloaded").toBool());
        QVERIFY(item.url.isLocalFile());
        QCOMPARE(contents(item.url.toLocalFile()), first + last);
        auto request = video();
        request.kind = item.kind;
        const auto lookup = PlaybackSources::forApp(app).download;
        const auto candidate = lookup(request);
        QVERIFY(candidate.has_value());
        QCOMPARE(candidate->url, item.url);
        QSignalSpy playback(&app, &App::resolved);
        const auto id = app.resolve(request, request.isAudio());
        QTRY_COMPARE(playback.size(), 1);
        QCOMPARE(playback.first().first().toULongLong(), id);
        QCOMPARE(playback.first().at(1).value<Source>().url, item.url);
        QCOMPARE(requests.size(), 2);
        offline.remove(0);
        QVERIFY(!lookup(request));
        QCOMPARE(store.count("downloads"), 0);
        QCOMPARE(directory.entryList(QDir::Files).size(), 0);
    }

    void playbackLookupChecksProfilePathSizeAndModelLifetime() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        const auto first = store.profileId();
        const auto second = store.addProfile("Other");
        App app(store);
        QDir files(store.profileDir() + "/downloads");
        QVERIFY(files.mkpath("."));
        auto request = video();
        request.kind = Kind::Episode;
        request.description = "Updated feed notes";
        auto saved = request;
        saved.description = "Saved notes";
        const auto hash = QCryptographicHash::hash(saved.key().toUtf8(), QCryptographicHash::Sha256).toHex();
        QFile copy(files.filePath(QString::fromLatin1(hash) + ".mp3"));
        QVERIFY(copy.open(QIODevice::WriteOnly));
        QCOMPARE(copy.write("media"), 5);
        copy.close();
        saved.url = QUrl::fromLocalFile(copy.fileName());
        saved.extra = {{"downloaded", true}, {"downloadBytes", 5}, {"mime", "audio/mpeg"}};
        store.save("downloads", saved);

        std::unique_ptr<QWidget> page(createDownloadsPage(app));
        auto *model = page->findChild<Downloads *>();
        QVERIFY(model);
        const auto lookup = PlaybackSources::forApp(app).download;
        QVERIFY(!lookup(video()));
        QCOMPARE(model->rowCount(), 0);
        const auto found = lookup(request);
        QVERIFY(found.has_value());
        QCOMPARE(found->url, saved.url);
        QCOMPARE(found->description, request.description);
        QCOMPARE(model->rowCount(), 0);
        page->show();
        QCOMPARE(model->rowCount(), 1);
        QCOMPARE(model->media(0).description, saved.description);
        page->hide();
        auto videoEpisode = request;
        videoEpisode.extra["mime"] = "video/mp4";
        QVERIFY(!lookup(videoEpisode));
        QSignalSpy notices(&app, &App::notification);
        model->enqueue(videoEpisode);
        QCOMPARE(notices.size(), 1);
        QVERIFY(notices.last().first().toString().contains("Remove"));
        QCOMPARE(model->media(0).url, saved.url);
        QCOMPARE(contents(copy.fileName()), QByteArray("media"));

        QVERIFY(store.switchProfile(second));
        QVERIFY(!lookup(request));
        store.save("downloads", saved);
        QVERIFY(!lookup(request));
        QVERIFY(store.switchProfile(first));
        QVERIFY(lookup(request));
        QVERIFY(copy.resize(2));
        QVERIFY(!lookup(request));
        QVERIFY(copy.resize(5));
        QVERIFY(lookup(request));
        QFile outside(temporary.filePath("other.mp3"));
        QVERIFY(copy.rename(outside.fileName()));
        QVERIFY(QFile::link(outside.fileName(), saved.url.toLocalFile()));
        QVERIFY(!lookup(request));
        QVERIFY(QFile::remove(saved.url.toLocalFile()));
        QVERIFY(outside.rename(saved.url.toLocalFile()));
        QVERIFY(lookup(request));
        page.reset();
        QVERIFY(!lookup(request));
    }

    void explicitPlaybackChecksStoredSize_data() {
        QTest::addColumn<bool>("hidden");
        QTest::newRow("loaded") << false;
        QTest::newRow("hidden") << true;
    }

    void explicitPlaybackChecksStoredSize() {
        QFETCH(bool, hidden);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.filePath("store"));
        QDir files(store.profileDir() + "/downloads");
        QVERIFY(files.mkpath("."));
        auto saved = video();
        const auto hash = QCryptographicHash::hash(saved.key().toUtf8(), QCryptographicHash::Sha256).toHex();
        QFile copy(files.filePath(QString::fromLatin1(hash) + ".mp4"));
        QVERIFY(copy.open(QIODevice::WriteOnly));
        QCOMPARE(copy.write("media"), 5);
        copy.close();
        saved.url = QUrl::fromLocalFile(copy.fileName());
        saved.extra = {{"downloaded", true}, {"downloadBytes", 5}};
        store.save("downloads", saved);
        store.save("history", saved);
        store.save("playbackQueue", saved);
        App app(store);
        QWidget page;
        Downloads downloads(app, hidden ? &page : nullptr);
        QSignalSpy played(&app, &App::playRequested);
        QSignalSpy resolved(&app, &App::resolved);
        QSignalSpy requested(&app, &App::resolveRequested);
        QCOMPARE(app.queue().size(), 1);
        app.playIndex(0);
        QTRY_COMPARE(played.size(), 1);
        QCOMPARE(played.first().first().value<Source>().url, saved.url);
        store.remove("downloads", saved);
        QVERIFY(!PlaybackSources::forApp(app).download(saved));
        store.save("downloads", saved);
        QVERIFY(copy.resize(2));
        app.playIndex(0);
        QTRY_COMPARE(resolved.size(), 2);
        QCOMPARE(app.state().status, PlaybackStatus::Error);
        auto history = store.items("history").first();
        history.extra["downloadBytes"] = 2;
        app.play(history);
        QTRY_COMPARE(resolved.size(), 3);
        QCOMPARE(app.state().status, PlaybackStatus::Error);
        QCOMPARE(played.size(), 1);
        QCOMPARE(requested.size(), 0);
        QCOMPARE(downloads.rowCount(), hidden ? 0 : 1);

        downloads.enqueue(video());
        QCOMPARE(downloads.state(0), Downloads::State::Failed);
        QVERIFY(!downloads.canToggle(0));
        QCOMPARE(contents(copy.fileName()), QByteArray("me"));
        QVERIFY(copy.remove());
        downloads.enqueue(video());
        QTRY_COMPARE(requested.size(), 1);
        QVERIFY(requested.first().at(1).value<MediaItem>().url.isEmpty());
        QCOMPARE(store.count("downloads"), 0);
    }

    void audioOnlyRequiresAnAudioTrackAndStaysInProfile() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        const auto first = store.profileId();
        const auto second = store.addProfile("Other");
        App app(store);
        std::unique_ptr<QWidget> page(createDownloadsPage(app));
        auto *mode = page->findChild<QComboBox *>("downloadVideoMode");
        auto *downloads = page->findChild<Downloads *>();
        QVERIFY(mode && downloads);
        mode->setCurrentIndex(mode->findData(int(Downloads::VideoMode::AudioOnly)));
        emit mode->activated(mode->currentIndex());
        QSignalSpy requested(&app, &App::resolveRequested);
        emit app.downloadRequested(video());
        QTRY_COMPARE(requested.size(), 1);
        QVERIFY(requested.first().at(2).toBool());
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        Source muxed;
        muxed.url = QUrl(QString("http://127.0.0.1:%1/video").arg(server.serverPort()));
        muxed.lease = std::make_shared<int>(1);
        Stream format;
        format.url = muxed.url;
        format.mime = "video/mp4";
        muxed.formats.append(format);
        emit app.resolved(requested.first().first().toULongLong(), muxed);
        QCOMPARE(downloads->state(0), Downloads::State::Failed);
        QVERIFY(!server.hasPendingConnections());
        QVERIFY(store.switchProfile(second));
        QCOMPARE(mode->currentData().toInt(), int(Downloads::VideoMode::Best));
        QVERIFY(store.switchProfile(first));
        QCOMPARE(mode->currentData().toInt(), int(Downloads::VideoMode::AudioOnly));
    }

    void rejectsUnleasedMediaAndAdvancesQueue() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        App app(store);
        Downloads downloads(app);
        QAbstractItemModelTester tester(&downloads, QAbstractItemModelTester::FailureReportingMode::QtTest);
        QSignalSpy requests(&app, &App::resolveRequested);
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        downloads.enqueue(video());
        auto song = video();
        song.kind = Kind::Song;
        downloads.enqueue(song);
        QTRY_COMPARE(requests.size(), 1);
        Source direct;
        direct.url = QUrl(QString("http://127.0.0.1:%1/direct").arg(server.serverPort()));
        emit app.resolved(requests.first().first().toULongLong(), direct);
        QCOMPARE(downloads.state(0), Downloads::State::Failed);
        QTRY_COMPARE(requests.size(), 2);
        QVERIFY(requests.last().at(2).toBool());
        QVERIFY(requests.last().at(3).toBool());
        downloads.remove(0);
        QCOMPARE(downloads.state(0), Downloads::State::Resolving);
        downloads.togglePaused(0);
        QCOMPARE(downloads.state(0), Downloads::State::Paused);
        emit app.resolved(requests.last().first().toULongLong(), direct);
        QCOMPARE(downloads.state(0), Downloads::State::Paused);
        QVERIFY(!server.hasPendingConnections());
    }

    void retryWithoutSponsorBlockIsAnExplicitPerSongChoice() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        store.setSetting("sponsorBlock", true);
        store.setSetting("downloadRemoveSponsors", true);
        store.setSetting("downloadMusicFormat", "mp3");
        store.setSetting("downloadMusicQuality", int(MusicQuality::Balanced));
        App app(store);
        std::unique_ptr<QWidget> page(createDownloadsPage(app));
        auto *model = page->findChild<Downloads *>();
        auto *table = page->findChild<QTableView *>("downloadsTable");
        auto *retry = page->findChild<QPushButton *>("retryWithoutSponsorBlock");
        QVERIFY(model && table && retry);
        QSignalSpy requests(&app, &App::resolveRequested);
        auto song = video();
        song.kind = Kind::Song;
        song.isPublic = true;
        model->enqueue(song);
        table->setCurrentIndex(table->model()->index(0, 0));
        QTRY_COMPARE(requests.size(), 1);
        QVERIFY(requests.first().at(1).value<MediaItem>().extra.contains("downloadSponsorCategories"));
        QVERIFY(retry->isHidden());
        model->retryWithoutSponsorBlock(0);
        QCOMPARE(model->state(0), Downloads::State::Resolving);
        store.setSetting("sponsorBlock", false);
        QCOMPARE(model->state(0), Downloads::State::Paused);
        QVERIFY(!retry->isHidden());
        model->togglePaused(0);
        QCOMPARE(model->state(0), Downloads::State::Failed);
        QCOMPARE(requests.size(), 1);
        QVERIFY(!retry->isHidden());
        retry->click();
        QTRY_COMPARE(requests.size(), 2);
        const auto request = requests.last().at(1).value<MediaItem>();
        QVERIFY(!request.extra.contains("downloadSponsorCategories"));
        QVERIFY(!request.extra.contains("downloadSponsorExplicit"));
        QCOMPARE(request.extra.value("downloadAudioKbps").toInt(), 128);
        QVERIFY(retry->isHidden());
        const auto queued = store.items("downloadQueue").first();
        QVERIFY(!queued.extra.contains("downloadRemoveSponsors"));
        QCOMPARE(queued.extra.value("downloadFormat").toString(), QString("mp3"));
        QVERIFY(store.setting("downloadRemoveSponsors").toBool());
        model->togglePaused(0);
        QVERIFY(!model->canRetryWithoutSponsorBlock(0));
        model->retryWithoutSponsorBlock(0);
        QCOMPARE(model->state(0), Downloads::State::Paused);
    }

    void retryWithoutSponsorBlockReusesOnlyCompleteOriginal_data() {
        QTest::addColumn<bool>("complete");
        QTest::addColumn<bool>("queueFailure");
        QTest::newRow("reuse complete input") << true << false;
        QTest::newRow("retain partial input") << false << false;
        QTest::newRow("restore choice after queue failure") << true << true;
    }

    void retryWithoutSponsorBlockReusesOnlyCompleteOriginal() {
        QFETCH(bool, complete);
        QFETCH(bool, queueFailure);
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        store.setSetting("downloadNotifications", false);
        auto song = video();
        song.kind = Kind::Song;
        song.isPublic = true;
        song.durationMs = 45000;
        const QDir files(store.profileDir() + "/downloads");
        QVERIFY(files.mkpath("."));
        const auto hash = QCryptographicHash::hash(song.key().toUtf8(), QCryptographicHash::Sha256).toHex();
        const auto base = files.filePath(QString::fromLatin1(hash));
        QFile part(base + ".part");
        QVERIFY(part.open(QFile::WriteOnly));
        const QByteArray bytes = complete ? "abcdef" : "abc";
        QCOMPARE(part.write(bytes), bytes.size());
        part.close();
        QFile record(base + ".pending");
        QVERIFY(record.open(QFile::WriteOnly));
        const QJsonObject pending{{"item", song.toJson()}, {"total", 6}, {"paused", true},
                                  {"format", "original"}, {"extension", "webm"},
                                  {"audioBytes", complete ? 6 : 0}, {"removeSponsors", true},
                                  {"explicitEdit", true}};
        QVERIFY(record.write(QJsonDocument(pending).toJson()) > 0);
        record.close();
        App app(store);
        QSignalSpy requests(&app, &App::resolveRequested);
        Downloads model(app);
        QVERIFY(model.canRetryWithoutSponsorBlock(0));
        if (queueFailure) {
            auto db = QSqlDatabase::addDatabase("QSQLITE", temporary.path());
            db.setDatabaseName(QDir(store.root()).filePath("videre.sqlite"));
            QVERIFY(db.open());
            QSqlQuery query(db);
            QVERIFY(query.exec("CREATE TRIGGER deny_retry BEFORE INSERT ON media "
                               "WHEN NEW.bucket = 'downloadQueue' "
                               "BEGIN SELECT RAISE(FAIL,'fixture write failure'); END"));
            model.retryWithoutSponsorBlock(0);
            QCOMPARE(model.state(0), Downloads::State::Paused);
            QCOMPARE(requests.size(), 0);
            QVERIFY(model.canRetryWithoutSponsorBlock(0));
            QCOMPARE(contents(part.fileName()), bytes);
            const auto restored = QJsonDocument::fromJson(contents(record.fileName())).object();
            QVERIFY(restored.value("removeSponsors").toBool());
            QVERIFY(restored.value("explicitEdit").toBool());
            QVERIFY(restored.value("paused").toBool());
            QVERIFY(query.exec("DROP TRIGGER deny_retry"));
        }
        if (queueFailure)
            QSqlDatabase::removeDatabase(temporary.path());
        model.retryWithoutSponsorBlock(0);
        QVERIFY(!model.canRetryWithoutSponsorBlock(0));
        if (!complete) {
            QTRY_COMPARE(requests.size(), 1);
            QVERIFY(!requests.first().at(1).value<MediaItem>().extra.contains("downloadSponsorExplicit"));
            QVERIFY(!requests.first().at(1).value<MediaItem>().extra.contains("downloadSponsorCategories"));
            QCOMPARE(contents(part.fileName()), bytes);
            const auto saved = QJsonDocument::fromJson(contents(record.fileName())).object();
            QCOMPARE(saved.value("total").toInt(), 6);
            QVERIFY(!saved.contains("removeSponsors"));
            QCOMPARE(store.count("downloads"), 0);
            return;
        }
        QCOMPARE(model.state(0), Downloads::State::Ready);
        QCOMPARE(requests.size(), 0);
        const auto saved = model.media(0);
        QCOMPARE(saved.durationMs, song.durationMs);
        QCOMPARE(saved.url.toLocalFile(), base + ".webm");
        QCOMPARE(contents(saved.url.toLocalFile()), bytes);
        QVERIFY(!saved.extra.contains("sponsorSegmentsRemoved"));
        QVERIFY(!saved.extra.contains("downloadRemoveSponsors"));
        QVERIFY(!record.exists());
        QVERIFY(!part.exists());
    }

    void manualRetryRemembersOnlyPublicInterruptions_data() {
        QTest::addColumn<int>("status");
        QTest::addColumn<bool>("isPublic");
        QTest::addColumn<bool>("approved");
        QTest::addColumn<bool>("interrupted");
        QTest::addColumn<bool>("remember");
        QTest::newRow("public network failure") << 503 << true << true << true << true;
        QTest::newRow("authentication") << 403 << true << true << true << false;
        QTest::newRow("invalid media") << 200 << true << true << true << false;
        QTest::newRow("private recording") << 503 << false << true << true << false;
        QTest::newRow("no backup approved") << 503 << true << false << true << false;
        QTest::newRow("lease refused") << 503 << true << true << false << false;
    }

    void manualRetryRemembersOnlyPublicInterruptions() {
        QFETCH(int, status);
        QFETCH(bool, isPublic);
        QFETCH(bool, approved);
        QFETCH(bool, interrupted);
        QFETCH(bool, remember);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.filePath("store"));
        App app(store);
        Downloads downloads(app);
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        connect(&server, &QTcpServer::newConnection, this, [&] {
            auto *socket = server.nextPendingConnection();
            connect(socket, &QTcpSocket::readyRead, socket, [socket, status] {
                socket->readAll();
                socket->write(
                    "HTTP/1.1 " + QByteArray::number(status) +
                    " Test\r\nContent-Type: text/html\r\nContent-Length: 1\r\nConnection: close\r\n\r\nx");
                socket->disconnectFromHost();
            });
        });
        QSignalSpy requests(&app, &App::resolveRequested);
        auto item = video();
        item.isPublic = isPublic;
        downloads.enqueue(item);
        QTRY_COMPARE(requests.size(), 1);
        Source source;
        source.item = item;
        source.instanceId = source.item.instanceId = "primary";
        source.url = QUrl(QString("http://127.0.0.1:%1/media").arg(server.serverPort()));
        source.lease = std::make_shared<int>(1);
        source.extra["noRetry"] = !approved;
        source.extra["failedInstances"] = QJsonArray{"earlier"};
        source.retryable = [interrupted] { return interrupted; };
        emit app.resolved(requests.first().first().toULongLong(), source);
        QTRY_COMPARE(downloads.state(0), Downloads::State::Failed);
        QCOMPARE(requests.size(), 1);
        const QDir files(store.profileDir() + "/downloads");
        const auto pending = files.entryList({"*.pending"});
        QCOMPARE(pending.size(), 1);
        QVERIFY(!contents(files.filePath(pending.first())).contains("failedInstances"));
        downloads.togglePaused(0);
        QTRY_COMPARE(requests.size(), 2);
        const auto retry = requests.last().at(1).value<MediaItem>();
        const QJsonArray expected = remember ? QJsonArray{"earlier", "primary"} : QJsonArray{};
        QCOMPARE(retry.extra.value("failedInstances").toArray(), expected);
    }

    void podcastRedirectUsesPublisherPolicy() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        store.setSetting("downloadNotifications", false);
        App app(store);
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        QList<QByteArray> requests;
        connect(&server, &QTcpServer::newConnection, this, [&] {
            auto *socket = server.nextPendingConnection();
            connect(socket, &QTcpSocket::readyRead, socket, [&, socket] {
                if (!socket->canReadLine())
                    return;
                requests.append(socket->readLine());
                if (requests.size() == 1)
                    socket->write("HTTP/1.1 302 Found\r\nLocation: /recording\r\nContent-Length: 0\r\n\r\n");
                else
                    socket->write(
                        "HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nContent-Length: 4\r\n\r\ntest");
                socket->disconnectFromHost();
            });
        });
        auto episode = video();
        episode.kind = Kind::Episode;
        episode.extra.insert("mime", "audio/mpeg");
        episode.extra.insert("syncTimelineId", QString(64, 'a'));
        episode.url = QUrl(QString("http://127.0.0.1:%1/start?temporary=1").arg(server.serverPort()));
        app.setEpisodeResolver([episode](const QString &) { return std::optional<MediaItem>(episode); });
        Downloads downloads(app);
        downloads.enqueue(episode);
        QTRY_COMPARE(downloads.state(0), Downloads::State::Ready);
        QCOMPARE(requests.size(), 2);
        QVERIFY(requests.last().startsWith("GET /recording "));
        const auto saved = downloads.media(0);
        QCOMPARE(saved.kind, Kind::Episode);
        QCOMPARE(saved.extra.value("mime").toString(), QString("audio/mpeg"));
        QCOMPARE(saved.extra.value("syncTimelineId"), episode.extra.value("syncTimelineId"));
        auto replaced = saved;
        replaced.extra["syncTimelineId"] = QString(64, 'b');
        const auto lookup = PlaybackSources::forApp(app).download;
        QVERIFY(lookup(saved));
        QVERIFY(!lookup(replaced));
        QCOMPARE(contents(saved.url.toLocalFile()), QByteArray("test"));
        QVERIFY(!QJsonDocument(saved.toJson()).toJson().contains("temporary=1"));
    }

    void resolvedUploaderKeepsNameAndChannelTogether_data() {
        QTest::addColumn<QString>("name");
        QTest::addColumn<QString>("channel");
        QTest::addColumn<QString>("expectedChannel");
        QTest::newRow("missing name") << QString() << QString("stale") << QString("resolved");
        QTest::newRow("matching name") << QString("Uploader") << QString() << QString("resolved");
        QTest::newRow("different name") << QString("Other") << QString() << QString();
        QTest::newRow("existing attribution") << QString("Other") << QString("original") << QString("original");
    }

    void resolvedUploaderKeepsNameAndChannelTogether() {
        QFETCH(QString, name);
        QFETCH(QString, channel);
        QFETCH(QString, expectedChannel);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        Store store(temp.path());
        store.setSetting("downloadNotifications", false);
        App app(store);
        Downloads downloads(app);
        QSignalSpy requests(&app, &App::resolveRequested);
        auto item = video();
        item.author = name;
        item.authorId = channel;
        item.isPublic = true;
        downloads.enqueue(item);
        QTRY_COMPARE(requests.size(), 1);
        item.author = "Uploader";
        item.authorId = "resolved";
        emit app.resolved(requests.first().first().toULongLong(), progressiveSource(server, item, "video"));
        QTRY_COMPARE(downloads.state(0), Downloads::State::Ready);
        const auto saved = store.items("downloads").value(0);
        QCOMPARE(saved.author, name.isEmpty() ? item.author : name);
        QCOMPARE(saved.authorId, expectedChannel);
    }

    void resumeAfterMissingDownloadsDirectory() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.filePath("store"));
        store.setSetting("downloadNotifications", false);
        auto item = video();
        item.isPublic = true;
        {
            App app(store);
            Downloads downloads(app);
            downloads.enqueue(item);
            QCOMPARE(downloads.state(0), Downloads::State::Resolving);
            QCOMPARE(store.count("downloadQueue"), 1);
        }
        const auto directory = store.profileDir() + "/downloads";
        QVERIFY(QDir().rmdir(directory));
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        const QByteArray bytes("automatic resume");
        const auto source = progressiveSource(server, item, bytes);
        App app(store);
        QSignalSpy requests(&app, &App::resolveRequested);
        Downloads downloads(app);
        QTRY_COMPARE(requests.size(), 1);
        QCOMPARE(requests.first().at(1).value<MediaItem>().key(), item.key());
        emit app.resolved(requests.first().first().toULongLong(), source);
        QTRY_COMPARE(downloads.state(0), Downloads::State::Ready);
        QCOMPARE(contents(downloads.media(0).url.toLocalFile()), bytes);
        QCOMPARE(store.count("downloadQueue"), 0);
        QCOMPARE(requests.size(), 1);
    }

    void retryCompletedVideoAfterPublicationFailure_data() {
        QTest::addColumn<bool>("restart");
        QTest::newRow("same session") << false;
        QTest::newRow("restored job") << true;
    }

    void retryCompletedVideoAfterPublicationFailure() {
        QFETCH(bool, restart);
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.filePath("store"));
        store.setSetting("downloadNotifications", false);
        store.setSetting("downloadQuotaMiB", 1);
        auto item = video();
        item.isPublic = true;
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        const QByteArray bytes(1024 * 1024, 'v');
        const auto source = progressiveSource(server, item, bytes);
        App app(store);
        QSignalSpy requests(&app, &App::resolveRequested);
        auto downloads = std::make_unique<Downloads>(app);
        downloads->enqueue(item);
        QTRY_COMPARE(requests.size(), 1);
        {
            auto db = QSqlDatabase::addDatabase("QSQLITE", temp.path());
            db.setDatabaseName(QDir(store.root()).filePath("videre.sqlite"));
            QVERIFY(db.open());
            QSqlQuery query(db);
            QVERIFY(query.exec("CREATE TRIGGER deny_publication BEFORE INSERT ON media "
                               "WHEN NEW.bucket = 'downloads' "
                               "BEGIN SELECT RAISE(FAIL,'fixture write failure'); END"));
            emit app.resolved(requests.first().first().toULongLong(), source);
            QTRY_COMPARE(downloads->state(0), Downloads::State::Failed);
            QCOMPARE(store.count("downloads"), 0);
            QVERIFY(query.exec("DROP TRIGGER deny_publication"));
        }
        QSqlDatabase::removeDatabase(temp.path());
        server.close();
        const QDir files(store.profileDir() + "/downloads");
        const auto parts = files.entryList({"*.part"});
        QCOMPARE(parts.size(), 1);
        QCOMPARE(contents(files.filePath(parts.first())), bytes);
        if (restart) {
            downloads.reset();
            downloads = std::make_unique<Downloads>(app);
            QCoreApplication::processEvents();
            QCOMPARE(downloads->rowCount(), 1);
            QCOMPARE(downloads->state(0), Downloads::State::Paused);
        }
        downloads->togglePaused(0);
        QTRY_COMPARE(downloads->state(0), Downloads::State::Ready);
        QCOMPARE(requests.size(), 1);
        QCOMPARE(store.count("downloads"), 1);
        QCOMPARE(store.count("downloadQueue"), 0);
        QCOMPARE(contents(downloads->media(0).url.toLocalFile()), bytes);
        QVERIFY(files.entryList({"*.part", "*.pending"}).isEmpty());
    }

    void databaseWriteFailureDoesNotRestartFailedDownload() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.filePath("store"));
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        connect(&server, &QTcpServer::newConnection, this, [&] {
            auto *socket = server.nextPendingConnection();
            connect(socket, &QTcpSocket::readyRead, socket, [socket] {
                socket->readAll();
                socket->write("HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Length: 4\r\n\r\ntest");
                socket->disconnectFromHost();
            });
        });
        {
            App app(store);
            Downloads downloads(app);
            auto item = video();
            item.isPublic = true;
            QSignalSpy requests(&app, &App::resolveRequested);
            downloads.enqueue(item);
            QTRY_COMPARE(requests.size(), 1);
            {
                auto db = QSqlDatabase::addDatabase("QSQLITE", temp.path());
                db.setDatabaseName(QDir(store.root()).filePath("videre.sqlite"));
                QVERIFY(db.open());
                QSqlQuery query(db);
                QVERIFY(query.exec("CREATE TRIGGER deny_writes BEFORE INSERT ON media "
                                   "WHEN NEW.bucket IN ('downloads','downloadQueue') "
                                   "BEGIN SELECT RAISE(FAIL,'fixture write failure'); END"));
            }
            QSqlDatabase::removeDatabase(temp.path());
            Source source;
            source.item = item;
            source.lease = std::make_shared<int>(1);
            source.url = QUrl(QString("http://127.0.0.1:%1/media").arg(server.serverPort()));
            emit app.resolved(requests.first().first().toULongLong(), source);
            QTRY_COMPARE(downloads.state(0), Downloads::State::Failed);
            QCOMPARE(store.count("downloads"), 0);
        }
        App app(store);
        QSignalSpy requests(&app, &App::resolveRequested);
        Downloads downloads(app);
        QCoreApplication::processEvents();
        QCOMPARE(downloads.state(0), Downloads::State::Paused);
        QVERIFY(requests.isEmpty());
    }

    void scopedBatchKeepsOrderAndSkipsDuplicates() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.filePath("store"));
        const auto profile = store.profileId();
        const auto other = store.addProfile("Other");
        App app(store);
        Downloads downloads(app);
        auto first = video();
        first.isPublic = true;
        auto second = first;
        second.id = "12345678901";
        second.kind = Kind::Song;
        auto live = second;
        live.id = "stream12345";
        live.live = true;
        auto local = first;
        local.kind = Kind::LocalAudio;
        local.url = QUrl::fromLocalFile(temp.filePath("local.mp3"));
        auto upcoming = first;
        upcoming.id = "pending1234";
        upcoming.extra["isUpcoming"] = true;
        auto invalid = first;
        invalid.id = "bad/id";
        QSignalSpy requests(&app, &App::resolveRequested);
        QSignalSpy rows(&downloads, &QAbstractItemModel::rowsInserted);
        QSignalSpy notices(&app, &App::notification);
        emit app.downloadBatchRequested(other, {first});
        QCOMPARE(downloads.rowCount(), 0);
        notices.clear();
        emit app.downloadBatchRequested(profile, {local, first, first, upcoming, live, invalid, second});
        QCOMPARE(downloads.rowCount(), 2);
        QCOMPARE(rows.size(), 1);
        QCOMPARE(notices.size(), 1);
        QTRY_COMPARE(requests.size(), 1);
        QCOMPARE(requests.first().at(1).value<MediaItem>().key(), first.key());
        downloads.togglePaused(0);
        QTRY_COMPARE(requests.size(), 2);
        QCOMPARE(requests.last().at(1).value<MediaItem>().key(), second.key());
        emit app.downloadBatchRequested(profile, {first, second});
        QCOMPARE(downloads.state(0), Downloads::State::Paused);
        QCOMPARE(downloads.rowCount(), 2);
        downloads.remove(1);
        downloads.remove(0);
        QCOMPARE(store.count("downloadQueue"), 0);
        QCOMPARE(store.count("downloads"), 0);
    }

    void relaunchResumesOnlyInterruptedExplicitJobs() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.filePath("store"));
        auto first = video();
        first.isPublic = true;
        auto second = first;
        second.id = "12345678901";
        auto paused = first;
        paused.id = "paused12345";
        auto removed = first;
        removed.id = "removed1234";
        {
            App app(store);
            Downloads downloads(app);
            emit app.downloadBatchRequested(store.profileId(), {first, second, paused, removed});
            QCOMPARE(downloads.rowCount(), 4);
            downloads.togglePaused(2);
            downloads.remove(3);
        }
        App app(store);
        QSignalSpy requests(&app, &App::resolveRequested);
        std::unique_ptr<QWidget> page(createDownloadsPage(app));
        auto *downloads = page->findChild<Downloads *>();
        QVERIFY(downloads);
        QVERIFY(!page->isVisible());
        QTRY_COMPARE(requests.size(), 1);
        QCOMPARE(downloads->rowCount(), 3);
        QCOMPARE(requests.first().at(1).value<MediaItem>().key(), first.key());
        Source failure;
        failure.error = "Fixture unavailable";
        emit app.resolved(requests.first().first().toULongLong(), failure);
        QTRY_COMPARE(requests.size(), 2);
        QCOMPARE(requests.last().at(1).value<MediaItem>().key(), second.key());
        emit app.resolved(requests.last().first().toULongLong(), failure);
        QCoreApplication::processEvents();
        QCOMPARE(requests.size(), 2);
        page.reset();
        Downloads restored(app);
        QCoreApplication::processEvents();
        QCOMPARE(requests.size(), 2);
    }

    void privateAndManuallyPausedJobsStayIdle() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.filePath("store"));
        auto paused = video();
        paused.isPublic = true;
        auto restricted = video();
        restricted.id = "private1234";
        restricted.instanceId = "account";
        {
            App app(store);
            Downloads downloads(app);
            downloads.enqueueBatch(store.profileId(), {paused, restricted});
            QCOMPARE(downloads.rowCount(), 2);
            downloads.togglePaused(0);
            QCOMPARE(downloads.state(1), Downloads::State::Resolving);
        }
        App app(store);
        QSignalSpy requests(&app, &App::resolveRequested);
        std::unique_ptr<QWidget> page(createDownloadsPage(app));
        auto *downloads = page->findChild<Downloads *>();
        QVERIFY(downloads);
        QCoreApplication::processEvents();
        QCOMPARE(downloads->rowCount(), 0);
        page->show();
        QTRY_COMPARE(downloads->rowCount(), 2);
        QCOMPARE(downloads->state(0), Downloads::State::Paused);
        QCOMPARE(downloads->state(1), Downloads::State::Paused);
        QVERIFY(requests.isEmpty());
    }

    void resumeNeedsPermissionAndStopsOnProfileChange() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.filePath("store"));
        const auto profile = store.profileId();
        const auto other = store.addProfile("Other");
        auto item = video();
        item.isPublic = true;
        {
            App app(store);
            Downloads downloads(app);
            downloads.enqueue(item);
        }
        store.setSetting("resumeDownloads", false);
        App app(store);
        QSignalSpy requests(&app, &App::resolveRequested);
        Downloads downloads(app);
        QCoreApplication::processEvents();
        QCOMPARE(downloads.state(0), Downloads::State::Paused);
        QVERIFY(requests.isEmpty());
        store.setSetting("resumeDownloads", true);
        downloads.togglePaused(0);
        QTRY_COMPARE(requests.size(), 1);
        QVERIFY(store.switchProfile(other));
        QVERIFY(store.switchProfile(profile));
        QCOMPARE(downloads.state(0), Downloads::State::Paused);
        QCoreApplication::processEvents();
        QCOMPARE(requests.size(), 1);
        downloads.remove(0);
    }

    void removalDoesNotAffectNewProfile() {
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.filePath("store"));
        const auto other = store.addProfile("Other");
        App app(store);
        Downloads downloads(app);
        downloads.enqueue(video());
        downloads.togglePaused(0);
        store.save("downloads", video());
        connect(&store, &Store::collectionChanged, &downloads, [&](const QString &bucket) {
            if (bucket == "downloads")
                QVERIFY(store.switchProfile(other));
        });
        downloads.remove(0);
        QCOMPARE(store.profileId(), other);
        QCOMPARE(downloads.rowCount(), 0);
    }

    void hiddenPageLoadsOnFirstRequestOrVisit() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        const auto first = store.profileId();
        const auto second = store.addProfile("Other");
        App app(store);
        {
            Downloads pending(app);
            pending.enqueue(video());
            pending.togglePaused(0);
        }
        std::unique_ptr<QWidget> page(createDownloadsPage(app));
        auto *downloads = page->findChild<Downloads *>();
        QVERIFY(downloads);
        QCOMPARE(downloads->rowCount(), 0);
        QSignalSpy requests(&app, &App::resolveRequested);
        emit app.downloadRequested(video());
        QTRY_COMPARE(requests.size(), 1);
        QCOMPARE(downloads->rowCount(), 1);
        QCOMPARE(downloads->state(0), Downloads::State::Resolving);
        QVERIFY(store.switchProfile(second));
        QVERIFY(store.switchProfile(first));
        QCOMPARE(downloads->rowCount(), 0);
        page->show();
        QTRY_COMPARE(downloads->rowCount(), 1);
        QCOMPARE(downloads->state(0), Downloads::State::Paused);
        QCOMPARE(requests.size(), 1);
    }

    void profileChangeCancelsResolution() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        const auto first = store.profileId();
        const auto second = store.addProfile("Other");
        App app(store);
        Downloads downloads(app);
        QSignalSpy resolve(&app, &App::resolveRequested);
        QSignalSpy cancel(&app, &App::cancelRequested);
        downloads.enqueue(video());
        downloads.enqueue(video());
        QTRY_COMPARE(resolve.size(), 1);
        const auto request = resolve.first().first().toULongLong();
        QVERIFY(store.switchProfile(second));
        QCOMPARE(downloads.rowCount(), 0);
        QVERIFY(!cancel.isEmpty());
        QCOMPARE(cancel.last().first().toULongLong(), request);
        emit app.resolved(request, {});
        QCOMPARE(store.count("downloads"), 0);
        QVERIFY(store.switchProfile(first));
        QCOMPARE(downloads.rowCount(), 1);
        QCOMPARE(downloads.state(0), Downloads::State::Paused);
        downloads.remove(0);
        QCOMPARE(downloads.rowCount(), 0);
    }

    void interruptedRenameCannotAdoptAnExistingFile() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        App app(store);
        {
            Downloads downloads(app);
            downloads.enqueue(video());
            downloads.togglePaused(0);
        }
        const QDir directory(store.profileDir() + "/downloads");
        const auto markers = directory.entryList({"*.pending"});
        QCOMPARE(markers.size(), 1);
        QFile record(directory.filePath(markers.first()));
        const auto stem = directory.filePath(QFileInfo(record).completeBaseName());
        QFile original(stem + ".mp4");
        QVERIFY(original.open(QIODevice::WriteOnly | QIODevice::NewOnly));
        QCOMPARE(original.write("old"), 3);
        original.close();
        QFile part(stem + ".part");
        QVERIFY(part.open(QIODevice::WriteOnly | QIODevice::NewOnly));
        QCOMPARE(part.write("new"), 3);
        part.close();
        auto pending = QJsonDocument::fromJson(contents(record.fileName())).object();
        pending.insert("finalizing", true);
        pending.insert("total", 3);
        pending.insert("extension", "mp4");
        QVERIFY(record.open(QIODevice::WriteOnly));
        QVERIFY(record.write(QJsonDocument(pending).toJson()) > 0);
        record.close();

        Downloads recovered(app);
        QCOMPARE(recovered.rowCount(), 1);
        QCOMPARE(recovered.state(0), Downloads::State::Paused);
        QCOMPARE(store.count("downloads"), 0);
        QCOMPARE(contents(part.fileName()), QByteArray("new"));
        recovered.remove(0);
        QCOMPARE(contents(original.fileName()), QByteArray("old"));
    }

    void recoveredFinalFileAndMissingCopy_data() {
        QTest::addColumn<bool>("switchDuringSave");
        QTest::addColumn<bool>("saveFails");
        QTest::addColumn<bool>("removeWhenFailed");
        QTest::newRow("recover") << false << false << false;
        QTest::newRow("switch during recovery") << true << false << false;
        QTest::newRow("recover after storage failure") << false << true << false;
        QTest::newRow("remove after storage failure") << false << true << true;
    }

    void recoveredFinalFileAndMissingCopy() {
        QFETCH(bool, switchDuringSave);
        QFETCH(bool, saveFails);
        QFETCH(bool, removeWhenFailed);
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        App app(store);
        {
            Downloads downloads(app);
            downloads.enqueue(video());
            downloads.togglePaused(0);
        }
        QDir directory(store.profileDir() + "/downloads");
        QCOMPARE(directory.entryList({"*.pending"}).size(), 1);
        QFile record(directory.filePath(directory.entryList({"*.pending"}).first()));
        auto pending = QJsonDocument::fromJson(contents(record.fileName())).object();
        pending.insert("finalizing", true);
        pending.insert("total", 3);
        pending.insert("extension", "mp4");
        QVERIFY(record.open(QIODevice::WriteOnly));
        QVERIFY(record.write(QJsonDocument(pending).toJson()) > 0);
        record.close();
        QFile media(directory.filePath(QFileInfo(record).completeBaseName() + ".mp4"));
        QVERIFY(media.open(QIODevice::WriteOnly));
        QCOMPARE(media.write("abc"), 3);
        media.close();
        if (saveFails) {
            const auto marker = contents(record.fileName());
            {
                auto db = QSqlDatabase::addDatabase("QSQLITE", temporary.path());
                db.setDatabaseName(QDir(store.root()).filePath("videre.sqlite"));
                QVERIFY(db.open());
                QSqlQuery query(db);
                QVERIFY(query.exec("CREATE TRIGGER deny_recovery BEFORE INSERT ON media "
                                   "WHEN NEW.bucket = 'downloads' "
                                   "BEGIN SELECT RAISE(FAIL,'fixture write failure'); END"));
                QSignalSpy requests(&app, &App::resolveRequested);
                Downloads downloads(app);
                QCOMPARE(downloads.rowCount(), 1);
                QCOMPARE(downloads.state(0), Downloads::State::Failed);
                QVERIFY(!downloads.canToggle(0));
                downloads.togglePaused(0);
                QCoreApplication::processEvents();
                QVERIFY(requests.isEmpty());
                QCOMPARE(contents(record.fileName()), marker);
                QCOMPARE(contents(media.fileName()), QByteArray("abc"));
                QCOMPARE(store.count("downloads"), 0);
                if (removeWhenFailed) {
                    downloads.remove(0);
                    QCOMPARE(downloads.rowCount(), 0);
                    QCOMPARE(store.count("downloadQueue"), 0);
                    QVERIFY(!media.exists());
                    QVERIFY(!record.exists());
                }
                QVERIFY(query.exec("DROP TRIGGER deny_recovery"));
            }
            QSqlDatabase::removeDatabase(temporary.path());
            if (removeWhenFailed)
                return;
        }
        if (switchDuringSave) {
            const auto original = store.profileId();
            const auto other = store.addProfile("Other");
            connect(&store, &Store::collectionChanged, &app,
                    [&store, original, other](const QString &bucket) {
                        if (bucket == "downloads" && store.profileId() == original)
                            QVERIFY(store.switchProfile(other));
                    });
            Downloads downloads(app);
            QCOMPARE(store.profileId(), other);
            QCOMPARE(downloads.rowCount(), 0);
            QCOMPARE(store.count("downloads"), 0);
            QVERIFY(record.exists());
            QVERIFY(store.switchProfile(original));
            QCOMPARE(downloads.rowCount(), 1);
            QCOMPARE(downloads.media(0).url.toLocalFile(), media.fileName());
            QCOMPARE(store.count("downloadQueue"), 0);
            QVERIFY(!record.exists());
            return;
        }
        {
            Downloads downloads(app);
            QCOMPARE(downloads.rowCount(), 1);
            QCOMPARE(downloads.state(0), Downloads::State::Ready);
            QCOMPARE(downloads.media(0).url.toLocalFile(), media.fileName());
            QVERIFY(!record.exists());
        }
        QVERIFY(media.remove());
        Downloads downloads(app);
        QCOMPARE(downloads.rowCount(), 1);
        QCOMPARE(downloads.state(0), Downloads::State::Failed);
        QVERIFY(downloads.canToggle(0));
        QSignalSpy requests(&app, &App::resolveRequested);
        downloads.togglePaused(0);
        QTRY_COMPARE(requests.size(), 1);
        QVERIFY(requests.first().at(1).value<MediaItem>().url.isEmpty());
        QCOMPARE(store.count("downloads"), 0);
        downloads.remove(0);
    }

    void unavailableCopyUpdatesSelectedActions_data() {
        QTest::addColumn<QString>("action");
        QTest::addColumn<CopyProblem>("problem");
        QTest::newRow("activate") << QString("Return") << CopyProblem::Missing;
        QTest::newRow("queue") << QString("Add to queue") << CopyProblem::Missing;
        QTest::newRow("export") << QString("Export…") << CopyProblem::Missing;
        QTest::newRow("incomplete") << QString("Play") << CopyProblem::Truncated;
        QTest::newRow("import") << QString("Play") << CopyProblem::MissingImport;
        QTest::newRow("restored") << QString("Play") << CopyProblem::Temporary;
    }

    void unavailableCopyUpdatesSelectedActions() {
        QFETCH(QString, action);
        QFETCH(CopyProblem, problem);
        const bool truncated = problem == CopyProblem::Truncated;
        const bool imported = problem == CopyProblem::MissingImport;
        QTemporaryDir temp;
        QVERIFY(temp.isValid());
        Store store(temp.filePath("store"));
        auto saved = video();
        if (imported)
            saved.kind = Kind::LocalVideo;
        const QDir files(store.profileDir() + "/downloads");
        QVERIFY(files.mkpath("."));
        const auto hash = QCryptographicHash::hash(saved.key().toUtf8(), QCryptographicHash::Sha256).toHex();
        QFile file(files.filePath(QString::fromLatin1(hash) + ".mp4"));
        QVERIFY(file.open(QIODevice::WriteOnly | QIODevice::NewOnly));
        QCOMPARE(file.write("media"), 5);
        file.close();
        saved.url = QUrl::fromLocalFile(file.fileName());
        saved.extra = {{"downloaded", true}, {"downloadBytes", 5}};
        store.save("downloads", saved);
        App app(store);
        std::unique_ptr<QWidget> page(createDownloadsPage(app));
        auto *model = page->findChild<Downloads *>();
        auto *table = page->findChild<QTableView *>("downloadsTable");
        const auto button = [&](const QString &label) -> QPushButton * {
            for (auto *item : page->findChildren<QPushButton *>())
                if (item->text() == label)
                    return item;
            return nullptr;
        };
        QVERIFY(model && table && button("Play") && button("Add to queue") && button("Export…"));
        page->show();
        QTRY_COMPARE(model->rowCount(), 1);
        table->setCurrentIndex(table->model()->index(0, Downloads::Title));
        QVERIFY(button("Play")->isEnabled());
        if (problem == CopyProblem::Temporary)
            QVERIFY(file.rename(temp.filePath("moved.mp4")));
        else
            QVERIFY(truncated ? file.resize(2) : file.remove());
        QSignalSpy played(&app, &App::playRequested);
        QSignalSpy requests(&app, &App::resolveRequested);
        bool prompted = false;
        if (action == "Return") {
            QTest::keyClick(table, Qt::Key_Return);
        } else {
            QTimer dismiss;
            dismiss.setSingleShot(true);
            connect(&dismiss, &QTimer::timeout, page.get(), [&] {
                if (auto *dialog = page->findChild<QFileDialog *>()) {
                    prompted = true;
                    dialog->close();
                }
            });
            if (action == "Export…")
                dismiss.start();
            button(action)->click();
        }
        QVERIFY(!prompted);
        QCOMPARE(model->state(0), Downloads::State::Failed);
        QCOMPARE(table->currentIndex().row(), 0);
        QVERIFY(!button("Play")->isEnabled());
        QVERIFY(!button("Add to queue")->isEnabled());
        QVERIFY(!button("Export…")->isEnabled());
        QVERIFY(button("Retry"));
        QCOMPARE(button("Retry")->isEnabled(), !truncated && !imported);
        const auto reason = table->currentIndex().data(Qt::ToolTipRole).toString();
        QVERIFY(reason.contains(truncated || imported ? "Remove" : "Retry"));
        bool visible = false;
        for (auto *label : page->findChildren<QLabel *>())
            visible |= label->isVisible() && label->text() == reason;
        QVERIFY(visible);
        QVERIFY(app.queue().isEmpty());
        QVERIFY(played.isEmpty());
        QVERIFY(requests.isEmpty());
        QCOMPARE(store.count("downloads"), 1);
        if (problem == CopyProblem::Temporary) {
            QVERIFY(file.rename(saved.url.toLocalFile()));
            button("Retry")->click();
            QCOMPARE(model->state(0), Downloads::State::Ready);
            QVERIFY(button("Play")->isEnabled());
            QCOMPARE(model->media(0).url, saved.url);
            QCOMPARE(store.count("downloads"), 1);
            QVERIFY(requests.isEmpty());
            return;
        }
        button("Retry")->click();
        if (truncated || imported) {
            QVERIFY(requests.isEmpty());
            QCOMPARE(store.count("downloads"), 1);
            if (truncated)
                QCOMPARE(contents(file.fileName()), QByteArray("me"));
            return;
        }
        QTRY_COMPARE(requests.size(), 1);
        QCOMPARE(requests.first().at(1).value<MediaItem>().key(), saved.key());
        QCOMPARE(model->state(0), Downloads::State::Resolving);
        QCOMPARE(store.count("downloads"), 0);
    }

    void importSwitchesProfileWhileSaving_data() {
        QTest::addColumn<bool>("switchBack");
        QTest::newRow("switch") << false;
        QTest::newRow("switch and reload original") << true;
    }

    void importSwitchesProfileWhileSaving() {
        QFETCH(bool, switchBack);
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        const auto original = store.profileId();
        const auto other = store.addProfile("Other");
        App app(store);
        Downloads downloads(app);
        const auto wav = silentWav();
        QFile file(temporary.filePath("Recording.wav"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        QCOMPARE(file.write(wav), wav.size());
        file.close();
        bool switched = false;
        connect(&store, &Store::collectionChanged, &downloads, [&](const QString &bucket) {
            if (switched || bucket != "downloads")
                return;
            switched = true;
            QVERIFY(store.switchProfile(other));
            if (switchBack)
                QVERIFY(store.switchProfile(original));
        });
        downloads.importMedia(file.fileName());
        QTRY_VERIFY(switched);
        if (!switchBack) {
            QCOMPARE(store.profileId(), other);
            QCOMPARE(store.count("downloads"), 0);
            QCOMPARE(downloads.rowCount(), 0);
            QVERIFY(store.switchProfile(original));
        }
        QCOMPARE(store.profileId(), original);
        QCOMPARE(store.count("downloads"), 1);
        QCOMPARE(downloads.rowCount(), 1);
        QCOMPARE(contents(downloads.media(0).url.toLocalFile()), wav);
        QCOMPARE(contents(file.fileName()), wav);
    }

    void importExportRetainsOriginal() {
        QTemporaryDir temporary;
        QVERIFY(temporary.isValid());
        Store store(temporary.filePath("store"));
        App app(store);
        std::unique_ptr<QWidget> page(createDownloadsPage(app));
        auto &downloads = *page->findChild<Downloads *>();
        auto *table = page->findChild<QTableView *>("downloadsTable");
        auto *play = page->findChild<QPushButton *>("primary");
        auto *search = page->findChild<QLineEdit *>();
        QVERIFY(table && play && search);
        QVERIFY(!play->isEnabled());
        const auto wav = silentWav();
        QFile file(temporary.filePath("Recording.wav"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        QCOMPARE(file.write(wav), wav.size());
        file.close();
        downloads.importMedia(file.fileName());
        QTRY_COMPARE(downloads.rowCount(), 1);
        QCOMPARE(downloads.media(0).kind, Kind::LocalAudio);
        const auto item = downloads.media(0);
        const auto saved = item.url.toLocalFile();
        const auto lookup = PlaybackSources::forApp(app).download;
        QVERIFY(lookup(item));
        auto wrongPath = item;
        wrongPath.url = QUrl::fromLocalFile(file.fileName());
        QVERIFY(!lookup(wrongPath));
        QVERIFY(saved != file.fileName());
        search->setText("missing");
        QCOMPARE(table->model()->rowCount(), 0);
        search->clear();
        table->setCurrentIndex(table->model()->index(0, 0));
        QVERIFY(play->isEnabled());
        QSignalSpy played(&app, &App::playRequested);
        play->click();
        QTRY_COMPARE(played.size(), 1);
        QCOMPARE(played.first().first().value<Source>().url.toLocalFile(), saved);
        const auto exported = temporary.filePath("Export.wav");
        downloads.exportMedia(0, exported);
        QTRY_COMPARE(contents(exported), wav);
        const auto cancelled = temporary.filePath("Cancelled.wav");
        downloads.exportMedia(0, cancelled);
        downloads.remove(0);
        QCoreApplication::processEvents();
        QVERIFY(!QFile::exists(cancelled));
        QVERIFY(!QFile::exists(saved));
        QCOMPARE(contents(file.fileName()), wav);
        QCOMPARE(contents(exported), wav);
    }
};

QTEST_MAIN(DownloadsTest)
#include "downloads_test.moc"
