#include "core/app.h"
#include "network/stream_audio.h"
#include "playback/waveform_slider.h"

#include <QDataStream>
#include <QFile>
#include <QMouseEvent>
#include <QPainter>
#include <QPaintEvent>
#include <QPointer>
#include <QProcess>
#include <QTemporaryDir>
#include <QTest>
#include <QScrollArea>
#include <QScrollBar>
#include <QSignalSpy>

namespace {

bool writeAudio(const QString &path, int seconds = 4, bool reverse = false)
{
    constexpr int rate = 16384;
    const quint32 bytes = rate * seconds * 4;
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly)) return false;
    QDataStream output(&file);
    output.setByteOrder(QDataStream::LittleEndian);
    output.writeRawData("RIFF", 4);
    output << quint32(bytes + 36);
    output.writeRawData("WAVEfmt ", 8);
    output << quint32(16) << quint16(1) << quint16(2) << quint32(rate)
           << quint32(rate * 4) << quint16(4) << quint16(16);
    output.writeRawData("data", 4);
    output << bytes;
    for (int frame = 0; frame < rate * seconds; ++frame) {
        const bool quiet = (frame < rate * seconds / 2) != reverse;
        const qint16 magnitude = quiet ? 4096 : 24576;
        const auto sample = qint16(frame % 2 ? magnitude : -magnitude);
        output << sample << qint16(-sample);
    }
    return output.status() == QDataStream::Ok;
}

videre::Source storyboardSource(int interval = 1000)
{
    videre::Source source;
    source.item.kind = videre::Kind::Video;
    source.item.id = "QAfixture01";
    source.item.title = "Synthetic video";
    source.item.instanceId = source.instanceId = "fixture";
    source.item.isPublic = true;
    source.item.durationMs = 6000;
    source.url = QUrl("http://127.0.0.1:1/leased");
    source.lease = std::make_shared<int>(1);
    source.extra["storyboard"] = QJsonObject{{"width", 64}, {"height", 36}, {"count", 6},
                                            {"interval", interval}, {"storyboardWidth", 3},
                                            {"storyboardHeight", 1}, {"storyboardCount", 2}};
    return source;
}

class WaveformTest : public QObject {
    Q_OBJECT
private slots:
    void extractsChannelPeaksAndCueBounds()
    {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        const auto audio = QUrl::fromLocalFile(root.filePath("Stéréo #1.wav"));
        QVERIFY(writeAudio(audio.toLocalFile()));
        videre::WaveformSlider slider;
        QSignalSpy ready(&slider, &videre::WaveformSlider::waveformReady);
        slider.setSource(audio);
        QTRY_COMPARE(ready.size(), 1);
        QCOMPARE(slider.peaks().size(), 256);
        for (int i = 0; i < 256; ++i)
            QCOMPARE(slider.peaks()[i], i < 128 ? .125f : .75f);
        slider.setSource(audio, 1000, 2000);
        QTRY_COMPARE(ready.size(), 2);
        QCOMPARE(slider.peaks(), QVector<float>(256, .125f));
        slider.setSource(audio, 2000, 5000);
        QTRY_COMPARE(ready.size(), 3);
        QCOMPARE(slider.peaks(), QVector<float>(256, .75f));
        slider.setSource(audio, 5000);
        QTRY_COMPARE(ready.size(), 4);
        QVERIFY(slider.peaks().isEmpty());
    }

    void localVideoPeaksAndSeekPreview()
    {
        QTemporaryDir root;
        QVERIFY(root.isValid());
        const auto audio = root.filePath("levels.wav");
        const auto video = root.filePath("colors.mkv");
        QVERIFY(writeAudio(audio, 6));
        QProcess ffmpeg;
        ffmpeg.start("ffmpeg", {"-nostdin", "-loglevel", "error", "-filter_threads", "1",
                                "-f", "lavfi", "-i",
                                "color=red:s=160x90:r=5:d=2[r];color=lime:s=160x90:r=5:d=2[g];"
                                "color=blue:s=160x90:r=5:d=2[b];[r][g][b]concat=n=3:v=1:a=0",
                                "-i", audio, "-c:a", "copy", "-c:v", "ffv1", "-g", "1",
                                "-threads:v", "1", video});
        QVERIFY2(ffmpeg.waitForFinished(10000), qPrintable(ffmpeg.errorString()));
        QCOMPARE(ffmpeg.exitStatus(), QProcess::NormalExit);
        QVERIFY2(ffmpeg.exitCode() == 0, ffmpeg.readAllStandardError().constData());

        videre::Store store(root.filePath("profile"));
        videre::App app(store);
        videre::Source source;
        source.item.kind = videre::Kind::LocalVideo;
        source.item.url = source.url = QUrl::fromLocalFile(video);
        source.item.durationMs = 6000;
        QWidget host;
        host.resize(840, 320);
        videre::WaveformSlider slider(&host);
        slider.setGeometry(20, 240, 800, 48);
        slider.setRange(0, 6000);
        host.show();
        QSignalSpy ready(&slider, &videre::WaveformSlider::waveformReady);
        slider.setMedia(app, source, 0, -1);
        QTRY_COMPARE(ready.size(), 1);
        QCOMPARE(slider.peaks().size(), 256);
        QCOMPARE(slider.peaks().at(64), .125f);
        QCOMPARE(slider.peaks().at(192), .75f);

        QTest::mousePress(&slider, Qt::LeftButton, {}, {400, 24});
        QTRY_VERIFY(host.findChild<QWidget *>("seekPreview"));
        QPointer<QWidget> card = host.findChild<QWidget *>("seekPreview");
        QTRY_VERIFY(card && card->isVisible());
        const auto showsVideoFrames = [&] {
            if (!card || !card->isVisible()) return false;
            const auto image = card->grab().toImage();
            const int y = image.height() * 4 / 10;
            const auto left = image.pixelColor(image.width() * 15 / 100, y);
            const auto center = image.pixelColor(image.width() / 2, y);
            const auto right = image.pixelColor(image.width() * 85 / 100, y);
            return left.red() > 128 && left.green() < 64 && left.blue() < 64 &&
                   center.green() > 128 && center.red() < 64 && center.blue() < 64 &&
                   right.blue() > 128 && right.red() < 64 && right.green() < 64;
        };
        QTRY_VERIFY(showsVideoFrames());
        QTest::mouseRelease(&slider, Qt::LeftButton, {}, {400, 24});
        QTRY_VERIFY(!card || !card->isVisible());
        const auto middle = [&] {
            if (!card || !card->isVisible()) return QColor{};
            const auto image = card->grab().toImage();
            return image.pixelColor(image.width() / 2, image.height() / 3);
        };
        slider.setPreview(0);
        QTRY_VERIFY(middle().red() > 192 && middle().green() < 64);
        QVERIFY(QRect(host.mapToGlobal(QPoint()), host.size()).contains(card->geometry()));
        slider.setPreview(1750);
        slider.setPreview(3200);
        slider.setPreview(6000);
        QTRY_VERIFY(middle().blue() > 192 && middle().red() < 64);
        QVERIFY(QRect(host.mapToGlobal(QPoint()), host.size()).contains(card->geometry()));
        slider.setPreview(1500);
        slider.setMedia(app, {}, 0, -1);
        QVERIFY(!card || !card->isVisible());
        QVERIFY(slider.peaks().isEmpty());
    }

    void localVideoWaveformLimitsReadsAndKeepsShortClips()
    {
        QTemporaryDir root;
        const auto path = root.filePath("levels.wav");
        QVERIFY(writeAudio(path));
        QFile file(path);
        QVERIFY(file.open(QIODevice::ReadWrite));
        constexpr quint32 dataBytes = 65 * 1024 * 1024;
        QVERIFY(file.resize(dataBytes + 44));
        QDataStream header(&file);
        header.setByteOrder(QDataStream::LittleEndian);
        QVERIFY(file.seek(4));
        header << quint32(dataBytes + 36);
        QVERIFY(file.seek(40));
        header << dataBytes;
        QCOMPARE(header.status(), QDataStream::Ok);
        file.close();

        videre::Store store(root.filePath("profile"));
        videre::App app(store);
        videre::Source source;
        source.item.kind = videre::Kind::LocalVideo;
        source.item.url = source.url = QUrl::fromLocalFile(path);
        videre::WaveformSlider slider;
        QSignalSpy ready(&slider, &videre::WaveformSlider::waveformReady);
        slider.setMedia(app, source, 0, -1);
        slider.show();
        QTRY_COMPARE(ready.size(), 1);
        QVERIFY(!ready.last().first().toBool());
        QVERIFY(slider.peaks().isEmpty());
        slider.setMedia(app, source, 0, 1000);
        QTRY_COMPARE(ready.size(), 2);
        QCOMPARE(slider.peaks(), QVector<float>(256, .125f));
    }

    void incognitoClearsVisibleAndDeferredLocalWaveforms()
    {
        QTemporaryDir root;
        videre::Store store(root.filePath("profile"));
        videre::App app(store);
        videre::Source source;
        source.item.kind = videre::Kind::LocalAudio;
        source.item.url = source.url = QUrl::fromLocalFile(root.filePath("levels.wav"));
        QVERIFY(writeAudio(source.url.toLocalFile()));
        videre::WaveformSlider slider;
        QSignalSpy ready(&slider, &videre::WaveformSlider::waveformReady);
        slider.show();
        slider.setMedia(app, source, 0, -1);
        QTRY_COMPARE(ready.size(), 1);
        QVERIFY(!slider.peaks().isEmpty());
        store.setSetting("incognito", true);
        QVERIFY(slider.peaks().isEmpty());
        slider.setMedia(app, source, 0, -1);
        videre::WaveformSlider deferred;
        QSignalSpy deferredReady(&deferred, &videre::WaveformSlider::waveformReady);
        store.setSetting("incognito", false);
        deferred.setMedia(app, source, 0, -1);
        store.setSetting("incognito", true);
        deferred.show();
        videre::WaveformSlider probe;
        QSignalSpy finished(&probe, &videre::WaveformSlider::waveformReady);
        probe.setSource(source.url);
        QTRY_COMPARE(finished.size(), 1);
        QCOMPARE(ready.size(), 1);
        QVERIFY(slider.peaks().isEmpty());
        QVERIFY(deferredReady.isEmpty());
        QVERIFY(deferred.peaks().isEmpty());
    }

    void replacementAndCancellation()
    {
        QTemporaryDir root;
        const auto audio = QUrl::fromLocalFile(root.filePath("clip.wav"));
        QVERIFY(writeAudio(audio.toLocalFile()));
        videre::WaveformSlider slider;
        QSignalSpy ready(&slider, &videre::WaveformSlider::waveformReady);
        slider.setSource(audio);
        QTRY_COMPARE(ready.size(), 1);
        QCOMPARE(slider.peaks().first(), .125f);
        slider.setSource(audio);
        QTRY_COMPARE(ready.size(), 2);
        QCOMPARE(slider.peaks().first(), .125f);
        QVERIFY(writeAudio(audio.toLocalFile(), 6, true));
        slider.setSource(audio);
        QTRY_COMPARE(ready.size(), 3);
        QCOMPARE(slider.peaks().first(), .75f);
        slider.setSource(audio, 0, 1000);
        slider.setSource(audio, 4000, 6000);
        QTRY_COMPARE(ready.size(), 4);
        QCOMPARE(slider.peaks(), QVector<float>(256, .125f));
        slider.setSource(audio);
        slider.setSource({});
        videre::WaveformSlider next;
        QSignalSpy loaded(&next, &videre::WaveformSlider::waveformReady);
        next.setSource(audio);
        QTRY_COMPARE(loaded.size(), 1);
        QVERIFY(loaded.first().first().toBool());
        QCOMPARE(ready.size(), 4);
        QVERIFY(slider.peaks().isEmpty());
    }

    void unsupportedSourcesStayPlain()
    {
        QTemporaryDir root;
        const auto path = root.filePath("bad.wav");
        QFile bad(path);
        QVERIFY(bad.open(QIODevice::WriteOnly));
        bad.write("not audio");
        bad.close();
        videre::WaveformSlider slider;
        QSignalSpy ready(&slider, &videre::WaveformSlider::waveformReady);
        slider.setSource(QUrl::fromLocalFile(path));
        QTRY_COMPARE(ready.size(), 1);
        QVERIFY(!ready.first().first().toBool());
        const auto pathToAudio = root.filePath("tone.wav");
        QVERIFY(writeAudio(pathToAudio));
        const auto link = root.filePath("link.wav");
        QVERIFY(QFile::link(pathToAudio, link));
        slider.setSource(QUrl::fromLocalFile(link));
        QTRY_COMPARE(ready.size(), 2);
        QVERIFY(!ready.last().first().toBool());
        for (const QUrl &url : {QUrl("https://example.invalid/file.mp3"),
                               QUrl("file://remote/clip.wav"), QUrl("file:relative.wav")}) {
            slider.setSource(url);
            QVERIFY(slider.peaks().isEmpty());
        }
    }

    void storyboardOnlyWhileScrubbing()
    {
        QTemporaryDir root;
        videre::Store store(root.filePath("profile"));
        videre::App app(store);
        const auto source = storyboardSource(1100);
        QSignalSpy resolve(&app, &videre::App::resolveRequested);
        QSignalSpy requests(&app, &videre::App::imageRequested);
        QSignalSpy cancelled(&app, &videre::App::cancelRequested);
        app.play(source.item);
        QTRY_COMPARE(resolve.size(), 1);
        emit app.resolved(resolve.first().first().toULongLong(), source);
        QWidget host;
        host.setObjectName("playerPage");
        host.resize(840, 320);
        QWidget video(&host);
        video.setObjectName("videoSurface");
        video.setGeometry(140, 24, 360, 168);
        videre::WaveformSlider slider(&host);
        slider.setGeometry(158, 240, 324, 48);
        slider.setRange(0, 6000);
        host.show();
        slider.setMedia(app, source, 0, -1);
        QCoreApplication::processEvents();
        QVERIFY(requests.isEmpty());
        QVERIFY(slider.peaks().isEmpty());
        video.resize(360, 60);
        slider.setPreview(1800);
        QCoreApplication::processEvents();
        QVERIFY(requests.isEmpty());
        auto *card = host.findChild<QWidget *>("seekPreview");
        QVERIFY(card && card->isVisible());
        const auto timeOnly = card->size();
        video.resize(360, 168);
        QTRY_COMPARE(requests.size(), 1);
        QVERIFY(card->height() > timeOnly.height());
        QVERIFY(card->width() > timeOnly.width());
        const auto item = requests.first().at(1).value<videre::MediaItem>();
        QCOMPARE(item.id, source.item.id);
        QCOMPARE(item.instanceId, source.instanceId);
        QCOMPARE(item.thumbnail, QUrl("videre-storyboard:/0"));
        QCOMPARE(requests.first().at(2).toSize(), QSize(192, 36));
        const auto insideVideo = [&] {
            const QRect surface(video.mapToGlobal(QPoint()), video.size());
            return card->isVisible() && surface.contains(QRect(card->mapToGlobal(QPoint()), card->size()));
        };
        slider.setPreview(0);
        QVERIFY(insideVideo());
        slider.setPreview(1400);
        QImage sheet(192, 36, QImage::Format_RGB32);
        QPainter painter(&sheet);
        painter.fillRect(0, 0, 64, 36, Qt::red);
        painter.fillRect(64, 0, 64, 36, Qt::green);
        painter.fillRect(128, 0, 64, 36, Qt::blue);
        painter.end();
        emit app.imageReady(requests.first().first().toULongLong(), sheet);
        QVERIFY(insideVideo());
        const auto image = card->grab().toImage();
        const int inset = qRound(2 * image.devicePixelRatio());
        QVERIFY(image.pixelColor(inset, inset).alpha() < 32);
        QVERIFY(image.pixelColor(image.width() - 1 - inset, inset).alpha() < 32);
        QVERIFY(image.pixelColor(image.width() / 2, inset).alpha() > 160);
        const int y = image.height() * 4 / 10;
        QVERIFY(image.pixelColor(image.width() * 15 / 100, y).red() > 128);
        QCOMPARE(image.pixelColor(image.width() / 2, y), QColor(Qt::green));
        QVERIFY(image.pixelColor(image.width() * 85 / 100, y).blue() > 128);
        struct PreviewUpdates : QObject {
            int count = 0;
            bool eventFilter(QObject *, QEvent *event) override
            {
                if (event->type() == QEvent::UpdateRequest)
                    ++count;
                return false;
            }
        } updates;
        QCoreApplication::sendPostedEvents(card, QEvent::UpdateRequest);
        card->installEventFilter(&updates);
        for (int step = 1; step <= 120; ++step) {
            slider.setPreview(1400 + step * 4);
            QCoreApplication::sendPostedEvents(card, QEvent::UpdateRequest);
        }
        QCOMPARE(updates.count, 0);
        QCOMPARE(card->grab().toImage(), image);
        slider.setPreview(2000);
        QCoreApplication::sendPostedEvents(card, QEvent::UpdateRequest);
        QVERIFY(updates.count > 0);
        const auto nextSecond = card->grab().toImage();
        QVERIFY(nextSecond != image);
        QCOMPARE(nextSecond.pixelColor(nextSecond.width() / 2, y), QColor(Qt::green));
        QCOMPARE(requests.size(), 1);
        video.setGeometry(174, 36, 288, 140);
        QTRY_VERIFY(insideVideo());
        QCoreApplication::sendPostedEvents(card, QEvent::UpdateRequest);
        updates.count = 0;
        slider.setPreview(2400);
        QCoreApplication::sendPostedEvents(card, QEvent::UpdateRequest);
        QVERIFY(updates.count > 0);
        const auto nextFrame = card->grab().toImage();
        QCOMPARE(nextFrame.pixelColor(nextFrame.width() / 2, nextFrame.height() * 4 / 10), QColor(Qt::blue));
        QTRY_COMPARE(requests.size(), 2);
        QCOMPARE(requests.last().at(1).value<videre::MediaItem>().thumbnail, QUrl("videre-storyboard:/1"));
        slider.setPreview(6000);
        QVERIFY(insideVideo());
        slider.setPreview(-1);
        QVERIFY(!card->isVisible());
        QVERIFY(cancelled.contains({requests.last().first()}));
        emit app.imageReady(requests.last().first().toULongLong(), sheet);
        QVERIFY(!card->isVisible());
        slider.setPreview(3500);
        QTRY_COMPARE(requests.size(), 3);
        store.setSetting("showThumbnails", false);
        QVERIFY(cancelled.contains({requests.last().first()}));
        QVERIFY(!card->isVisible());
        slider.setPreview(1700);
        QCoreApplication::processEvents();
        QCOMPARE(requests.size(), 3);
        QVERIFY(!card->isVisible());
    }

    void seekPreviewStaysInsideScrolledVideo()
    {
        QTemporaryDir root;
        videre::Store store(root.filePath("profile"));
        videre::App app(store);
        const auto source = storyboardSource();
        QSignalSpy resolve(&app, &videre::App::resolveRequested);
        QSignalSpy requests(&app, &videre::App::imageRequested);
        QSignalSpy cancelled(&app, &videre::App::cancelRequested);
        app.play(source.item);
        QTRY_COMPARE(resolve.size(), 1);
        emit app.resolved(resolve.first().first().toULongLong(), source);

        QWidget window;
        window.resize(720, 380);
        QScrollArea scroll(&window);
        scroll.setGeometry(0, 64, 720, 316);
        auto *page = new QWidget;
        page->setObjectName("playerPage");
        page->resize(640, 900);
        scroll.setWidget(page);
        QWidget video(page);
        video.setObjectName("videoSurface");
        video.resize(640, 280);
        videre::WaveformSlider slider(&video);
        slider.setGeometry(16, 230, 608, 40);
        slider.setRange(0, 6000);
        window.show();
        slider.setMedia(app, source, 0, -1);
        slider.setPreview(1500);
        QTRY_COMPARE(requests.size(), 1);
        auto *card = slider.findChild<QWidget *>("seekPreview");
        QVERIFY(card && card->isVisible());
        const auto fullHeight = card->height();
        auto *viewport = scroll.viewport();
        const auto inside = [&] {
            const QRect clip(viewport->mapToGlobal(QPoint()), viewport->size());
            const QRect surface(video.mapToGlobal(QPoint()), video.size());
            const QRect preview(card->mapToGlobal(QPoint()), card->size());
            return card->isVisible() && clip.intersected(surface).contains(preview)
                && preview.bottom() < slider.mapToGlobal(QPoint()).y();
        };
        QVERIFY(inside());
        const int timeOnlyRoom = slider.height() + card->fontMetrics().height();
        scroll.verticalScrollBar()->setValue(slider.y() - timeOnlyRoom);
        QVERIFY(inside());
        QVERIFY(card->height() < fullHeight);
        QVERIFY(cancelled.contains({requests.first().first()}));
        slider.setPreview(1800);
        QVERIFY(inside());
        scroll.verticalScrollBar()->setValue(slider.y());
        QVERIFY(!card->isVisible());
        emit app.imageReady(requests.first().first().toULongLong(), {});
        scroll.verticalScrollBar()->setValue(0);
        QCoreApplication::processEvents();
        QVERIFY(!card->isVisible());
        QCOMPARE(requests.size(), 1);
    }

    void passiveRemotePeaks()
    {
        QTemporaryDir root;
        const auto path = root.filePath("levels.wav");
        QVERIFY(writeAudio(path));
        QFile file(path);
        QVERIFY(file.open(QIODevice::ReadOnly));
        const auto bytes = file.readAll();
        videre::Store store(root.filePath("profile"));
        videre::App app(store);
        videre::StreamAudio observer(&app);
        videre::Source source;
        source.item.kind = videre::Kind::Video;
        source.item.id = "QAfixture01";
        source.item.title = "Synthetic video";
        source.item.instanceId = source.instanceId = "fixture";
        source.item.isPublic = true;
        source.item.durationMs = 4000;
        source.url = QUrl("http://127.0.0.1:1/leased");
        source.lease = std::make_shared<int>(1);
        QSignalSpy resolve(&app, &videre::App::resolveRequested);
        QSignalSpy queries(&app, &videre::App::queryRequested);
        QSignalSpy images(&app, &videre::App::imageRequested);
        app.play(source.item);
        QTRY_COMPARE(resolve.size(), 1);
        emit app.resolved(resolve.first().first().toULongLong(), source);
        videre::WaveformSlider slider;
        QSignalSpy ready(&slider, &videre::WaveformSlider::waveformReady);
        slider.setMedia(app, source, 0, -1);
        slider.show();
        const auto request = observer.begin(source.lease, "127.0.0.1:1", "/leased");
        QVERIFY(request);
        observer.append(request, bytes.size(), bytes);
        observer.finish(request, bytes.size());
        QTRY_COMPARE(ready.size(), 1);
        QCOMPARE(slider.peaks().size(), 256);
        QCOMPARE(slider.peaks().first(), .125f);
        QCOMPARE(slider.peaks().last(), .75f);
        QVERIFY(queries.isEmpty());
        QVERIFY(images.isEmpty());
        store.setSetting("incognito", true);
        QVERIFY(slider.peaks().isEmpty());
        store.setSetting("incognito", false);
        slider.setMedia(app, source, 0, -1);
        const auto stale = observer.begin(source.lease, "127.0.0.1:1", "/leased");
        QVERIFY(stale);
        observer.append(stale, bytes.size(), bytes);
        observer.finish(stale, bytes.size());
        slider.setMedia(app, {}, 0, -1);
        QCoreApplication::processEvents();
        QCOMPARE(ready.size(), 1);
        QVERIFY(slider.peaks().isEmpty());
        store.setSetting("incognito", true);
        slider.setMedia(app, source, 0, -1);
        QVERIFY(!observer.begin(source.lease, "127.0.0.1:1", "/leased"));
    }

    void hoverRepaintsOnlyTheMovingMarker()
    {
        QTemporaryDir root;
        const auto path = root.filePath("levels.wav");
        QVERIFY(writeAudio(path));
        videre::WaveformSlider slider;
        slider.resize(720, 36);
        slider.setSource(QUrl::fromLocalFile(path));
        slider.show();
        QVERIFY(QTest::qWaitForWindowExposed(&slider));
        QTRY_VERIFY(!slider.peaks().isEmpty());

        struct PaintProbe : QObject {
            QRegion area;
            bool eventFilter(QObject *, QEvent *event) override
            {
                if (event->type() == QEvent::Paint)
                    area += static_cast<QPaintEvent *>(event)->region();
                return false;
            }
        } probe;
        slider.installEventFilter(&probe);
        const auto move = [&](int x, int y) {
            const QPoint point(x, y);
            QMouseEvent event(QEvent::MouseMove, point, slider.mapToGlobal(point),
                              Qt::NoButton, Qt::NoButton, Qt::NoModifier);
            QApplication::sendEvent(&slider, &event);
            QCoreApplication::sendPostedEvents(nullptr, QEvent::UpdateRequest);
        };
        move(180, 18);
        probe.area = {};
        move(360, 18);
        QVERIFY(probe.area.contains(QPoint(180, 18)));
        QVERIFY(probe.area.contains(QPoint(360, 18)));
        QVERIFY(!probe.area.contains(QPoint(270, 18)));

        probe.area = {};
        move(360, 19);
        QVERIFY(probe.area.isEmpty());

        QEvent leave(QEvent::Leave);
        QApplication::sendEvent(&slider, &leave);
        QCoreApplication::sendPostedEvents(nullptr, QEvent::UpdateRequest);
        QVERIFY(probe.area.contains(QPoint(360, 18)));
        QVERIFY(!probe.area.contains(QPoint(270, 18)));
    }

    void absoluteSeek()
    {
        videre::WaveformSlider slider;
        slider.setLayoutDirection(Qt::LeftToRight);
        slider.setRange(0, 10000);
        slider.resize(800, 40);
        slider.show();
        QSignalSpy released(&slider, &QSlider::sliderReleased);
        QTest::mousePress(&slider, Qt::LeftButton, {}, {200, 20});
        QVERIFY(slider.isSliderDown());
        QVERIFY(slider.sliderPosition() > 2200 && slider.sliderPosition() < 2800);
        QTest::mouseMove(&slider, {600, 20});
        QTest::mouseRelease(&slider, Qt::LeftButton, {}, {600, 20});
        QVERIFY(slider.value() > 7200 && slider.value() < 7800);
        QCOMPARE(released.size(), 1);
        slider.setLayoutDirection(Qt::RightToLeft);
        QTest::mouseClick(&slider, Qt::LeftButton, {}, {600, 20});
        QVERIFY(slider.value() > 2200 && slider.value() < 2800);
        QCOMPARE(released.size(), 2);
    }
};

}

QTEST_MAIN(WaveformTest)
#include "waveform_test.moc"
