#include "network/streams.h"
#include "network/stream_audio.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkAccessManager>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QPointer>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTimer>
#include <QtTest>
#include <algorithm>
#include <cstring>
#include <utility>

using namespace videre;

namespace {
class FixtureReply final : public QNetworkReply {
  public:
    FixtureReply(QObject *parent, const QNetworkRequest &request, const QByteArray &redirect,
                 const QByteArray &type)
        : QNetworkReply(parent) {
        setUrl(request.url());
        setRequest(request);
        setAttribute(QNetworkRequest::HttpStatusCodeAttribute, redirect.isEmpty() ? 200 : 307);
        if (!redirect.isEmpty()) {
            setRawHeader("Location", redirect);
        } else {
            setRawHeader("Content-Type", type);
            setRawHeader("Content-Length", "4");
            bytes = "DATA";
        }
        open(ReadOnly | Unbuffered);
        QTimer::singleShot(0, this, [this] {
            setFinished(true);
            emit finished();
        });
    }

    void abort() override { setFinished(true); }
    qint64 bytesAvailable() const override { return bytes.size() + QNetworkReply::bytesAvailable(); }

  private:
    qint64 readData(char *data, qint64 length) override {
        if (bytes.isEmpty())
            return -1;
        const auto size = std::min<qint64>(length, bytes.size());
        std::memcpy(data, bytes.constData(), size);
        bytes.remove(0, size);
        return size;
    }

    QByteArray bytes;
};

class FixtureManager final : public QNetworkAccessManager {
  public:
    QList<QNetworkRequest> sent;
    QList<QByteArray> redirects;
    QByteArray type = "video/mp4";

  private:
    QNetworkReply *createRequest(Operation, const QNetworkRequest &request, QIODevice *) override {
        sent.append(request);
        return new FixtureReply(this, request, redirects.isEmpty() ? QByteArray{} : redirects.takeFirst(),
                                type);
    }
};

QJsonObject format(const QString &url, const QString &type = "video/mp4", int height = 360) {
    return {{"type", type}, {"url", url}, {"height", height}, {"itag", "18"}};
}
}

class StreamsTest : public QObject {
    Q_OBJECT
    Streams streams;
    QTcpServer origin;
    QTcpServer foreign;
    QNetworkAccessManager manager;
    QNetworkAccessManager player;
    Instance instance;
    MediaItem item;
    QList<QByteArray> requests;
    QByteArray response;
    QPointer<QTcpSocket> pending;

    Source resolve(QJsonObject metadata, bool audio = false, bool download = false,
                   PlaybackQuality quality = {}) {
        if (!metadata.contains("videoId"))
            metadata.insert("videoId", item.id);
        return streams.resolve(metadata, item, instance, &manager, {{"X-Test", "fixture"}}, audio, download,
                               quality);
    }

    Source video(const QString &path = "/videoplayback?a=1&b=2") {
        return resolve({{"formatStreams", QJsonArray{format(path)}}});
    }

    QNetworkReply *fetch(const QUrl &url, const QByteArray &range = {}, bool head = false) {
        QNetworkRequest request(url);
        request.setRawHeader("X-Decoder", "private");
        if (!range.isEmpty())
            request.setRawHeader("Range", range);
        return head ? player.head(request) : player.get(request);
    }

    void playlist(const QByteArray &body) {
        response = "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: " +
                   QByteArray::number(body.size()) + "\r\nConnection: close\r\n\r\n" + body;
    }

    static bool completed(QNetworkReply *reply) {
        QSignalSpy spy(reply, &QNetworkReply::finished);
        return reply->isFinished() || spy.wait(3000);
    }

    static int status(QNetworkReply *reply) {
        return reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    }

  private slots:
    void initTestCase() {
        for (auto client : {&manager, &player})
            client->setProxy(QNetworkProxy::NoProxy);
        QVERIFY(origin.listen(QHostAddress::LocalHost));
        QVERIFY(foreign.listen(QHostAddress::LocalHost));
        instance.url = QUrl(QStringLiteral("http://127.0.0.1:%1").arg(origin.serverPort()));
        instance.id = "selected";
        item.id = "QAfixture01";
        connect(&origin, &QTcpServer::newConnection, this, [this] {
            auto *socket = origin.nextPendingConnection();
            connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
            connect(socket, &QTcpSocket::readyRead, this, [this, socket] {
                if (!socket->peek(socket->bytesAvailable()).contains("\r\n\r\n"))
                    return;
                const auto request = socket->readAll();
                requests.append(request);
                if (response.isEmpty()) {
                    pending = socket;
                    return;
                }
                socket->write(response);
                socket->disconnectFromHost();
            });
        });
    }

    void init() {
        requests.clear();
        response = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nSet-Cookie: private=test\r\n"
                   "Content-Length: 4\r\nConnection: close\r\n\r\nDATA";
    }

    void passiveAudioOnlyUsesSelectedTrack() {
        QObject app;
        StreamAudio observer(&app);
        QCOMPARE(StreamAudio::find(app), &observer);
        streams.setAudioObserver(&observer);
        auto selected = item;
        selected.isPublic = true;
        const QJsonObject metadata{
            {"videoId", item.id},
            {"adaptiveFormats", QJsonArray{format("/video.mp4"), format("/track.m4a", "audio/mp4")}}};
        const auto source = streams.resolve(metadata, selected, instance, &manager, {}, false, false);
        const auto other = streams.resolve(metadata, selected, instance, &manager, {}, false, false);
        QVERIFY(!source.audioUrl.isEmpty());
        QList<QByteArray> bodies;
        observer.watch(source, this, [&](QByteArray data) { bodies.append(data); });
        QVERIFY(requests.isEmpty());
        for (const auto &url : {source.url, other.audioUrl}) {
            auto *reply = fetch(url);
            QVERIFY(completed(reply));
            QCOMPARE(reply->readAll(), "DATA");
        }
        QVERIFY(bodies.isEmpty());
        const QByteArray payload(300 * 1024, 'a');
        response = "HTTP/1.1 200 OK\r\nContent-Type: audio/mp4\r\nContent-Length: " +
                   QByteArray::number(payload.size()) + "\r\nConnection: close\r\n\r\n" + payload;
        auto *audio = fetch(source.audioUrl);
        QVERIFY(completed(audio));
        QCOMPARE(audio->readAll(), payload);
        QTRY_COMPARE(bodies.size(), 1);
        QCOMPARE(bodies.first(), payload);
        QVERIFY(completed(fetch(source.audioUrl)));
        QCOMPARE(bodies.size(), 1);
        QCOMPARE(requests.size(), 4);
    }

    void passiveAudioResponse_data() {
        QTest::addColumn<QByteArray>("headers");
        QTest::addColumn<bool>("accepted");
        QTest::addColumn<bool>("interrupted");
        QTest::newRow("entire") << QByteArray("200 OK\r\nContent-Length: 4") << true << false;
        QTest::newRow("entire-range")
            << QByteArray("206 Partial Content\r\nContent-Length: 4\r\nContent-Range: bytes 0-3/4") << true << false;
        QTest::newRow("range-total-only")
            << QByteArray("206 Partial Content\r\nContent-Range: bytes 0-3/4") << true << false;
        QTest::newRow("unexpected-range")
            << QByteArray("200 OK\r\nContent-Length: 4\r\nContent-Range: bytes 0-3/8") << false << false;
        QTest::newRow("unknown") << QByteArray("200 OK") << false << false;
        QTest::newRow("partial")
            << QByteArray("206 Partial Content\r\nContent-Length: 4\r\nContent-Range: bytes 0-3/8") << false << false;
        QTest::newRow("offset")
            << QByteArray("206 Partial Content\r\nContent-Length: 4\r\nContent-Range: bytes 1-4/5") << false << false;
        QTest::newRow("conflict")
            << QByteArray("206 Partial Content\r\nContent-Length: 4\r\nContent-Range: bytes 0-2/3") << false << false;
        QTest::newRow("interrupted") << QByteArray("200 OK\r\nContent-Length: 10") << false << true;
    }

    void passiveAudioResponse() {
        QFETCH(QByteArray, headers);
        QFETCH(bool, accepted);
        QFETCH(bool, interrupted);
        StreamAudio observer;
        streams.setAudioObserver(&observer);
        auto selected = item;
        selected.isPublic = true;
        const QJsonObject metadata{{"videoId", item.id}, {"formatStreams", QJsonArray{format("/clip.mp4")}}};
        const auto source = streams.resolve(metadata, selected, instance, &manager, {}, false, false);
        QByteArray observed;
        observer.watch(source, this, [&](QByteArray body) { observed = std::move(body); });
        response = "HTTP/1.1 " + headers + "\r\nContent-Type: video/mp4\r\nConnection: close\r\n\r\nDATA";
        if (interrupted) {
            const auto partial = std::exchange(response, {});
            pending.clear();
            QTcpSocket client;
            client.setProxy(QNetworkProxy::NoProxy);
            client.connectToHost(QHostAddress::LocalHost, source.url.port());
            QTRY_COMPARE(client.state(), QAbstractSocket::ConnectedState);
            const auto request = "GET " + source.url.path().toLatin1() + " HTTP/1.1\r\nHost: " +
                                 source.url.authority().toLatin1() + "\r\nRange: bytes=0-\r\nConnection: close\r\n\r\n";
            QCOMPARE(client.write(request), request.size());
            QTRY_VERIFY(pending);
            QCOMPARE(pending->write(partial), partial.size());
            QTRY_VERIFY(client.peek(client.bytesAvailable()).endsWith("\r\n\r\nDATA"));
            QVERIFY(client.readAll().contains("Content-Length: 10\r\n"));
            pending->disconnectFromHost();
            QTRY_COMPARE(client.state(), QAbstractSocket::UnconnectedState);
            QVERIFY(source.retryable());
            QVERIFY(requests.first().startsWith("GET /clip.mp4 "));
        } else {
            auto *reply = fetch(source.url, "bytes=0-");
            QVERIFY(completed(reply));
            QCOMPARE(reply->readAll(), "DATA");
        }
        QCoreApplication::sendPostedEvents(&observer, QEvent::MetaCall);
        QCOMPARE(observed, accepted ? QByteArray("DATA") : QByteArray{});
        QCOMPARE(requests.size(), 1);
    }

    void passiveAudioIgnoresIneligibleSources() {
        StreamAudio observer;
        streams.setAudioObserver(&observer);
        auto selected = item;
        selected.isPublic = true;
        auto large = format("/large.mp4");
        large.insert("clen", qint64(StreamAudio::limit + 1));
        const QJsonObject metadata{{"videoId", item.id}, {"formatStreams", QJsonArray{format("/clip.mp4")}}};
        auto restricted = metadata;
        restricted.insert("isListed", false);
        auto live = metadata;
        live.insert("liveNow", true);
        auto oversized = metadata;
        oversized.insert("formatStreams", QJsonArray{large});
        int count = 0;
        for (const auto &source : {
                 streams.resolve(metadata, selected, instance, &manager, {{"X-Test", "fixture"}}, false, false),
                 streams.resolve(metadata, selected, instance, &manager, {}, false, true),
                 streams.resolve(restricted, selected, instance, &manager, {}, false, false),
                 streams.resolve(live, selected, instance, &manager, {}, false, false),
                 streams.resolve(oversized, selected, instance, &manager, {}, false, false)}) {
            QVERIFY(source.lease);
            observer.watch(source, this, [&](QByteArray) { ++count; });
            QVERIFY(completed(fetch(source.url)));
        }
        QCoreApplication::sendPostedEvents(&observer, QEvent::MetaCall);
        QCOMPARE(count, 0);
        QCOMPARE(requests.size(), 5);
    }

    void passiveAudioCancelledMidBody_data() {
        QTest::addColumn<bool>("destroy");
        QTest::newRow("clear-and-replace") << false;
        QTest::newRow("destroy-owner") << true;
    }

    void passiveAudioCancelledMidBody() {
        QFETCH(bool, destroy);
        StreamAudio observer;
        streams.setAudioObserver(&observer);
        auto selected = item;
        selected.isPublic = true;
        const QJsonObject metadata{{"videoId", item.id}, {"formatStreams", QJsonArray{format("/clip.mp4")}}};
        const auto source = streams.resolve(metadata, selected, instance, &manager, {}, false, false);
        int count = 0;
        response.clear();
        auto owner = std::make_unique<QObject>();
        observer.watch(source, owner.get(), [&](QByteArray) { ++count; });
        auto *reply = fetch(source.url);
        QTRY_VERIFY(pending);
        pending->write("HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Length: 4\r\n\r\nDA");
        QTRY_COMPARE(reply->bytesAvailable(), 2);
        if (destroy) {
            owner.reset();
        } else {
            observer.clear(owner.get());
            observer.watch(source, this, [&](QByteArray) { ++count; });
        }
        pending->write("TA");
        pending->disconnectFromHost();
        QVERIFY(completed(reply));
        QCOMPARE(reply->readAll(), "DATA");
        QCoreApplication::sendPostedEvents(&observer, QEvent::MetaCall);
        QCOMPARE(count, 0);
        QCOMPARE(requests.size(), 1);
    }

    void adaptiveSelectionAndDownloads() {
        auto audio = format("/videoplayback?itag=140", "audio/mp4", 0);
        audio.insert("bitrate", "128000");
        audio.insert("clen", "4294967297");
        audio.insert("audioTrack",
                     QJsonObject{{"id", "en.1"}, {"displayName", "English"}, {"audioIsDefault", true}});
        auto alternate = format("/videoplayback?itag=141", "audio/mp4", 0);
        alternate.insert("bitrate", 245000);
        auto hd = format("/videoplayback?itag=137", "video/mp4", 1080);
        const QJsonObject metadata{{"formatStreams", QJsonArray{format("/videoplayback?itag=18")}},
                                   {"adaptiveFormats", QJsonArray{alternate, audio, hd}}};
        const auto watch = resolve(metadata);
        QVERIFY2(watch.error.isEmpty(), qPrintable(watch.error));
        QCOMPARE(watch.formats.size(), 4);
        QCOMPARE(watch.url, watch.formats.first().url);
        QVERIFY(watch.formats.first().videoOnly);
        QCOMPARE(watch.formats.first().label, "1080p");
        QCOMPARE(watch.audioUrl, watch.formats.at(2).url);
        QCOMPARE(watch.formats.at(2).language, "en");
        QCOMPARE(watch.formats.at(2).size, 4294967297LL);
        for (const auto &stream : watch.formats) {
            QCOMPARE(stream.url.host(), "127.0.0.1");
            QVERIFY(!stream.url.hasQuery());
            QVERIFY(stream.headers.isEmpty());
            QVERIFY(stream.url.port() != origin.serverPort());
        }
        const auto music = resolve(metadata, true);
        QVERIFY(music.audioUrl.isEmpty());
        QCOMPARE(music.url, music.formats.at(1).url);
        auto *track = fetch(music.url);
        QVERIFY(completed(track));
        QCOMPARE(track->readAll(), "DATA");
        QVERIFY(requests.first().startsWith("GET /videoplayback?itag=140 "));
        const auto download = resolve(metadata, false, true);
        QCOMPARE(download.formats.size(), 4);
        QCOMPARE(download.formats.first().label, "1080p");
        QCOMPARE(download.formats.at(1).label, "360p");
        QCOMPARE(download.url, download.formats.first().url);
        QCOMPARE(download.audioUrl, download.formats.at(2).url);
        QCOMPARE(download.formats.at(2).language, "en");
        const auto progressive =
            resolve({{"formatStreams", metadata.value("formatStreams")}, {"adaptiveFormats", QJsonArray{hd}}},
                    false, true);
        QCOMPARE(progressive.formats.size(), 1);
        QCOMPARE(progressive.formats.first().label, "360p");
        QVERIFY(progressive.audioUrl.isEmpty());
        const auto audioDownload = resolve(metadata, true, true);
        QVERIFY(!audioDownload.url.isEmpty());
        QCOMPARE(audioDownload.formats.size(), 2);
        QVERIFY(audioDownload.formats.first().audioOnly);
        QVERIFY(!resolve({{"adaptiveFormats", QJsonArray{hd}}}, false, true).error.isEmpty());
        QVERIFY(!resolve({{"adaptiveFormats", QJsonArray{audio}}}, false, true).error.isEmpty());
        QVERIFY(!resolve({{"adaptiveFormats", QJsonArray{hd}}}).error.isEmpty());
        QVERIFY(!resolve({{"adaptiveFormats", QJsonArray{audio}}}).error.isEmpty());
    }

    void initialPlaybackQuality_data() {
        QTest::addColumn<int>("height");
        QTest::addColumn<int>("kbps");
        QTest::addColumn<int>("videoIndex");
        QTest::addColumn<int>("audioIndex");
        QTest::newRow("best") << 0 << 0 << 0 << 4;
        QTest::newRow("exact") << 480 << 128 << 1 << 5;
        QTest::newRow("between") << 720 << 127 << 1 << 6;
        QTest::newRow("below-smallest") << 240 << 32 << 2 << 6;
        QTest::newRow("progressive") << 360 << 192 << 2 << 4;
        QTest::newRow("above-best") << 2160 << 256 << 0 << 4;
        QTest::newRow("data-saver") << PlaybackQuality::dataSaver << PlaybackQuality::dataSaver << 2 << 6;
        QTest::newRow("audio-only-limit") << 0 << 96 << 0 << 6;
        QTest::newRow("video-only-limit") << 720 << 0 << 1 << 4;
    }

    void initialPlaybackQuality() {
        QFETCH(int, height);
        QFETCH(int, kbps);
        QFETCH(int, videoIndex);
        QFETCH(int, audioIndex);
        const auto audio = [](const QString &path, int bitrate, const QString &id) {
            auto track = format(path, "audio/mp4", 0);
            track.insert("bitrate", QString::number(bitrate));
            track.insert("audioTrack", QJsonObject{{"audioIsDefault", true}, {"id", id}});
            return track;
        };
        const QJsonArray adaptive{
            format("/high.mp4", "video/mp4", 1080), format("/mid.mp4", "video/mp4", 480),
            format("/unknown.mp4", "video/mp4", 0), audio("/high.m4a", 192000, "en.1"),
            audio("/mid.m4a", 128000, "en.1"),      audio("/low.m4a", 64000, "en.1"),
            audio("/unknown.m4a", 0, "en.1"),       audio("/dub.m4a", 48000, "de.1")};
        const QJsonObject metadata{{"formatStreams", QJsonArray{format("/movie.mp4")}},
                                   {"adaptiveFormats", adaptive}};
        const PlaybackQuality quality{height, kbps};
        const auto source = resolve(metadata, false, false, quality);
        QCOMPARE(source.formats.size(), 9);
        QCOMPARE(source.url, source.formats.at(videoIndex).url);
        if (source.formats.at(videoIndex).videoOnly)
            QCOMPARE(source.audioUrl, source.formats.at(audioIndex).url);
        else
            QVERIFY(source.audioUrl.isEmpty());
        const auto best = resolve(metadata);
        QCOMPARE(source.formats.size(), best.formats.size());
        QCOMPARE(source.extra.value("castTracks"), best.extra.value("castTracks"));
        for (qsizetype i = 0; i < best.formats.size(); ++i) {
            QCOMPARE(source.formats.at(i).label, best.formats.at(i).label);
            QCOMPARE(source.formats.at(i).language, best.formats.at(i).language);
        }
        const auto music = resolve(metadata, true, false, quality);
        QCOMPARE(music.formats.size(), 6);
        QCOMPARE(music.url, music.formats.at(audioIndex - 3).url);
        QCOMPARE(music.formats.at(audioIndex - 3).language, "en");
        QVERIFY(music.audioUrl.isEmpty());
        QVERIFY(requests.isEmpty());
    }

    void playbackHeightFallsBackToResolutionOrSize() {
        auto mid = format("/mid.mp4");
        mid.remove("height");
        mid.insert("qualityLabel", "");
        mid.insert("resolution", "720p");
        const auto verify = [&] {
            const QJsonArray formats{format("/high.mp4", "video/mp4", 1080), mid, format("/low.mp4")};
            const auto source = resolve({{"formatStreams", formats}}, false, false, {720, 0});
            QCOMPARE(source.formats.size(), 3);
            QCOMPARE(source.formats.at(1).label, "720p");
            QCOMPARE(source.url, source.formats.at(1).url);
        };
        verify();
        mid.remove("qualityLabel");
        mid.remove("resolution");
        mid.insert("size", "1280x720");
        verify();
        QVERIFY(requests.isEmpty());
    }

    void musicKeepsStreamAdmissionAndProgressiveFallback() {
        const auto picture = format("/videoplayback?itag=137", "video/mp4", 1080);
        const auto duplicate = format("/videoplayback?itag=137", "audio/mp4", 0);
        QJsonObject metadata{{"adaptiveFormats", QJsonArray{picture, duplicate}}};
        const auto audio = resolve(metadata, true);
        QVERIFY(!audio.lease);
        QVERIFY(audio.extra.value("unsupported").toBool());

        metadata["adaptiveFormats"] = QJsonArray{format("https://other.example/video.mp4"), picture, duplicate};
        const auto blocked = resolve(metadata, true);
        QVERIFY(!blocked.lease);
        QVERIFY(blocked.extra.value("blockedOrigin").toBool());

        metadata["formatStreams"] = QJsonArray{format("/mux.mp4")};
        const auto fallback = resolve(metadata, true);
        QCOMPARE(fallback.formats.size(), 1);
        QCOMPARE(fallback.url, fallback.formats.first().url);
        QVERIFY(!fallback.formats.first().videoOnly);
        QVERIFY(!fallback.formats.first().audioOnly);
        QCOMPARE(fallback.extra.value("castTracks").toArray().size(), 1);
        QVERIFY(requests.isEmpty());
    }

    void qualityCannotChangeTheMuxedSoundtrack() {
        const auto movie = [](int height, const QString &language, bool preferred) {
            auto stream = format(QString("/movie-%1.mp4").arg(height), "video/mp4", height);
            stream.insert("audioTrack", QJsonObject{{"audioIsDefault", preferred}, {"id", language}});
            return stream;
        };
        const QJsonObject metadata{
            {"formatStreams",
             QJsonArray{movie(1080, "en.1", true), movie(720, "en.1", true), movie(360, "de.1", false)}}};
        for (const int limit : {360, PlaybackQuality::dataSaver}) {
            const auto source = resolve(metadata, false, false, {limit, 0});
            QCOMPARE(source.formats.size(), 3);
            QCOMPARE(source.url, source.formats.at(1).url);
            QCOMPARE(source.formats.at(1).language, "en");
            QCOMPARE(source.formats.at(2).language, "de");
            QVERIFY(source.audioUrl.isEmpty());
        }
    }

    void qualityDoesNotCapDownloadsOrLeasedLivePlayback() {
        const PlaybackQuality lowest{PlaybackQuality::dataSaver, PlaybackQuality::dataSaver};
        auto high = format("/high.m4a", "audio/mp4", 0);
        high.insert("bitrate", 192000);
        auto low = format("/low.m4a", "audio/mp4", 0);
        low.insert("bitrate", 64000);
        QJsonObject metadata{
            {"formatStreams", QJsonArray{format("/movie.mp4")}},
            {"adaptiveFormats", QJsonArray{format("/high.mp4", "video/mp4", 1080), high, low}}};
        const auto download = resolve(metadata, false, true, lowest);
        QCOMPARE(download.formats.size(), 4);
        QCOMPARE(download.url, download.formats.first().url);
        QCOMPARE(download.audioUrl, download.formats.at(2).url);
        const auto sound = resolve(metadata, true, true, lowest);
        QCOMPARE(sound.formats.size(), 2);
        QCOMPARE(sound.url, sound.formats.first().url);
        metadata.insert("liveNow", true);
        metadata.insert("hlsUrl", "/live.m3u8");
        for (const bool audio : {false, true}) {
            const auto live = resolve(metadata, audio, false, lowest);
            QVERIFY(live.extra.value("leasedHls").toBool());
            QCOMPARE(live.url, live.formats.first().url);
            QVERIFY(live.audioUrl.isEmpty());
        }
    }

    void adaptiveVideoDownloadUsesOneApprovedLease() {
        const auto hd = format("/videoplayback?itag=137", "video/mp4", 1080);
        auto audio = format("/videoplayback?itag=140", "audio/mp4", 0);
        audio.insert("bitrate", 128000);
        auto opus = format("/videoplayback?itag=251", "audio/webm", 0);
        opus.insert("bitrate", 160000);
        const QJsonObject metadata{{"adaptiveFormats", QJsonArray{opus, audio, hd}}};
        const auto source = resolve(metadata, false, true);
        QVERIFY2(source.error.isEmpty(), qPrintable(source.error));
        QVERIFY(source.lease);
        QCOMPARE(source.formats.size(), 3);
        QCOMPARE(source.url, source.formats.first().url);
        QCOMPARE(source.audioUrl, source.formats.at(1).url);
        QVERIFY(source.url != source.audioUrl);
        QVERIFY(source.formats.first().videoOnly);
        QVERIFY(source.formats.at(1).audioOnly);
        QCOMPARE(source.formats.first().mime, "video/mp4");
        QCOMPARE(source.formats.at(1).mime, "audio/mp4");
        QCOMPARE(source.formats.at(2).mime, "audio/webm");
        QVERIFY(source.headers.isEmpty());
        for (const auto &stream : source.formats) {
            QCOMPARE(stream.url.host(), "127.0.0.1");
            QCOMPARE(stream.url.authority(), source.url.authority());
            QVERIFY(!stream.url.hasQuery());
            QVERIFY(stream.headers.isEmpty());
        }
        QVERIFY(requests.isEmpty());
        auto *video = fetch(source.url);
        QVERIFY(completed(video));
        QCOMPARE(video->readAll(), "DATA");
        response.replace("video/mp4", "audio/mp4");
        auto *sound = fetch(source.audioUrl);
        QVERIFY(completed(sound));
        QCOMPARE(sound->readAll(), "DATA");
        QCOMPARE(requests.size(), 2);
        QVERIFY(requests.first().startsWith("GET /videoplayback?itag=137 "));
        QVERIFY(requests.last().startsWith("GET /videoplayback?itag=140 "));

        const auto mixed = resolve({{"adaptiveFormats", QJsonArray{hd, opus}}}, false, true);
        QCOMPARE(mixed.formats.size(), 2);
        QCOMPARE(mixed.audioUrl, mixed.formats.at(1).url);
        QCOMPARE(mixed.formats.at(1).mime, "audio/webm");
        const auto denied = format("https://other.invalid/videoplayback", "audio/mp4", 0);
        const auto blocked = resolve({{"adaptiveFormats", QJsonArray{hd, denied}}}, false, true);
        QVERIFY(blocked.extra.value("blockedOrigin").toBool());
        QVERIFY(!blocked.lease);
        QVERIFY(!resolve({{"liveNow", true}, {"adaptiveFormats", QJsonArray{hd, audio}}}, false, true).lease);
    }

    void containerPreferenceCannotReplaceTheDefaultSoundtrack() {
        const auto video = format("/picture.mp4", "video/mp4", 1080);
        auto main = format("/original.webm", "audio/webm", 0);
        main.insert("audioTrack", QJsonObject{{"displayName", "Original"}, {"audioIsDefault", true}});
        auto dub = format("/dub.m4a", "audio/mp4", 0);
        dub.insert("audioTrack", QJsonObject{{"displayName", "Dub"}, {"audioIsDefault", false}});
        const auto source = resolve({{"adaptiveFormats", QJsonArray{video, dub, main}}}, false, true);
        QCOMPARE(source.formats.size(), 3);
        QCOMPARE(source.audioUrl, source.formats.at(1).url);
        QCOMPARE(source.formats.at(1).mime, "audio/webm");
        QCOMPARE(source.formats.at(1).label, "Original");
        QCOMPARE(source.formats.at(2).label, "Dub");
    }

    void smallerAdaptiveDownloadKeepsAudioWhenProgressiveIsPreferred() {
        const auto video = format("/low.webm", "video/webm", 240);
        const auto audio = format("/sound.webm", "audio/webm", 0);
        const auto source = resolve({{"formatStreams", QJsonArray{format("/movie.mp4")}},
                                     {"adaptiveFormats", QJsonArray{video, audio}}},
                                    false, true);
        QCOMPARE(source.formats.size(), 3);
        QCOMPARE(source.url, source.formats.first().url);
        QVERIFY(source.audioUrl.isEmpty());
        QVERIFY(!source.formats.first().videoOnly);
        QVERIFY(source.formats.at(1).videoOnly);
        QVERIFY(source.formats.at(2).audioOnly);
        QCOMPARE(source.formats.at(2).url.authority(), source.url.authority());
    }

    void audioOnlyVideoDownloadNeedsAnAudioTrack() {
        const QJsonObject muxed{{"formatStreams", QJsonArray{format("/videoplayback?itag=18")}}};
        const auto download = resolve(muxed, true, true);
        QVERIFY(download.extra.value("unsupported").toBool());
        QVERIFY(download.url.isEmpty());
        QVERIFY(download.formats.isEmpty());
        const auto playback = resolve(muxed, true);
        QVERIFY(!playback.url.isEmpty());
        item.kind = Kind::Song;
        const auto song = resolve(muxed, true, true);
        item.kind = Kind::Video;
        QVERIFY(!song.url.isEmpty());
        QCOMPARE(song.formats.first().mime, "video/mp4");
    }

    void downloadsSkipPlaybackGrantsAndMetadata() {
        const QJsonObject metadata{{"formatStreams", QJsonArray{format("/video.mp4")}},
                                   {"captions", QJsonArray{QJsonObject{{"label", "English"}}}}};
        const auto playback = resolve(metadata);
        QCOMPARE(playback.subtitles.size(), 1);
        QCOMPARE(playback.extra.value("castTracks").toArray().size(), 1);
        const auto download = resolve(metadata, false, true);
        QVERIFY(download.lease);
        QCOMPARE(download.formats.size(), 1);
        QVERIFY(download.subtitles.isEmpty());
        QVERIFY(!download.extra.contains("castTracks"));
    }

    void boundsInitialMediaLinks() {
        QJsonArray captions;
        const QJsonObject track{{"label", "English"}};
        for (int i = 0; i < 4095; ++i)
            captions.append(track);
        const auto streams = QJsonArray{format("/example.mp4")};
        QVERIFY(resolve({{"formatStreams", streams}, {"captions", captions}}).lease);
        captions.append(track);
        const QJsonObject oversized{{"formatStreams", streams}, {"captions", captions}};
        const auto blocked = resolve(oversized);
        QVERIFY(!blocked.lease);
        QVERIFY(!blocked.error.isEmpty());
        QVERIFY(resolve(oversized, false, true).lease);
        QVERIFY(!resolve({{"formatStreams", streams}, {"adaptiveFormats", captions}}, false, true).lease);
        QVERIFY(requests.isEmpty());
    }

    void castingMetadataMatchesSortedFormats() {
        auto hd = format("/videoplayback?ticket=private", "video/mp4; codecs=\"avc1.4d401e\"", 1080);
        hd.insert("itag", 137);
        hd.insert("size", "1920x1080");
        hd.insert("init", "0-499");
        hd.insert("index", "500-999");
        hd.insert("bitrate", "4500000");
        hd.insert("fps", 30);
        hd.insert("unrelated", "private");
        auto audio = format("/videoplayback?ticket=other", "audio/mp4; codecs=\"mp4a.40.2\"", 0);
        audio.insert("itag", "140");
        audio.insert("init", "https://example.invalid/private");
        audio.insert("fps", QJsonObject{{"url", "private"}});
        const auto source = resolve({{"adaptiveFormats", QJsonArray{audio, hd}}});
        const auto tracks = source.extra.value("castTracks").toArray();
        QCOMPARE(tracks.size(), source.formats.size());
        QCOMPARE(tracks.size(), 2);
        QCOMPARE(tracks.first().toObject().size(), 7);
        QCOMPARE(tracks.first().toObject().value("itag").toInt(), 137);
        QCOMPARE(tracks.first().toObject().value("bitrate").toString(), "4500000");
        QCOMPARE(tracks.last().toObject().value("itag").toString(), "140");
        QVERIFY(!tracks.last().toObject().contains("init"));
        QVERIFY(!tracks.last().toObject().contains("fps"));
        QVERIFY(!QJsonDocument(tracks).toJson().contains("private"));
    }

    void noForeignOrAmbiguousMedia() {
        for (const QString &value :
             QStringList{"https://other.invalid/videoplayback", "//other.invalid/audio.mp4",
                         "file:///private.mp4", "https://youtube.com/media.mp4", "/login/media.mp4",
                         "/api/manifest/hls_playlist/id/...", "/playlist.m3u8", "/file.mpd",
                         "/profile/../media.mp4", "/videoplayback/%252e%252e/login", "/videoplayback#abc",
                         "/api/v1/auth/secret.mp4", "/api/v1/videos/file.mp4", "/audio.mp4\\login"}) {
            const auto result = video(value);
            QVERIFY2(!result.error.isEmpty(), qPrintable(value));
            QVERIFY(result.url.isEmpty());
            QVERIFY(result.formats.isEmpty());
        }
        QVERIFY(
            !resolve({{"videoId", "QAfixture02"}, {"formatStreams", QJsonArray{format("/videoplayback")}}})
                 .error.isEmpty());
        const auto blocked = video("https://elsewhere.invalid/videoplayback");
        QVERIFY(blocked.extra.value("blockedOrigin").toBool());
        QVERIFY(!blocked.extra.contains("unsupported"));
        QVERIFY(resolve({}).extra.value("unsupported").toBool());
        const auto original = instance.url;
        instance.url.setPath("/server");
        QVERIFY(!video("/videoplayback").error.isEmpty());
        QVERIFY(video("videoplayback?ticket=fixture").error.isEmpty());
        instance.url = original;
        QVERIFY(requests.isEmpty());
    }

    void relativeStreamsPreserveInstancePrefixAndQuery() {
        auto site = instance;
        site.url.setPath("/server/base/");
        for (const bool music : {false, true}) {
            const auto path = music ? "videoplayback?it=5&it=6&sig=a%2Bb"
                                    : "/server/base/videoplayback?it=5&it=6&sig=a%2Bb";
            const auto row = format(path, music ? "audio/mp4" : "video/mp4");
            const QJsonObject metadata{{"videoId", item.id},
                                       {music ? "adaptiveFormats" : "formatStreams", QJsonArray{row}}};
            const auto source = streams.resolve(metadata, item, site, &manager, {}, music, false);
            QVERIFY2(source.lease, qPrintable(source.error));
            auto *reply = fetch(source.url);
            QVERIFY(completed(reply));
            QCOMPARE(reply->readAll(), "DATA");
            QCOMPARE(requests.size(), 1);
            QVERIFY(requests.takeFirst().startsWith("GET /server/base/videoplayback?it=5&it=6&sig=a%2Bb HTTP/"));
        }
    }

    void hostIsProxiedByInstance() {
        const auto source =
            video("https://r0.googlevideo.com/videoplayback?it=5&it=6&host=other.invalid&sig=a%2Bb");
        QVERIFY(source.error.isEmpty());
        auto *reply = fetch(source.url);
        QVERIFY(completed(reply));
        QCOMPARE(reply->readAll(), "DATA");
        QCOMPARE(requests.size(), 1);
        QVERIFY(
            requests.first().startsWith("GET /videoplayback?it=5&it=6&sig=a%2Bb&host=r0.googlevideo.com "));
    }

    void rangeAndCaptionPrivacy() {
        const auto source =
            resolve({{"formatStreams", QJsonArray{format("/videoplayback?ticket=private")}},
                     {"captions", QJsonArray{QJsonObject{{"label", "English & US"},
                                                         {"language_code", "en"},
                                                         {"url", "https://elsewhere.invalid/track.vtt"}}}}});
        QVERIFY(source.lease);
        QVERIFY(source.headers.isEmpty());
        QCOMPARE(source.subtitles.size(), 1);
        QVERIFY(source.subtitles.first().url.path().endsWith(".vtt"));
        QCOMPARE(source.subtitles.first().language, "en");
        response = "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nSet-Cookie: private=test\r\n"
                   "Content-Range: bytes 1-2/7\r\nContent-Length: 2\r\nConnection: close\r\n\r\nAB";
        auto *range = fetch(source.url, "bytes=1-2");
        QVERIFY(completed(range));
        QCOMPARE(status(range), 206);
        QCOMPARE(range->readAll(), "AB");
        QCOMPARE(range->rawHeader("Content-Range"), "bytes 1-2/7");
        QVERIFY(range->rawHeader("Set-Cookie").isEmpty());
        QVERIFY(requests.first().startsWith("GET /videoplayback?ticket=private "));
        QVERIFY(requests.first().toLower().contains("range: bytes=1-2"));
        QVERIFY(requests.first().toLower().contains("x-test: fixture"));
        QVERIFY(!requests.first().toLower().contains("x-decoder"));
        response = "HTTP/1.1 200 OK\r\nContent-Type: text/vtt\r\nContent-Length: 7\r\nConnection: "
                   "close\r\n\r\nWEBVTT\n";
        auto *subtitle = fetch(source.subtitles.first().url);
        QVERIFY(completed(subtitle));
        QCOMPARE(subtitle->readAll(), "WEBVTT\n");
        QVERIFY(requests.last().startsWith("GET /api/v1/captions/QAfixture01?label=English%20%26%20US "));
    }

    void scopedRequestsOnly() {
        const auto source = video();
        auto *head = fetch(source.url, {}, true);
        QVERIFY(completed(head));
        QCOMPARE(status(head), 200);
        QCOMPARE(head->header(QNetworkRequest::ContentLengthHeader).toInt(), 4);
        QVERIFY(head->readAll().isEmpty());
        QVERIFY(requests.first().startsWith("HEAD /videoplayback?a=1&b=2 "));
        auto *unknown = fetch(source.url.resolved(QUrl("other")));
        QVERIFY(completed(unknown));
        QCOMPARE(status(unknown), 404);
        auto *query = fetch(source.url.resolved(QUrl("?ticket=private")));
        QVERIFY(completed(query));
        QCOMPARE(status(query), 404);
        auto *ranges = fetch(source.url, "bytes=0-2,4-5");
        QVERIFY(completed(ranges));
        QCOMPARE(status(ranges), 400);
        QNetworkRequest foreignHost(source.url);
        foreignHost.setRawHeader("Host", "elsewhere.invalid");
        auto *host = player.get(foreignHost);
        QVERIFY(completed(host));
        QCOMPARE(status(host), 404);
        QCOMPARE(requests.size(), 1);
    }

    void refusesCrossOriginRedirect() {
        response =
            "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:" + QByteArray::number(foreign.serverPort()) +
            "/videoplayback\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        const auto source = video();
        auto *reply = fetch(source.url);
        QVERIFY(completed(reply));
        QCOMPARE(status(reply), 502);
        QVERIFY(reply->rawHeader("Location").isEmpty());
        QVERIFY(reply->readAll().isEmpty());
        QVERIFY(!foreign.hasPendingConnections());
        QCOMPARE(requests.size(), 1);
    }

    void deniedCaptionDoesNotInterruptMedia() {
        const auto normal = response;
        for (const auto &error :
             QList<QByteArray>{"403 Forbidden", "302 Found\r\nLocation: /login",
                               "302 Found\r\nLocation: https://foreign.invalid/track.vtt"}) {
            const auto source = resolve({{"formatStreams", QJsonArray{format("/videoplayback")}},
                                         {"captions", QJsonArray{QJsonObject{{"label", "English"}}}}});
            response = "HTTP/1.1 " + error + "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            auto *caption = fetch(source.subtitles.first().url);
            QVERIFY(completed(caption));
            QVERIFY(caption->error() != QNetworkReply::NoError);
            response = normal;
            auto *video = fetch(source.url);
            QVERIFY(completed(video));
            QCOMPARE(video->readAll(), "DATA");
            QVERIFY(!source.retryable());
        }
        const auto source = resolve({{"formatStreams", QJsonArray{format("/videoplayback")}},
                                     {"captions", QJsonArray{QJsonObject{{"label", "English"}}}}});
        response =
            "HTTP/1.1 429 Limited\r\nRetry-After: 60\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        QVERIFY(completed(fetch(source.subtitles.first().url)));
        const auto count = requests.size();
        auto *video = fetch(source.url);
        QVERIFY(completed(video));
        QVERIFY(video->error() != QNetworkReply::NoError);
        QCOMPARE(requests.size(), count);
    }

    void ignoresRefusedBodyAndStopsLease() {
        response = "HTTP/1.1 503 Unavailable\r\nRetry-After: 120\r\nContent-Length: 7\r\nConnection: "
                   "close\r\n\r\nprivate";
        const auto source = video();
        auto *reply = fetch(source.url);
        QVERIFY(completed(reply));
        QCOMPARE(status(reply), 503);
        QVERIFY(!source.retryable());
        QVERIFY(reply->readAll().isEmpty());
        auto *again = fetch(source.url);
        QVERIFY(completed(again));
        QVERIFY(again->error() != QNetworkReply::NoError);
        QCOMPARE(requests.size(), 1);
    }

    void resumesWithStrongEtag() {
        const auto source = video();
        response = "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nETag: \"fixture\"\r\n"
                   "Content-Range: bytes 2-3/4\r\nContent-Length: 2\r\nConnection: close\r\n\r\nTA";
        QNetworkRequest request(source.url);
        request.setRawHeader("Range", "bytes=2-");
        request.setRawHeader("If-Range", "\"fixture\"");
        auto *reply = player.get(request);
        QVERIFY(completed(reply));
        QCOMPARE(status(reply), 206);
        QCOMPARE(reply->rawHeader("ETag"), "\"fixture\"");
        QVERIFY(requests.first().toLower().contains("if-range: \"fixture\""));
        request.setRawHeader("If-Range", "W/\"fixture\"");
        auto *weak = player.get(request);
        QVERIFY(completed(weak));
        QCOMPARE(status(weak), 400);
        QCOMPARE(requests.size(), 1);
    }

    void boundedTransferAndSameOriginRedirect() {
        const auto source = video();
        const QByteArray bytes(2 * 1024 * 1024, 'x');
        response = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Length: " +
                   QByteArray::number(bytes.size()) + "\r\nConnection: close\r\n\r\n" + bytes;
        auto *read = fetch(source.url);
        QVERIFY(completed(read));
        QCOMPARE(read->readAll(), bytes);

        response.clear();
        auto *redirect = fetch(source.url, "bytes=1-2");
        QTRY_VERIFY_WITH_TIMEOUT(pending, 3000);
        response = "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nContent-Length: 2\r\n"
                   "Content-Range: bytes 1-2/4\r\nConnection: close\r\n\r\nAT";
        pending->write("HTTP/1.1 307 Temporary Redirect\r\nLocation: /moved.mp4\r\n"
                       "Content-Length: 0\r\nConnection: close\r\n\r\n");
        pending->disconnectFromHost();
        QVERIFY(completed(redirect));
        QCOMPARE(redirect->readAll(), "AT");
        QCOMPARE(requests.size(), 3);
        QVERIFY(requests.last().startsWith("GET /moved.mp4 "));
        QVERIFY(requests.last().toLower().contains("range: bytes=1-2"));
    }

    void retryFollowsNewestGetPerLease() {
        const auto source = video();
        const auto normal = response;
        response.clear();
        auto *older = fetch(source.url);
        QTRY_VERIFY_WITH_TIMEOUT(pending, 3000);
        response = "HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        auto *latest = fetch(source.url, "bytes=2-");
        QVERIFY(completed(latest));
        QCOMPARE(status(latest), 503);
        QVERIFY(source.retryable());
        pending->write(normal);
        pending->disconnectFromHost();
        QVERIFY(completed(older));
        QCOMPARE(older->readAll(), "DATA");
        QVERIFY(source.retryable());
        response = normal;
        auto *head = fetch(source.url, {}, true);
        QVERIFY(completed(head));
        QVERIFY(source.retryable());
        auto *again = fetch(source.url);
        QVERIFY(completed(again));
        QVERIFY(!source.retryable());
        response = "HTTP/1.1 502 Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        QVERIFY(completed(fetch(source.url)));
        QVERIFY(source.retryable());
        response = "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        QVERIFY(completed(fetch(source.url)));
        QVERIFY(!source.retryable());
    }

    void replacingQualityRetiresItsFailure() {
        const auto normal = response;
        const auto source = resolve({{"formatStreams", QJsonArray{format("/example.mp4")}},
                                     {"adaptiveFormats", QJsonArray{format("/high.mp4", "video/mp4", 1080),
                                                                    format("/audio.m4a", "audio/mp4", 0)}}});
        const QByteArray unavailable =
            "HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        response = unavailable;
        QVERIFY(completed(fetch(source.url)));
        QVERIFY(source.retryable());
        response = normal;
        QVERIFY(completed(fetch(source.audioUrl)));
        QVERIFY(source.retryable());
        const auto combined = source.formats.at(1).url;
        QVERIFY(completed(fetch(combined)));
        QVERIFY(!source.retryable());
        response = unavailable;
        QVERIFY(completed(fetch(source.audioUrl)));
        QVERIFY(source.retryable());
        response = normal;
        QVERIFY(completed(fetch(source.url)));
        QVERIFY(source.retryable());
        QVERIFY(completed(fetch(combined)));
        QVERIFY(!source.retryable());
    }

    void interruptedBodyCanRetry() {
        const auto source = video();
        response = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Length: 128\r\nConnection: "
                   "close\r\n\r\nDATA";
        auto *reply = fetch(source.url);
        QVERIFY(completed(reply));
        QVERIFY(reply->error() != QNetworkReply::NoError);
        QVERIFY(source.retryable());
    }

    void retryEndsWhenLeaseRetires() {
        response = "HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        auto source = video();
        QVERIFY(source.retryable);
        QVERIFY(completed(fetch(source.url)));
        QVERIFY(source.retryable());
        source.lease.reset();
        QVERIFY(!source.retryable());

        source = video();
        QVERIFY(completed(fetch(source.url)));
        QVERIFY(source.retryable());
        streams.invalidate();
        QVERIFY(!source.retryable());
    }

    void leasedLiveHls() {
        const QJsonObject metadata{
            {"liveNow", true}, {"hlsUrl", "/api/manifest/hls_variant/id/live?ticket=private&local=false"}};
        const auto source = resolve(metadata);
        QVERIFY2(source.error.isEmpty(), qPrintable(source.error));
        QVERIFY(source.extra.value("leasedHls").toBool());
        QVERIFY(source.lease);
        QVERIFY(source.url.path().endsWith(".m3u8"));
        QVERIFY(!source.url.hasQuery());
        QVERIFY(!resolve(metadata, false, true).error.isEmpty());
        playlist("#EXTM3U\n#EXT-X-VERSION:6\n"
                 "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aud\",NAME=\"English\",LANGUAGE=\"en\",DEFAULT=YES,URI="
                 "\"/audio.m3u8?ticket=private\"\n"
                 "#EXT-X-STREAM-INF:BANDWIDTH=128000,CODECS=\"avc1.4d401e,mp4a.40.2\",RESOLUTION=640x360,"
                 "AUDIO=\"aud\"\n"
                 "/api/manifest/hls_playlist/id/video?ticket=private\n");
        auto *root = fetch(source.url, "bytes=0-");
        QVERIFY(completed(root));
        QCOMPARE(status(root), 200);
        const auto master = root->readAll();
        QVERIFY(master.contains("AUDIO=\"aud\""));
        QVERIFY(master.contains("CODECS=\"avc1.4d401e,mp4a.40.2\""));
        QVERIFY(!master.contains("private"));
        QVERIFY(
            requests.first().startsWith("GET /api/manifest/hls_variant/id/live?ticket=private&local=true "));
        QVERIFY(!requests.first().toLower().contains("range:"));
        const QUrl audio = QUrl::fromEncoded(master.split('\n').at(2).split('"').at(7));
        const QUrl video = QUrl::fromEncoded(master.split('\n').at(4));
        for (const auto &url : {audio, video}) {
            QCOMPARE(url.host(), source.url.host());
            QCOMPARE(url.port(), source.url.port());
            QVERIFY(!url.hasQuery());
            QVERIFY(url.path().endsWith(".m3u8"));
        }
        playlist("#EXTM3U\n#EXT-X-TARGETDURATION:4\n"
                 "#EXT-X-MAP:URI=\"init.mp4?ticket=private\",BYTERANGE=\"8@0\"\n"
                 "#EXTINF:4,private\n#EXT-X-BYTERANGE:8@8\naudio.m4s?ticket=private\n");
        auto *audioReply = fetch(audio);
        QVERIFY(completed(audioReply));
        QCOMPARE(status(audioReply), 200);
        const auto audioList = audioReply->readAll();
        QVERIFY(audioList.contains("BYTERANGE=\"8@0\""));
        QVERIFY(audioList.contains("#EXT-X-BYTERANGE:8@8"));
        QVERIFY(audioList.contains(".m4s"));
        QVERIFY(!audioList.contains("private"));
        const auto init = QUrl::fromEncoded(audioList.split('"').at(1));
        response = "HTTP/1.1 206 Partial Content\r\nContent-Type: audio/mp4\r\nContent-Length: 8\r\n"
                   "Content-Range: bytes 0-7/16\r\nConnection: close\r\n\r\n";
        response += QByteArray::fromHex("0000000866747970");
        const auto initResponse = response;
        auto *initReply = fetch(init, "bytes=0-7");
        QVERIFY(completed(initReply));
        QCOMPARE(status(initReply), 206);
        QVERIFY(requests.last().startsWith("GET /init.mp4?ticket=private "));
        QVERIFY(requests.last().toLower().contains("range: bytes=0-7"));

        QUrl first;
        QUrl previous;
        for (int i = 0; i < 3; ++i) {
            playlist("#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:" + QByteArray::number(i) +
                     "\n#EXTINF:4,private\n/videoplayback?sq=" + QByteArray::number(i) +
                     "\n#EXTINF:4,\n/videoplayback?sq=" + QByteArray::number(i + 1) + "\n");
            auto *variant = fetch(video);
            QVERIFY(completed(variant));
            QCOMPARE(status(variant), 200);
            QVERIFY(requests.last().startsWith(
                "GET /api/manifest/hls_playlist/id/video?ticket=private&local=true "));
            const auto media = variant->readAll();
            QVERIFY(!media.contains("private"));
            QVERIFY(!media.contains("sq="));
            const auto segment = QUrl::fromEncoded(media.split('\n').at(4));
            QCOMPARE(segment.host(), source.url.host());
            QCOMPARE(segment.port(), source.url.port());
            QVERIFY(segment.path().endsWith(".ts"));
            if (!i)
                first = segment;
            else
                QCOMPARE(segment, previous);
            previous = QUrl::fromEncoded(media.split('\n').at(6));
            response = "HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nContent-Length: 8\r\nConnection: "
                       "close\r\n\r\n";
            response += QByteArray::fromHex("4740001000000000");
            if (i == 1) {
                const auto packet = response;
                response = "HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
                QVERIFY(completed(fetch(first)));
                QVERIFY(source.retryable());
                response = initResponse;
                auto *audioOnly = fetch(init, "bytes=0-7");
                QVERIFY(completed(audioOnly));
                QCOMPARE(status(audioOnly), 206);
                QVERIFY(source.retryable());
                response = packet;
            }
            auto *packet = fetch(segment);
            QVERIFY(completed(packet));
            QVERIFY(!source.retryable());
            QCOMPARE(packet->readAll(), QByteArray::fromHex("4740001000000000"));
        }
        const auto sent = requests.size();
        auto *expired = fetch(first);
        QVERIFY(completed(expired));
        QCOMPARE(status(expired), 404);
        QCOMPARE(requests.size(), sent);
        response = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 8\r\n"
                   "Connection: close\r\n\r\n#EXTM3U\n";
        auto *nested = fetch(previous);
        QVERIFY(completed(nested));
        QCOMPARE(status(nested), 502);
        QVERIFY(nested->readAll().isEmpty());
        QVERIFY(!source.retryable());
    }

    void switchingToMuxedHlsRetiresSeparateAudioFailures_data() {
        QTest::addColumn<bool>("explicitGroup");
        QTest::newRow("implicit") << false;
        QTest::newRow("in-band audio group") << true;
    }

    void switchingToMuxedHlsRetiresSeparateAudioFailures() {
        QFETCH(bool, explicitGroup);
        const auto source = resolve({{"hlsUrl", "/playlist.m3u8"}});
        QVERIFY(source.lease);
        QByteArray master = "#EXTM3U\n"
                            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"English\",URI=\"audio.m3u8\"\n"
                            "#EXT-X-STREAM-INF:BANDWIDTH=640000,AUDIO=\"audio\"\nvideo.m3u8\n"
                            "#EXT-X-STREAM-INF:BANDWIDTH=320000";
        if (explicitGroup)
            master += ",AUDIO=\"embedded\"";
        master += "\ncombined.m3u8\n";
        if (explicitGroup)
            master += "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"embedded\",NAME=\"English\"\n";
        playlist(master);
        auto *root = fetch(source.url);
        QVERIFY(completed(root));
        QCOMPARE(status(root), 200);
        const auto lines = root->readAll().split('\n');
        QCOMPARE(lines.size(), explicitGroup ? 8 : 7);
        const auto audio = QUrl::fromEncoded(lines.at(1).split('"').at(5));
        const auto video = QUrl::fromEncoded(lines.at(3));
        const auto combined = QUrl::fromEncoded(lines.at(5));
        playlist("#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\naudio.aac\n");
        auto *audioList = fetch(audio);
        QVERIFY(completed(audioList));
        QCOMPARE(status(audioList), 200);
        const auto fragment = QUrl::fromEncoded(audioList->readAll().split('\n').at(3));
        response = "HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        QVERIFY(completed(fetch(fragment)));
        QVERIFY(source.retryable());
        QVERIFY(completed(fetch(audio)));
        for (const auto &variant : {video, combined}) {
            playlist("#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nmedia.ts\n");
            auto *list = fetch(variant);
            QVERIFY(completed(list));
            QCOMPARE(status(list), 200);
            const auto segment = QUrl::fromEncoded(list->readAll().split('\n').at(3));
            response = "HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nContent-Length: 8\r\n"
                       "Connection: close\r\n\r\n" +
                       QByteArray::fromHex("4740001000000000");
            auto *packet = fetch(segment);
            QVERIFY(completed(packet));
            QCOMPARE(status(packet), 200);
            QCOMPARE(source.retryable(), variant == video);
        }
    }

    void refusedHlsResources() {
        for (const QByteArray &entry : QList<QByteArray>{
                 "#EXTINF:4,\nhttps://other.invalid/media.ts", "#EXTINF:4,\n//other.invalid/media.ts",
                 "#EXTINF:4,\n/login/media.ts", "#EXTINF:4,\nfile:///media.ts", "#EXTINF:4,\nchild.m3u8",
                 "#EXT-X-KEY:METHOD=AES-128,URI=\"key\"", "#EXT-X-PRELOAD-HINT:TYPE=PART,URI=\"part.ts\"",
                 "#EXT-X-MAP:URI=\"https://other.invalid/init.mp4\"",
                 "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"audio\",URI=\"//other.invalid/"
                 "track.m3u8\""}) {
            const auto source = resolve({{"hlsUrl", "/playlist.m3u8"}});
            QVERIFY(source.error.isEmpty());
            const QByteArray body = "#EXTM3U\n#EXT-X-TARGETDURATION:4\n" + entry + "\n#EXTINF:4,\ngood.ts\n";
            response = "HTTP/1.1 200 OK\r\nContent-Type: application/x-mpegurl\r\nContent-Length: " +
                       QByteArray::number(body.size()) + "\r\nConnection: close\r\n\r\n" + body;
            const auto sent = requests.size();
            auto *reply = fetch(source.url);
            QVERIFY(completed(reply));
            QCOMPARE(status(reply), 502);
            QVERIFY(reply->readAll().isEmpty());
            QVERIFY(!source.retryable());
            QCOMPARE(requests.size(), sent + 1);
        }
    }

    void publisherLeaseAndRedirects() {
        FixtureManager publisher;
        publisher.setProxy(QNetworkProxy::NoProxy);
        publisher.type = "audio/mpeg";
        MediaItem episode;
        episode.id = "fixture";
        episode.kind = Kind::Episode;
        episode.url = QUrl("https://publisher.example/listen?ticket=private");
        episode.extra.insert("mime", "audio/mpeg");
        const auto source = streams.episode(episode, &publisher);
        QVERIFY2(source.error.isEmpty(), qPrintable(source.error));
        QVERIFY(source.lease);
        QVERIFY(source.retryable);
        QVERIFY(source.extra.value("noRetry").toBool());
        QVERIFY(source.item.url.isEmpty());
        QCOMPARE(source.item.id, episode.id);
        QCOMPARE(source.item.extra, episode.extra);
        QCOMPARE(source.url.host(), "127.0.0.1");
        QVERIFY(!source.url.hasQuery());
        publisher.redirects.append("https://cdn.example/music.mp3");
        auto *audio = fetch(source.url, "bytes=0-");
        QVERIFY(completed(audio));
        QCOMPARE(audio->readAll(), "DATA");
        QCOMPARE(publisher.sent.size(), 2);
        QCOMPARE(publisher.sent.last().url().host(), "cdn.example");
        for (const auto &request : std::as_const(publisher.sent)) {
            QVERIFY(!request.hasRawHeader("X-Test"));
            QVERIFY(!request.hasRawHeader("X-Decoder"));
            QCOMPARE(request.rawHeader("Range"), "bytes=0-");
            QCOMPARE(request.attribute(QNetworkRequest::CookieLoadControlAttribute).toInt(),
                     int(QNetworkRequest::Manual));
        }
        for (const auto &target : QList<QByteArray>{
                 "http://cdn.example/stream.mp3", "https://google.com/x", "https://user@cdn.example/tune.mp3",
                 "https://show.onion/audio", "https://cdn.example/feed.m3u8",
                 "https://publisher.example/listen?ticket=private", "file:///stream.mp3"}) {
            const auto active = streams.episode(episode, &publisher);
            publisher.redirects = {target};
            publisher.sent.clear();
            auto *bad = fetch(active.url);
            QVERIFY(completed(bad));
            QCOMPARE(status(bad), 502);
            QCOMPARE(publisher.sent.size(), 1);
            QVERIFY(!active.retryable());
        }
        episode.url = QUrl("https://show.onion/stream");
        QVERIFY(!streams.episode(episode, &publisher).lease);
        episode.url = QUrl("https://img.ytimg.com/stream");
        QVERIFY(!streams.episode(episode, &publisher).lease);
    }

    void directCompanionRequiresConsent_data() {
        QTest::addColumn<bool>("music");
        QTest::newRow("Watch") << false;
        QTest::newRow("Music") << true;
    }

    void directCompanionRequiresConsent() {
        QFETCH(bool, music);
        FixtureManager media;
        const QString region = music ? "eu." : "";
        Instance site{"selected", "Choco", QUrl("https://" + region + "yt.chocolatemoo53.com"), {}};
        auto track = item;
        track.isPublic = true;
        track.kind = music ? Kind::Song : Kind::Video;
        const auto host = "https://" + region + "yt-comp2.chocolatemoo53.com";
        const auto path = host + "/videoplayback?ticket=private";
        auto resolveTrack = [&](const QString &url, bool download = false, bool fallback = false) {
            const auto type = music ? "audio/mp4" : "video/mp4";
            QJsonArray rows{format(url, type)};
            if (fallback)
                rows.append(format("/videoplayback", type));
            QJsonObject metadata{{"videoId", track.id}, {music ? "adaptiveFormats" : "formatStreams", rows}};
            return streams.resolve(metadata, track, site, &media, {}, music, download);
        };
        const auto denied = resolveTrack(path);
        QVERIFY(!denied.error.isEmpty() && !denied.lease && denied.url.isEmpty());
        QVERIFY(denied.extra.value("blockedOrigin").toBool());
        QCOMPARE(denied.extra.value("requestedPlaybackHost").toString(), host);
        QVERIFY(!denied.error.contains("ticket"));
        QVERIFY(site.options.isEmpty());
        QVERIFY(!resolveTrack(path, true).extra.contains("requestedPlaybackHost"));
        const auto alternate = resolveTrack(path, false, true);
        QVERIFY(alternate.lease);
        QVERIFY(!alternate.extra.contains("requestedPlaybackHost"));
        for (const QString &bad : QStringList{"https://other.example/videoplayback", host + "/videoplayback/auth",
                                              host + ":8443/videoplayback", host + "/videoplayback/stream.m3u8",
                                              host + "/media.mp4", path + "#fragment"})
            QVERIFY(!resolveTrack(bad).extra.contains("requestedPlaybackHost"));
        track.extra["authenticated"] = true;
        QVERIFY(!resolveTrack(path).extra.contains("requestedPlaybackHost"));
        track.extra = {};
        track.isPublic = false;
        QVERIFY(!resolveTrack(path).extra.contains("requestedPlaybackHost"));
        track.isPublic = true;
        QVERIFY(media.sent.isEmpty());
        site.options["mediaCompanionOrigins"] = QJsonArray{host};
        const auto approved = resolveTrack(path);
        QVERIFY(approved.lease && approved.error.isEmpty());
        auto *reply = fetch(approved.url);
        QVERIFY(completed(reply));
        QCOMPARE(reply->readAll(), "DATA");
        QCOMPARE(media.sent.size(), 1);
        QCOMPARE(media.sent.first().url(), QUrl(path));
        QVERIFY(!media.sent.first().hasRawHeader("X-Decoder"));
    }

    void directCompanionMustEnablePlaybackOnItsOwn() {
        FixtureManager media;
        const Instance site{"selected", "Choco", QUrl("https://yt.chocolatemoo53.com"), {}};
        auto track = item;
        track.isPublic = true;
        const QString host = "https://yt-comp1.chocolatemoo53.com";
        const auto video = format(host + "/videoplayback");
        const auto audio = format("/videoplayback", "audio/mp4");
        const auto suggested = [&](const QJsonArray &rows, const Headers &headers = {}) {
            const QJsonObject metadata{{"videoId", track.id}, {"adaptiveFormats", rows}};
            const auto result = streams.resolve(metadata, track, site, &media, headers, false, false);
            return result.extra.value("requestedPlaybackHost").toString();
        };
        QVERIFY(suggested({video}).isEmpty());
        QVERIFY(suggested({video, format("https://yt-comp2.chocolatemoo53.com/videoplayback", "audio/mp4")})
                    .isEmpty());
        QVERIFY(suggested({video, audio}, {{"Accept-Language", "en"}}).isEmpty());
        QCOMPARE(suggested({video, audio}), host);
        QVERIFY(media.sent.isEmpty());
    }

    void blockedKnownCompanionExplainsConsentOnce() {
        const auto other = video();
        QVERIFY(other.lease);
        for (const auto &region : QStringList{"", "eu."}) {
            FixtureManager media;
            Instance selected;
            selected.id = "fixture-account";
            selected.url = QUrl("https://" + region + "yt.chocolatemoo53.com");
            const auto host = region + "yt-comp1.chocolatemoo53.com";
            const auto target = "https://" + host.toUtf8() + "/videoplayback?ticket=private";
            media.redirects = {target, target};
            const QJsonObject metadata{
                {"videoId", item.id},
                {"adaptiveFormats",
                 QJsonArray{format("/videoplayback?video"), format("/videoplayback?audio", "audio/mp4", 0)}}};
            const auto source = streams.resolve(metadata, item, selected, &media,
                                                {{"X-Test", "fixture-header"}}, false, false);
            QVERIFY(source.lease);
            QVERIFY(streams.takePlaybackError(source).isEmpty());
            auto *video = fetch(source.url);
            QVERIFY(completed(video));
            QCOMPARE(status(video), 502);
            QVERIFY(!source.retryable());
            auto *audio = fetch(source.audioUrl);
            QVERIFY(completed(audio));
            QVERIFY(audio->error() != QNetworkReply::NoError);
            QCOMPARE(media.sent.size(), 1);
            QCOMPARE(media.sent.first().url().host(), selected.url.host());
            QVERIFY(streams.takePlaybackError({}).isEmpty());
            QVERIFY(streams.takePlaybackError(other).isEmpty());
            QUrl requested;
            const auto message = streams.takePlaybackError(source, &requested);
            QCOMPARE(requested, QUrl("https://" + host));
            QVERIFY(streams.takePlaybackError(source, &requested).isEmpty());
            QVERIFY(requested.isEmpty());
            QVERIFY(message.contains(host));
            QVERIFY(message.contains("Instances and accounts → Media hosts…"));
            QVERIFY(!message.contains("ticket"));
            QVERIFY(!message.contains("private"));
            QVERIFY(!message.contains("fixture"));
            QVERIFY(!message.contains("videoplayback"));
            QVERIFY(selected.options.isEmpty());

            selected.options.insert("mediaCompanionOrigins", QJsonArray{"https://" + host});
            const auto approved = streams.resolve(metadata, item, selected, &media, {}, false, false);
            QVERIFY(approved.lease);
            auto *allowed = fetch(approved.url);
            QVERIFY(completed(allowed));
            QCOMPARE(allowed->readAll(), "DATA");
            QCOMPARE(media.sent.size(), 3);
            QCOMPARE(media.sent.last().url().host(), host);
            QVERIFY(streams.takePlaybackError(approved).isEmpty());
        }
    }

    void blockedCompanionNoticeRequiresAnEligiblePlaybackRoute() {
        const QString frontend = "https://yt.chocolatemoo53.com";
        const QByteArray companion = "https://yt-comp1.chocolatemoo53.com";
        const auto target = companion + "/videoplayback";
        const auto denied = [&](const QString &base, const QByteArray &redirect, bool download = false,
                                bool caption = false) {
            FixtureManager media;
            media.redirects = {redirect};
            Instance selected;
            selected.id = "fixture";
            selected.url = QUrl(base);
            const QJsonObject metadata{{"videoId", item.id},
                                       {"formatStreams", QJsonArray{format("videoplayback")}},
                                       {"captions", QJsonArray{QJsonObject{{"label", "English"}}}}};
            const auto source = streams.resolve(metadata, item, selected, &media, {}, false, download);
            QVERIFY(source.lease);
            auto *reply = fetch(caption ? source.subtitles.first().url : source.url);
            QVERIFY(completed(reply));
            QCOMPARE(status(reply), 502);
            QCOMPARE(media.sent.size(), 1);
            QVERIFY(streams.takePlaybackError(source).isEmpty());
        };
        denied("https://other.example", target);
        denied("https://eu.yt.chocolatemoo53.com", target);
        denied(frontend + "/site", target);
        denied(frontend, "https://yt-comp7.chocolatemoo53.com/videoplayback");
        denied(frontend, "https://other.example/videoplayback");
        denied(frontend, companion + ":8443/videoplayback");
        denied(frontend, companion + "/other.mp4");
        denied(frontend, companion + "/videoplayback/login");
        denied(frontend, target, true);
        denied(frontend, target, false, true);
    }

    void approvedMediaOnlyCompanions() {
        FixtureManager media;
        Instance selected;
        selected.id = "first";
        selected.url = QUrl("https://first.example");
        auto sourceFor = [&](const QString &path, bool download = false) {
            return streams.resolve({{"videoId", item.id}, {"formatStreams", QJsonArray{format(path)}}}, item,
                                   selected, &media, {{"X-Test", "fixture"}, {"User-Agent", "instance-only"}},
                                   false, download);
        };
        const QString track = "https://media.example/videoplayback?itag=18";
        QVERIFY(!sourceFor(track).lease);
        selected.options.insert("mediaCompanionOrigins",
                                QJsonArray{"https://media.example", "https://second.example:8443"});
        QVERIFY(!sourceFor(track, true).lease);
        for (const QString &bad : QStringList{
                 "https://media.example:444/videoplayback", "http://media.example/videoplayback",
                 "https://sub.media.example/videoplayback", "https://media.example/file.mp4",
                 "https://media.example/videoplayback/auth/file",
                 "https://media.example/videoplayback/file.m3u8", "https://second.example/videoplayback"})
            QVERIFY2(!sourceFor(bad).lease, qPrintable(bad));
        const auto source = sourceFor("/videoplayback?itag=22");
        QVERIFY(source.lease);
        media.redirects = {track.toUtf8(), "/videoplayback/next"};
        auto *reply = fetch(source.url, "bytes=0-");
        QVERIFY(completed(reply));
        QCOMPARE(reply->readAll(), "DATA");
        QCOMPARE(media.sent.size(), 3);
        QVERIFY(media.sent.first().hasRawHeader("X-Test"));
        for (const auto &request : media.sent.mid(1)) {
            QCOMPARE(request.url().host(), "media.example");
            QVERIFY(!request.hasRawHeader("X-Test"));
            QVERIFY(!request.hasRawHeader("X-Decoder"));
            QVERIFY(!request.hasRawHeader("Authorization"));
            QVERIFY(!request.hasRawHeader("Cookie"));
            QVERIFY(request.rawHeader("User-Agent").isEmpty());
            QCOMPARE(request.rawHeader("Range"), "bytes=0-");
            for (const auto attribute :
                 {QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::CookieSaveControlAttribute,
                  QNetworkRequest::AuthenticationReuseAttribute})
                QCOMPARE(request.attribute(attribute).toInt(), int(QNetworkRequest::Manual));
        }
        for (const auto &target : QList<QByteArray>{"https://first.example/videoplayback",
                                                    "https://second.example:8443/videoplayback", "/login.mp4",
                                                    "/videoplayback/if/flow/user"}) {
            const auto direct = sourceFor(track);
            QVERIFY(direct.lease);
            media.sent.clear();
            media.redirects = {target};
            auto *blocked = fetch(direct.url);
            QVERIFY(completed(blocked));
            QCOMPARE(status(blocked), 502);
            QCOMPARE(media.sent.size(), 1);
            QVERIFY(!direct.retryable());
        }
        const auto direct = sourceFor("https://second.example:8443/videoplayback");
        QVERIFY(direct.lease);
        streams.invalidate();
        auto *expired = fetch(direct.url);
        QVERIFY(completed(expired));
        QVERIFY(expired->error() != QNetworkReply::NoError);
        QCOMPARE(media.sent.size(), 1);
    }

    void activeReadsRetired() {
        response.clear();
        auto source = video();
        auto *reply = fetch(source.url);
        QTRY_VERIFY_WITH_TIMEOUT(pending, 3000);
        streams.invalidate();
        QVERIFY(completed(reply));
        QVERIFY(reply->error() != QNetworkReply::NoError);
        QTRY_VERIFY_WITH_TIMEOUT(pending.isNull(), 3000);
        const auto copy = source.url;
        auto *old = fetch(copy);
        QVERIFY(completed(old));
        QVERIFY(old->error() != QNetworkReply::NoError);
        QCOMPARE(requests.size(), 1);

        source = video();
        auto *read = fetch(source.url);
        QTRY_VERIFY_WITH_TIMEOUT(pending, 3000);
        source.lease.reset();
        QVERIFY(completed(read));
        QVERIFY(read->error() != QNetworkReply::NoError);
        QTRY_VERIFY_WITH_TIMEOUT(pending.isNull(), 3000);
    }
};

QTEST_GUILESS_MAIN(StreamsTest)
#include "streams_test.moc"
