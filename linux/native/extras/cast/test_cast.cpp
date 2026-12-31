#include "adaptive.h"
#include "fcast.h"
#include "localhttp.h"
#include "relay.h"
#include "test_frames.h"
#include "tv.h"
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QXmlStreamReader>

using namespace videre::cast;
using namespace videre::cast::test;
using namespace videre;

static Source dashSource(quint16 port) {
    Source source;
    source.lease = std::make_shared<int>(0);
    source.url = QUrl(QString("http://127.0.0.1:%1/video").arg(port));
    Stream video;
    video.url = source.url;
    video.mime = "video/mp4";
    video.videoOnly = true;
    video.size = 20000;
    Stream audio;
    audio.url = source.url.resolved(QUrl("/audio"));
    audio.mime = "audio/mp4";
    audio.audioOnly = true;
    audio.size = 15000;
    Stream captions;
    captions.url = source.url.resolved(QUrl("/captions.vtt"));
    captions.mime = "text/vtt";
    captions.language = "fr";
    source.formats = {video, audio};
    source.subtitles = {captions};
    const QJsonObject v{{"type", "video/mp4; codecs=\"avc1.640028\""},
                        {"itag", "137"},
                        {"size", "1920x1080"},
                        {"fps", 25},
                        {"init", "0-199"},
                        {"index", "200-299"},
                        {"bitrate", 2500000}};
    const QJsonObject a{{"type", "audio/mp4; codecs=\"mp4a.40.2\""},
                        {"itag", 140},
                        {"init", "0-199"},
                        {"index", "200-400"},
                        {"bitrate", "128000"}};
    source.extra.insert("castTracks", QJsonArray{v, a});
    return source;
}

class CastTest : public QObject {
    Q_OBJECT
private slots:
    void addresses() {
        const auto fcast = parseEndpoint("10.0.0.5", 46899);
        QVERIFY(fcast);
        QCOMPARE(fcast->port, 46899);
        QCOMPARE(fcast->url(), QUrl("http://10.0.0.5:46899"));
        QVERIFY(parseEndpoint("172.16.0.4:44"));
        QVERIFY(parseEndpoint("172.31.123.4:80"));
        QVERIFY(parseEndpoint("http://192.168.5.4:52004/"));
        QVERIFY(parseEndpoint("fd01::1", 46899));
        QVERIFY(parseEndpoint("[fd01::1]:46899"));
        QVERIFY(parseEndpoint("127.0.0.1:444"));
        for (const auto &text :
             {"localhost:23", "0.0.0.0:4", "172.15.0.1:9", "172.32.3.9:9", "192.169.0.3:9", "10.1.2.3",
              "10.2.0.1:0", "10.1.0.1:65536", "https://10.2.3.4:7", "10.2.3.4:7/path", "10.2.3.4:7?query",
              "10.2.3.4:7#abc", "name@10.2.3.4:7", "127.1:333", "[fe80::1]:4"})
            QVERIFY2(!parseEndpoint(text), text);
    }

    void pairedTv() {
        TvReceiver receiver;
        QVERIFY(!receiver.isListening());
        QVERIFY(receiver.start(QHostAddress::LocalHost));
        const auto address = QString("127.0.0.1:%1").arg(receiver.serverPort());
        TvSender sender;
        QSignalSpy accepted(&sender, &TvSender::sent);
        QSignalSpy failed(&sender, &TvSender::failed);
        QSignalSpy loads(&receiver, &TvReceiver::loadRequested);
        const auto code = receiver.code();
        QCOMPARE(code.size(), 6);
        sender.pair(address, code);
        QVERIFY(sender.busy());
        QTRY_VERIFY(sender.paired());
        QVERIFY(receiver.paired());
        QVERIFY(receiver.code().isEmpty());
        QCOMPARE(accepted.takeFirst().first().toString(), "pair");
        sender.load("abcdefgh-12", 8500, false);
        QTRY_COMPARE(loads.size(), 1);
        QCOMPARE(loads.first().at(0).toString(), "abcdefgh-12");
        QCOMPARE(loads.first().at(1).toLongLong(), 8000);
        QCOMPARE(loads.first().at(2).toBool(), false);
        QTRY_COMPARE(accepted.size(), 1);
        QCOMPARE(accepted.takeFirst().first().toString(), "load");
        sender.disconnectFromTv();
        QTRY_VERIFY(!sender.paired());
        QVERIFY(!receiver.isListening());
        QVERIFY(!receiver.paired());
        QCOMPARE(failed.size(), 0);
    }

    void invalidTvInputDoesNotConnect() {
        TvSender sender;
        QSignalSpy failed(&sender, &TvSender::failed);
        sender.pair("127.0.0.1:1234", "123");
        QCOMPARE(failed.size(), 1);
        QVERIFY(!sender.busy());
        QVERIFY(!sender.paired());
        QVERIFY(!validVideoId("local-file.mp4"));
    }

    void androidChunkedPairing() {
        TvReceiver receiver;
        QVERIFY(receiver.start(QHostAddress::LocalHost));
        QTcpSocket client;
        client.setProxy(QNetworkProxy::NoProxy);
        client.connectToHost(QHostAddress::LocalHost, receiver.serverPort());
        QTRY_COMPARE(client.state(), QAbstractSocket::ConnectedState);
        const auto body =
            QJsonDocument(QJsonObject{{"code", receiver.code()}}).toJson(QJsonDocument::Compact);
        client.write("POST /pair HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\n\r\n");
        client.write(QByteArray::number(body.size(), 16) + "\r\n" + body + "\r\n");
        QTRY_COMPARE(client.bytesToWrite(), 0);
        QVERIFY(!receiver.paired());
        client.write("0\r\n\r\n");
        QTRY_VERIFY(receiver.paired());
        QTRY_COMPARE(client.state(), QAbstractSocket::UnconnectedState);
        QVERIFY(client.readAll().startsWith("HTTP/1.1 200 OK"));
        receiver.stop();
        QVERIFY(!receiver.paired());
    }

    void localMedia() {
        QTemporaryDir library;
        QFile file(library.filePath("fixture.mp4"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        QByteArray bytes(256 * 1024, 'a');
        bytes.replace(149952, 4, "test");
        QCOMPARE(file.write(bytes), bytes.size());
        file.close();
        Source source;
        source.item.kind = Kind::LocalVideo;
        source.item.url = source.url = QUrl::fromLocalFile(file.fileName());
        auto media = progressiveMedia(source);
        QVERIFY(media);
        Relay relay;
        const auto url = relay.open(QHostAddress::LocalHost, QHostAddress::LocalHost, *media);
        QCOMPARE(url.host(), "127.0.0.1");
        QVERIFY(!url.path().contains("fixture"));
        QNetworkAccessManager client;
        client.setProxy(QNetworkProxy::NoProxy);
        auto request = singleRequest(url);
        auto *head = client.head(request);
        QTRY_VERIFY(head->isFinished());
        QCOMPARE(head->rawHeader("Content-Length"), QByteArray::number(bytes.size()));
        QVERIFY(!relay.servedMedia());
        request.setRawHeader("Range", "bytes=149952-149955");
        auto *part = client.get(request);
        QTRY_VERIFY(part->isFinished());
        QCOMPARE(part->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt(), 206);
        QCOMPARE(part->readAll(), "test");
        QVERIFY(relay.servedMedia());
        auto *full = client.get(singleRequest(url));
        QTRY_VERIFY(full->isFinished());
        QCOMPARE(full->readAll(), bytes);
        relay.stop();
        QVERIFY(!relay.isListening());
    }

    void streamContract() {
        Source source;
        Stream video;
        video.mime = "video/mp4";
        source.url = video.url = QUrl("http://127.0.0.1:8000/stream");
        source.formats.append(video);
        QVERIFY(!progressiveMedia(source));
        source.lease = std::make_shared<int>(0);
        QVERIFY(progressiveMedia(source));
        source.extra["castTracks"] = QJsonArray{QJsonObject{{"type", "video/mp4; codecs=\"avc1.64001f\""}}};
        QVERIFY(!progressiveMedia(source));
        source.extra["castTracks"] =
            QJsonArray{QJsonObject{{"type", "video/mp4; codecs=\"avc1.64001f, mp4a.40.2\""}}};
        QVERIFY(progressiveMedia(source));
        source.formats[0].videoOnly = true;
        QVERIFY(!progressiveMedia(source));
        source.formats[0].videoOnly = false;
        source.formats[0].url.setPort(8001);
        QVERIFY(!progressiveMedia(source));
    }

    void dashMetadata() {
        auto source = dashSource(8000);
        const auto media = adaptiveMedia(source, 93250);
        QVERIFY(media);
        QCOMPARE(media->mime(), "application/dash+xml");
        QCOMPARE(media->tracks.size(), 3);
        QVERIFY(!media->manifest.contains("127.0.0.1"));
        QVERIFY(!media->manifest.contains("http:"));
        QXmlStreamReader xml(media->manifest);
        QStringList urls;
        while (!xml.atEnd()) {
            xml.readNext();
            if (xml.isStartElement() && xml.name() == QStringLiteral("BaseURL"))
                urls.append(xml.readElementText());
        }
        QVERIFY(!xml.hasError());
        QCOMPARE(urls, QStringList({"media/137", "media/140", "caption.vtt"}));
        QVERIFY(media->manifest.contains("PT93.250S"));
        QVERIFY(!adaptiveMedia(source, 0));
        source.formats[0].size = 256;
        QVERIFY(!adaptiveMedia(source, 93250));
        source.formats[0].size = 20000;
        source.formats[0].url.setPort(8001);
        QVERIFY(!adaptiveMedia(source, 93250));
    }

    void leasedMediaRelay() {
        QTcpServer upstream;
        upstream.setProxy(QNetworkProxy::NoProxy);
        QVERIFY(upstream.listen(QHostAddress::LocalHost));
        auto source = dashSource(upstream.serverPort());
        std::weak_ptr<void> lease = source.lease;
        auto media = adaptiveMedia(source, 60000);
        QVERIFY(media);
        Relay relay;
        const auto manifest = relay.open(QHostAddress::LocalHost, QHostAddress::LocalHost, std::move(*media));
        media.reset();
        source = {};
        QVERIFY(!lease.expired());
        QNetworkAccessManager client;
        client.setProxy(QNetworkProxy::NoProxy);
        auto *index = client.get(singleRequest(manifest));
        QTRY_VERIFY(index->isFinished());
        QVERIFY(index->readAll().contains("media/137"));
        QVERIFY(!relay.servedMedia());
        auto *caption = client.get(singleRequest(manifest.resolved(QUrl("caption.vtt"))));
        QTRY_VERIFY(upstream.hasPendingConnections());
        auto *text = upstream.nextPendingConnection();
        QTRY_VERIFY(text->peek(8192).contains("\r\n\r\n"));
        QVERIFY(text->readAll().startsWith("GET /captions.vtt HTTP/1.1"));
        text->write("HTTP/1.1 200 OK\r\nContent-Type: text/vtt\r\nContent-Length: 8\r\n"
                    "Connection: close\r\n\r\nWEBVTT\n\n");
        text->disconnectFromHost();
        QTRY_VERIFY(caption->isFinished());
        QCOMPARE(caption->readAll(), "WEBVTT\n\n");
        QVERIFY(!relay.servedMedia());
        auto request = singleRequest(manifest.resolved(QUrl("media/137")));
        request.setRawHeader("Range", "bytes=100-103");
        auto *part = client.get(request);
        QTRY_VERIFY(upstream.hasPendingConnections());
        auto *peer = upstream.nextPendingConnection();
        QTRY_VERIFY(peer->peek(8192).contains("\r\n\r\n"));
        const auto headers = peer->readAll().toLower();
        QVERIFY(headers.startsWith("get /video http/1.1"));
        QVERIFY(headers.contains("range: bytes=100-103"));
        peer->write("HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\n"
                    "Content-Length: 4\r\nContent-Range: bytes 100-103/20000\r\n"
                    "X-Fixture: upstream\r\nConnection: close\r\n\r\ndata");
        peer->disconnectFromHost();
        QTRY_VERIFY(part->isFinished());
        QCOMPARE(part->readAll(), "data");
        QCOMPARE(part->rawHeader("Content-Range"), "bytes 100-103/20000");
        QVERIFY(part->rawHeader("X-Fixture").isEmpty());
        QVERIFY(relay.servedMedia());
        relay.stop();
        QVERIFY(lease.expired());
    }

    void fcastPlayback_data() {
        QTest::addColumn<bool>("replaced");
        QTest::addColumn<bool>("fallback");
        QTest::newRow("stop from desktop") << false << false;
        QTest::newRow("new sender owns receiver") << true << false;
        QTest::newRow("receiver only supports progressive") << false << true;
    }

    void fcastPlayback() {
        QFETCH(bool, replaced);
        QFETCH(bool, fallback);
        QTemporaryDir library;
        QFile file(library.filePath("fixture.mp4"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        QCOMPARE(file.write("media fixture"), 13);
        file.close();
        Source source;
        source.item.kind = Kind::LocalVideo;
        source.item.url = source.url = QUrl::fromLocalFile(file.fileName());
        const auto media = progressiveMedia(source);
        QVERIFY(media);
        QTcpServer device;
        device.setProxy(QNetworkProxy::NoProxy);
        QVERIFY(device.listen(QHostAddress::LocalHost));
        Fcast session;
        QSignalSpy activated(&session, &Fcast::activated);
        QSignalSpy finished(&session, &Fcast::finished);
        const Endpoint endpoint{QHostAddress::LocalHost, device.serverPort()};
        if (fallback) {
            const auto dash = adaptiveMedia(dashSource(device.serverPort()), 60000);
            QVERIFY(dash);
            session.start(endpoint, *dash, "Example", 1250, media);
        } else {
            session.start(endpoint, *media, "Example", 1250);
        }
        QTRY_VERIFY(device.hasPendingConnections());
        auto *peer = device.nextPendingConnection();
        QTRY_VERIFY(hasFrame(peer));
        QCOMPARE(readFrame(peer), frame(11, {{"version", 3}}));
        QTRY_VERIFY(hasFrame(peer));
        QCOMPARE(readFrame(peer), frame(12));
        const auto announce = frame(11, {{"version", 3}});
        peer->write(announce.first(2));
        QTRY_COMPARE(peer->bytesToWrite(), 0);
        peer->write(announce.sliced(2) + frame(13));
        QTRY_VERIFY(hasFrame(peer));
        QCOMPARE(readFrame(peer), frame(14, {{"appName", "Videre"}}));
        QTRY_VERIFY(hasFrame(peer));
        if (fallback) {
            const auto manifest = readFrame(peer);
            QCOMPARE(manifest[4], 1);
            QVERIFY(manifest.contains("application/dash+xml"));
            peer->write(frame(9));
            QTRY_VERIFY(hasFrame(peer));
        }
        const auto load = readFrame(peer);
        QCOMPARE(load[4], 1);
        const auto data = QJsonDocument::fromJson(load.sliced(5)).object();
        QCOMPARE(data.value("container").toString(), "video/mp4");
        QCOMPARE(data.value("time").toDouble(), 1.25);
        const auto url = QUrl(data.value("url").toString());
        QCOMPARE(url.host(), "127.0.0.1");
        QVERIFY(!load.contains("fixture"));
        const auto first = frame(6, {{"state", 1}, {"time", 1.25}});
        const auto next = frame(6, {{"state", 1}, {"time", 1.5}});
        peer->write(first + next + frame(12));
        QTRY_VERIFY(hasFrame(peer));
        QCOMPARE(readFrame(peer), frame(13));
        QCOMPARE(activated.size(), 0);
        QNetworkAccessManager client;
        client.setProxy(QNetworkProxy::NoProxy);
        auto *request = client.get(singleRequest(url));
        QTRY_VERIFY(request->isFinished());
        QCOMPARE(request->readAll(), "media fixture");
        peer->write(frame(15, {{"playData", data}}) + first + next);
        QTRY_COMPARE(activated.size(), 1);
        QCOMPARE(session.positionMs(), 1500);
        session.pause(true);
        session.seek(3250);
        session.pause(false);
        QTRY_VERIFY(hasFrame(peer));
        QCOMPARE(readFrame(peer), frame(2));
        QTRY_VERIFY(hasFrame(peer));
        QCOMPARE(readFrame(peer), frame(5, {{"time", 3.25}}));
        QTRY_VERIFY(hasFrame(peer));
        QCOMPARE(readFrame(peer), frame(3));
        if (replaced) {
            peer->write(frame(15, {{"url", "another-sender"}}));
            QTRY_COMPARE(finished.size(), 1);
            QVERIFY(!finished.first().first().toString().isEmpty());
            QTRY_COMPARE(peer->state(), QAbstractSocket::UnconnectedState);
            QCOMPARE(peer->bytesAvailable(), 0);
        } else {
            session.stop();
            QTRY_VERIFY(hasFrame(peer));
            QCOMPARE(readFrame(peer), frame(4));
            QCOMPARE(finished.size(), 1);
            QVERIFY(finished.first().first().toString().isEmpty());
        }
        QVERIFY(!session.active());
    }
};

QTEST_GUILESS_MAIN(CastTest)
#include "test_cast.moc"
