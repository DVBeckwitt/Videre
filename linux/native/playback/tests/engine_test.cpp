#include "media_relay.h"
#include "playback/engine.h"

#include <QDataStream>
#include <QFile>
#include <QPointer>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTest>
#include <clocale>
#include <cmath>
#include <numbers>

using namespace videre;

class EngineTest final : public QObject {
    Q_OBJECT

    QTemporaryDir directory;
    QUrl tone;

private slots:
    void initTestCase() {
        std::setlocale(LC_NUMERIC, "C");
        for (const auto *name :
             {"http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY", "ALL_PROXY", "all_proxy"})
            qunsetenv(name);
        QVERIFY(directory.isValid());
        QFile file(directory.filePath("sound, tone #1.wav"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        constexpr int sampleRate = 48000;
        constexpr int samples = 3 * sampleRate;
        constexpr int bytes = samples * sizeof(qint16);
        QDataStream out(&file);
        out.setByteOrder(QDataStream::LittleEndian);
        out.writeRawData("RIFF", 4);
        out << quint32(bytes + 36);
        out.writeRawData("WAVEfmt ", 8);
        out << quint32(16) << quint16(1) << quint16(1) << quint32(sampleRate) << quint32(2 * sampleRate)
            << quint16(2) << quint16(16);
        out.writeRawData("data", 4);
        out << quint32(bytes);
        for (int i = 0; i < samples; ++i) {
            const double angle = i * 2.0 * std::numbers::pi * 1000 / sampleRate;
            const bool silent = i >= sampleRate && i < 2 * sampleRate;
            out << qint16(silent ? 0 : 2000 * std::sin(angle));
        }
        QCOMPARE(out.status(), QDataStream::Ok);
        tone = QUrl::fromLocalFile(file.fileName());
    }

    void pausedSeekAndClip() {
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy loaded(&engine, &Engine::fileLoaded);
        QSignalSpy ended(&engine, &Engine::ended);
        QSignalSpy positions(&engine, &Engine::positionChanged);
        QSignalSpy durations(&engine, &Engine::durationChanged);
        QSignalSpy states(&engine, &Engine::playingChanged);
        QSignalSpy buffering(&engine, &Engine::bufferingChanged);
        engine.open(tone, true, 0, false, {}, 900, 500);
        QTRY_COMPARE(loaded.size(), 1);
        QTRY_VERIFY(!durations.empty() && durations.last().first().toLongLong() == 900);
        QTRY_VERIFY(!positions.empty() && positions.last().first().toLongLong() == 500);
        QTRY_COMPARE(engine.audioTracks().size(), 1);
        QTRY_VERIFY(!engine.audioTracks().isEmpty() && engine.audioTracks().first().selected);
        QTRY_VERIFY(!buffering.isEmpty() && !buffering.last().first().toBool());
        engine.seek(700);
        QTRY_VERIFY(positions.last().first().toLongLong() == 700);
        QVERIFY(states.isEmpty() || !states.last().first().toBool());
        engine.play();
        QTRY_COMPARE(ended.size(), 1);
        QCOMPARE(positions.last().first().toLongLong(), 900);
        QVERIFY(states.size() >= 2);
        QCOMPARE(states.first().first().toBool(), true);
        QCOMPARE(states.last().first().toBool(), false);
        QCOMPARE(errors.size(), 0);
    }

    void pausedAudioSeekKeepsTarget() {
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy warnings(&engine, &Engine::warning);
        QSignalSpy positions(&engine, &Engine::positionChanged);
        QSignalSpy buffered(&engine, &Engine::bufferedChanged);
        QSignalSpy playing(&engine, &Engine::playingChanged);
        engine.open(tone, true);
        QTRY_VERIFY(!positions.isEmpty() && positions.last().first().toLongLong() > 0);
        engine.pause();
        for (const qint64 target : {400, 1800, 1000}) {
            positions.clear();
            buffered.clear();
            engine.seek(target);
            QTRY_VERIFY(!playing.isEmpty() && !playing.last().first().toBool());
            QTRY_VERIFY(!positions.isEmpty() && !buffered.isEmpty());
            QCOMPARE(positions.last().first().toLongLong(), target);
        }
        engine.play();
        QTRY_VERIFY(playing.last().first().toBool());
        QTRY_VERIFY(positions.last().first().toLongLong() > 1000);
        QVERIFY(errors.isEmpty());
        QVERIFY(warnings.isEmpty());
    }

    void approveQueuedAudioAfterCompletion() {
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy warnings(&engine, &Engine::warning);
        QSignalSpy loaded(&engine, &Engine::fileLoaded);
        QSignalSpy ended(&engine, &Engine::ended);
        QSignalSpy playing(&engine, &Engine::playingChanged);
        QSignalSpy positions(&engine, &Engine::positionChanged);
        QSignalSpy durations(&engine, &Engine::durationChanged);
        QSignalSpy seekable(&engine, &Engine::seekableChanged);
        QVERIFY(!engine.queueNextAudio(tone));
        engine.open(tone, true, 2400, false);
        QTRY_COMPARE(loaded.size(), 1);
        QVERIFY(!engine.queueNextAudio(QUrl("http://127.0.0.1:1/track.wav")));
        for (int i = 1; i <= 2; ++i) {
            QVERIFY(engine.queueNextAudio(tone));
            QVERIFY(!engine.queueNextAudio(tone));
            QVERIFY(!engine.adoptNextAudio());
            engine.play();
            QTRY_COMPARE(ended.size(), i);
            QCOMPARE(loaded.size(), i);
            QVERIFY(!positions.isEmpty());
            QCOMPARE(positions.last().first().toLongLong(), 3000);
            positions.clear();
            durations.clear();
            seekable.clear();
            QVERIFY(engine.adoptNextAudio());
            QVERIFY(!engine.adoptNextAudio());
            engine.pause();
            QTRY_COMPARE(loaded.size(), i + 1);
            QTRY_VERIFY(!playing.isEmpty() && !playing.last().first().toBool());
            QTRY_VERIFY(!positions.isEmpty() && positions.last().first().toLongLong() < 2400);
            QTRY_VERIFY(!durations.isEmpty() && durations.last().first().toLongLong() == 3000);
            QTRY_VERIFY(!seekable.isEmpty() && seekable.last().first().toBool());
            engine.seek(2400);
            QTRY_COMPARE(positions.last().first().toLongLong(), 2400);
        }
        engine.play();
        QTRY_COMPARE(ended.size(), 3);
        QVERIFY(!engine.adoptNextAudio());
        QVERIFY(errors.isEmpty());
        QVERIFY(warnings.isEmpty());
    }

    void cancelQueuedAudio() {
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy warnings(&engine, &Engine::warning);
        QSignalSpy loaded(&engine, &Engine::fileLoaded);
        QSignalSpy ended(&engine, &Engine::ended);
        engine.open(tone, true, 2400, false);
        QTRY_COMPARE(loaded.size(), 1);
        QVERIFY(engine.queueNextAudio(tone));
        engine.cancelNextAudio();
        QVERIFY(engine.queueNextAudio(tone));
        engine.play();
        QTRY_COMPARE(ended.size(), 1);
        engine.cancelNextAudio();
        QVERIFY(!engine.adoptNextAudio());
        engine.open(tone, true, 2400, false);
        QTRY_COMPARE(loaded.size(), 2);
        QVERIFY(engine.queueNextAudio(tone));
        engine.stop();
        QVERIFY(!engine.adoptNextAudio());
        engine.open(tone, true, 250, false, {}, 500, 100);
        QTRY_COMPARE(loaded.size(), 3);
        QVERIFY(!engine.queueNextAudio(tone));
        engine.play();
        QTRY_COMPARE(ended.size(), 2);
        QCOMPARE(loaded.size(), 3);
        QVERIFY(errors.isEmpty());
        QVERIFY(warnings.isEmpty());
    }

    void boundedResources() {
        Engine engine(nullptr);
        QSignalSpy warnings(&engine, &Engine::warning);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy loaded(&engine, &Engine::fileLoaded);
        engine.setResources({4, 32, 0, true});
        engine.setResources({121, 32, 0, true});
        engine.setResources({30, 3, 0, true});
        engine.setResources({30, 129, 0, true});
        engine.setResources({30, 32, -1, true});
        engine.setResources({30, 32, 17, true});
        QCOMPARE(warnings.size(), 6);
        engine.setResources({5, 4, 1, false});
        engine.open(tone, false, 0, false);
        QTRY_COMPARE(loaded.size(), 1);
        engine.setResources({120, 128, 16, true});
        engine.open(tone, false, 0, false);
        QTRY_COMPARE(loaded.size(), 2);
        QCOMPARE(warnings.size(), 6);
        QVERIFY(errors.isEmpty());
    }

    void closeWhileBusy() {
        QPointer<Engine> engine;
        {
            QObject owner;
            engine = new Engine(nullptr, &owner);
            engine->open(tone, true);
        }
        QVERIFY(engine.isNull());
        QCoreApplication::sendPostedEvents(nullptr, QEvent::MetaCall);
        {
            QObject owner;
            engine = new Engine(nullptr, &owner);
            QSignalSpy state(engine, &Engine::playingChanged);
            engine->open(tone, true);
            QTRY_VERIFY(!state.isEmpty() && state.last().first().toBool());
        }
        QVERIFY(engine.isNull());
        QCoreApplication::sendPostedEvents(nullptr, QEvent::MetaCall);
    }

    void replacePausedSource() {
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy loaded(&engine, &Engine::fileLoaded);
        QSignalSpy buffering(&engine, &Engine::bufferingChanged);
        QSignalSpy durations(&engine, &Engine::durationChanged);
        QSignalSpy seekable(&engine, &Engine::seekableChanged);
        for (int i = 1; i <= 2; ++i) {
            buffering.clear();
            durations.clear();
            seekable.clear();
            engine.open(tone, true, 0, false);
            QTRY_COMPARE(loaded.size(), i);
            QTRY_VERIFY(!buffering.isEmpty() && !buffering.last().first().toBool());
            QTRY_VERIFY(!durations.isEmpty() && durations.last().first().toLongLong() == 3000);
            QTRY_VERIFY(!seekable.isEmpty() && seekable.last().first().toBool());
            QTRY_COMPARE(engine.audioTracks().size(), 1);
        }
        QCOMPARE(errors.size(), 0);
    }

    void replacementAndEffects() {
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy warnings(&engine, &Engine::warning);
        QSignalSpy loaded(&engine, &Engine::fileLoaded);
        QSignalSpy ended(&engine, &Engine::ended);
        QSignalSpy positions(&engine, &Engine::positionChanged);
        engine.open(tone, true);
        engine.stop();
        engine.open(tone, true, 0, false);
        engine.setVolume(35);
        engine.setSpeed(1.5);
        engine.setPitch(1.1);
        engine.setReplayGain(0.8);
        engine.setEqualizer({1, 0, 0, 0, 0, 3, 0, 0, 0, -3});
        engine.setSkipSilence(true);
        engine.open(tone, true, 250, false);
        QTRY_COMPARE(loaded.size(), 1);
        QTRY_VERIFY(!positions.empty() && positions.last().first().toLongLong() == 250);
        engine.play();
        QTRY_COMPARE(ended.size(), 1);
        QCOMPARE(positions.last().first().toLongLong(), 3000);
        QCOMPARE(errors.size(), 0);
        QCOMPARE(warnings.size(), 0);
        QCOMPARE(loaded.size(), 1);
    }

    void fadeAfterSeek() {
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy warnings(&engine, &Engine::warning);
        QSignalSpy positions(&engine, &Engine::positionChanged);
        QSignalSpy loaded(&engine, &Engine::fileLoaded);
        QSignalSpy ended(&engine, &Engine::ended);
        engine.setFade(1000, 1600);
        engine.open(tone, true, 1300, false, {}, 2900, 1300);
        QTRY_COMPARE(loaded.size(), 1);
        engine.seek(2600);
        QTRY_VERIFY(!positions.isEmpty() && positions.last().first().toLongLong() == 2600);
        engine.play();
        QTRY_COMPARE(ended.size(), 1);
        QCOMPARE(positions.last().first().toLongLong(), 2900);
        engine.setFade(0, 0);
        engine.open(tone, true, 0, false);
        QTRY_COMPARE(loaded.size(), 2);
        QCOMPARE(errors.size(), 0);
        QCOMPARE(warnings.size(), 0);
    }

    void separateAudioAndSubtitles() {
        QFile video(directory.filePath("pattern.y4m"));
        QVERIFY(video.open(QIODevice::WriteOnly));
        video.write("YUV4MPEG2 W64 H48 F25:1 Ip A1:1 C420jpeg\n");
        for (int i = 0; i < 25; ++i) {
            video.write("FRAME\n");
            video.write(QByteArray(64 * 48, char(32 + i)));
            video.write(QByteArray(64 * 24, char(128)));
        }
        video.close();
        QFile captions(directory.filePath("subtitles.VTT"));
        QVERIFY(captions.open(QIODevice::WriteOnly));
        captions.write("WEBVTT\n\n00:00:00.000 --> 00:00:00.900\nLocal test\n");
        captions.close();
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy warnings(&engine, &Engine::warning);
        QSignalSpy loaded(&engine, &Engine::fileLoaded);
        engine.open(QUrl::fromLocalFile(video.fileName()), false, 0, false, tone);
        QTRY_COMPARE(loaded.size(), 1);
        QTRY_COMPARE(engine.videoTracks().size(), 1);
        QTRY_COMPARE(engine.audioTracks().size(), 1);
        QTRY_VERIFY(!engine.audioTracks().isEmpty() && engine.audioTracks().first().selected);
        engine.addSubtitle(QUrl::fromLocalFile(captions.fileName()));
        QTRY_COMPARE(engine.subtitleTracks().size(), 1);
        QTRY_VERIFY(!engine.subtitleTracks().isEmpty() && engine.subtitleTracks().first().selected);
        engine.setSubtitleBackground(true);
        engine.setSubtitleTrack(0);
        QTRY_VERIFY(!engine.subtitleTracks().isEmpty() && !engine.subtitleTracks().first().selected);
        engine.setSubtitleBackground(false);
        engine.addSubtitle(QUrl::fromLocalFile(captions.fileName()));
        QTRY_VERIFY(engine.subtitleTracks().size() == 1 && engine.subtitleTracks().first().selected);
        QCOMPARE(warnings.size(), 0);
        QCOMPARE(errors.size(), 0);

        QFile broken(directory.filePath("broken.wav"));
        QVERIFY(broken.open(QIODevice::WriteOnly));
        broken.write("Not an audio file");
        broken.close();
        engine.open(QUrl::fromLocalFile(video.fileName()), false, 0, false,
                    QUrl::fromLocalFile(broken.fileName()));
        QTRY_COMPARE(errors.size(), 1);
        QCOMPARE(loaded.size(), 1);
    }

    void leasedPlaylistAndCaption() {
        QTcpServer relay;
        QVERIFY(relay.listen(QHostAddress::LocalHost));
        const auto base = "http://127.0.0.1:" + QByteArray::number(relay.serverPort());
        int manifests = 0;
        int segments = 0;
        connect(&relay, &QTcpServer::newConnection, &relay, [&] {
            auto *socket = relay.nextPendingConnection();
            connect(socket, &QTcpSocket::readyRead, socket, [&, socket] {
                if (!socket->peek(socket->bytesAvailable()).contains("\r\n\r\n"))
                    return;
                const auto path = socket->readAll().split(' ').value(1);
                QByteArray content;
                QByteArray mime;
                if (path == "/quiet.m3u8") {
                    ++manifests;
                    mime = "application/vnd.apple.mpegurl";
                    content = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:2\n"
                              "#EXTINF:1.024,\n" +
                              base + "/silence.aac\n#EXT-X-ENDLIST\n";
                } else if (path == "/silence.aac") {
                    ++segments;
                    mime = "audio/aac";
                    // FFmpeg anullsrc at 48 kHz, stereo AAC-LC in ADTS, 1024 samples per frame.
                    content = QByteArray::fromHex("fff14c8001bffc21100000001c").repeated(48);
                } else {
                    QFAIL("Unexpected relay URL");
                }
                socket->write("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: " + mime +
                              "\r\nContent-Length: " + QByteArray::number(content.size()) + "\r\n\r\n" +
                              content);
                socket->disconnectFromHost();
            });
        });
        const QUrl manifest = QUrl::fromEncoded(base + "/quiet.m3u8");
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy warnings(&engine, &Engine::warning);
        QSignalSpy loaded(&engine, &Engine::fileLoaded);
        engine.open(manifest, true);
        engine.open(manifest, true, 0, false, tone, -1, 0, {}, true);
        engine.open(manifest, true, 0, false, {}, -1, 0, {{"Accept", "*/*"}}, true);
        QCOMPARE(errors.size(), 3);
        QCOMPARE(manifests, 0);
        engine.open(manifest, true, 0, false, {}, -1, 0, {}, true);
        QTRY_COMPARE(loaded.size(), 1);
        QVERIFY(manifests > 0);
        QVERIFY(segments > 0);
        QTRY_COMPARE(engine.audioTracks().size(), 1);

        QFile caption(directory.filePath("quiet.SRT"));
        QVERIFY(caption.open(QIODevice::WriteOnly));
        caption.write("1\n00:00:00,010 --> 00:00:00,960\nLocal\n\n");
        caption.close();
        engine.addSubtitle(QUrl::fromLocalFile(caption.fileName()));
        QTRY_COMPARE(engine.subtitleTracks().size(), 1);
        QTRY_VERIFY(!engine.subtitleTracks().isEmpty() && engine.subtitleTracks().first().selected);
        engine.open(tone, true, 0, false);
        QTRY_COMPARE(loaded.size(), 2);
        QCOMPARE(errors.size(), 3);
        QCOMPARE(warnings.size(), 0);
    }

    void liveCacheWindow() {
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        QPointer<QTcpSocket> stream;
        const QByteArray frame = "FRAME\n" + QByteArray(256 * 256 * 3 / 2, char(128));
        const auto sendFrames = [&](int count) {
            for (int i = 0; i < count; ++i)
                QCOMPARE(stream->write(frame), frame.size());
        };
        connect(&server, &QTcpServer::newConnection, &server, [&] {
            auto *socket = server.nextPendingConnection();
            connect(socket, &QTcpSocket::readyRead, socket, [&, socket] {
                if (!socket->peek(socket->bytesAvailable()).contains("\r\n\r\n"))
                    return;
                socket->readAll();
                QVERIFY(!stream);
                stream = socket;
                socket->write("HTTP/1.1 200 OK\r\nConnection: close\r\n"
                              "Content-Type: video/x-yuv4mpeg\r\n\r\n"
                              "YUV4MPEG2 W256 H256 F25:1 Ip A1:1 C420jpeg\n");
                sendFrames(2);
            });
        });
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy warnings(&engine, &Engine::warning);
        QSignalSpy loaded(&engine, &Engine::fileLoaded);
        QSignalSpy seekable(&engine, &Engine::seekableChanged);
        QSignalSpy durations(&engine, &Engine::durationChanged);
        QSignalSpy positions(&engine, &Engine::positionChanged);
        QSignalSpy buffered(&engine, &Engine::bufferedChanged);
        const QUrl url(QString("http://127.0.0.1:%1/live.y4m").arg(server.serverPort()));
        engine.open(url, false, 0, false, {}, -1, 0, {}, false, true);
        QTRY_COMPARE(loaded.size(), 1);
        QTRY_VERIFY(!seekable.isEmpty() && !seekable.last().first().toBool());
        QVERIFY(durations.isEmpty() || durations.last().first().toLongLong() == 0);
        engine.seek(3000);
        sendFrames(98);
        QTRY_VERIFY(seekable.last().first().toBool());
        QTRY_VERIFY(!durations.isEmpty() && durations.last().first().toLongLong() >= 3900);
        QVERIFY(!buffered.isEmpty());
        QCOMPARE(buffered.last().first(), durations.last().first());
        QTRY_VERIFY(!positions.isEmpty() && positions.last().first().toLongLong() == 0);
        engine.seek(3000);
        QTRY_COMPARE(positions.last().first().toLongLong(), 3000);
        sendFrames(100);
        QTRY_VERIFY(durations.last().first().toLongLong() >= 7900);
        engine.seek(7000);
        QTRY_COMPARE(positions.last().first().toLongLong(), 7000);
        sendFrames(300);
        QTRY_VERIFY(positions.last().first().toLongLong() < 7000);
        QVERIFY(positions.last().first().toLongLong() >= 0);
        QVERIFY(durations.last().first().toLongLong() > 7000);
        engine.seek(1000);
        QTRY_COMPARE(positions.last().first().toLongLong(), 1000);
        engine.seek(durations.last().first().toLongLong());
        QTRY_COMPARE(positions.last().first().toLongLong(), durations.last().first().toLongLong());
        stream->disconnectFromHost();
        engine.open(tone, true, 0, false);
        QTRY_COMPARE(loaded.size(), 2);
        QTRY_COMPARE(durations.last().first().toLongLong(), 3000);
        engine.seek(1500);
        QTRY_COMPARE(positions.last().first().toLongLong(), 1500);
        QVERIFY(errors.isEmpty());
        QVERIFY(warnings.isEmpty());
    }

    void completedLiveProgram() {
        Engine engine(nullptr);
        QSignalSpy seekable(&engine, &Engine::seekableChanged);
        QSignalSpy durations(&engine, &Engine::durationChanged);
        QSignalSpy positions(&engine, &Engine::positionChanged);
        engine.open(tone, true, 0, false, {}, -1, 0, {}, false, true);
        QTRY_VERIFY(!seekable.isEmpty() && seekable.last().first().toBool());
        QTRY_VERIFY(!durations.isEmpty() && durations.last().first().toLongLong() == 3000);
        engine.seek(1000);
        QTRY_VERIFY(!positions.isEmpty() && positions.last().first().toLongLong() == 1000);
    }

    void stopDuringLiveWindowUpdate() {
        Engine engine(nullptr);
        bool stopped = false;
        connect(&engine, &Engine::durationChanged, &engine, [&](qint64 length) {
            if (length > 0) {
                engine.stop();
                stopped = true;
            }
        });
        QSignalSpy seekable(&engine, &Engine::seekableChanged);
        engine.open(tone, true, 0, false, {}, -1, 0, {}, false, true);
        QTRY_VERIFY(stopped);
        for (const auto &update : seekable)
            QVERIFY(!update.first().toBool());
    }

    void pairedVideo() {
        QFile file(directory.filePath("paired.y4m"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write("YUV4MPEG2 W64 H48 F25:1 Ip A1:1 C420jpeg\n");
        file.write(("FRAME\n" + QByteArray(64 * 48 * 3 / 2, char(128))).repeated(25));
        file.close();
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy positions(&engine, &Engine::positionChanged);
        QSignalSpy playing(&engine, &Engine::playingChanged);
        QSignalSpy ended(&engine, &Engine::ended);
        engine.openVideoOnly(QUrl("http://127.0.0.1:1/paired.y4m"));
        QCOMPARE(errors.size(), 1);
        engine.openVideoOnly(tone);
        QTRY_COMPARE(errors.size(), 2);
        engine.openVideoOnly(QUrl::fromLocalFile(file.fileName()), 400);
        QTRY_VERIFY(!engine.videoTracks().isEmpty() && engine.videoTracks().first().selected);
        QTRY_VERIFY(!positions.isEmpty() && positions.last().first().toLongLong() == 400);
        QVERIFY(playing.isEmpty() || !playing.last().first().toBool());
        engine.play();
        QTRY_VERIFY(!playing.isEmpty() && playing.last().first().toBool());
        QTRY_VERIFY(!playing.last().first().toBool());
        QVERIFY(positions.last().first().toLongLong() >= 960);
        QVERIFY(ended.isEmpty());
        engine.seek(200);
        QTRY_COMPARE(positions.last().first().toLongLong(), 200);
        engine.open(tone, true, 2900);
        QTRY_COMPARE(ended.size(), 1);
        QCOMPARE(errors.size(), 2);
    }

    void truncatedStreamKeepsLastPosition() {
        QFile file(tone.toLocalFile());
        QVERIFY(file.open(QIODevice::ReadOnly));
        const auto wave = file.readAll();
        const qsizetype cutoff = wave.size() / 3;
        QTcpServer server;
        QVERIFY(test::serveMedia(server, wave, "audio/wav", cutoff));
        QSignalSpy connections(&server, &QTcpServer::newConnection);
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy ended(&engine, &Engine::ended);
        QSignalSpy positions(&engine, &Engine::positionChanged);
        QSignalSpy durations(&engine, &Engine::durationChanged);
        engine.open(QUrl(QString("http://127.0.0.1:%1/tone.wav").arg(server.serverPort())), true);
        QTRY_VERIFY(ended.size() + errors.size() == 1);
        QVERIFY(!positions.isEmpty());
        QVERIFY(!durations.isEmpty());
        QCOMPARE(durations.last().first().toLongLong(), 3000);
        QVERIFY(positions.last().first().toLongLong() < durations.last().first().toLongLong());
        QCOMPARE(connections.size(), 1);
    }

    void rejectIndirectPlayback() {
        QFile playlist(directory.filePath("playlist.m3u"));
        QVERIFY(playlist.open(QIODevice::WriteOnly));
        playlist.write("#EXTM3U\n");
        playlist.write(tone.toEncoded() + '\n');
        playlist.close();
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy loaded(&engine, &Engine::fileLoaded);
        engine.open(QUrl::fromLocalFile(playlist.fileName()), true);
        QTRY_COMPARE(errors.size(), 1);
        QCOMPARE(loaded.size(), 0);
        engine.open(tone, true, 0, false);
        QTRY_COMPARE(loaded.size(), 1);
        QCOMPARE(errors.size(), 1);
    }

    void rejectInvalidInputs() {
        Engine engine(nullptr);
        QSignalSpy errors(&engine, &Engine::error);
        QSignalSpy warnings(&engine, &Engine::warning);
        engine.open(QUrl("edl://untrusted"), true);
        engine.open(tone, true, 0, false, {}, 1000, 1200);
        engine.open(tone, true, 0, true, {}, -1, 0, {{"Authorization", "private"}});
        const QUrl localPlaylist("http://127.0.0.1:1/media.m3u8");
        engine.open(localPlaylist, true);
        engine.open(tone, true, 0, false, {}, -1, 0, {}, true);
        engine.open(QUrl("http://127.0.0.1:1/folder/media.m3u8"), true, 0, false, {}, -1, 0, {}, true);
        QTRY_COMPARE(errors.size(), 6);
        engine.setSpeed(0);
        engine.setEqualizer({1});
        engine.setPitch(qQNaN());
        engine.setReplayGain(-1);
        engine.setFade(999, 3000);
        engine.setFade(10001, 3000);
        QTRY_COMPARE(warnings.size(), 6);
    }
};

QTEST_GUILESS_MAIN(EngineTest)
#include "engine_test.moc"
