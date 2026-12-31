#include "playback/waveform_slider.h"

#include <QDataStream>
#include <QFile>
#include <QTemporaryDir>
#include <QTest>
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

    void absoluteSeek()
    {
        videre::WaveformSlider slider;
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
