#pragma once

#include <QFutureWatcher>
#include <QPointer>
#include <QSlider>
#include <QUrl>

namespace videre {

class App;
class SeekPreview;
class StreamAudio;
struct Source;

class WaveformSlider final : public QSlider {
    Q_OBJECT
public:
    explicit WaveformSlider(QWidget *parent = nullptr);
    ~WaveformSlider() override;

    void setSource(const QUrl &localFile, qint64 startMs = 0, qint64 endMs = -1,
                   const QString &profileId = {});
    void setMedia(App &app, const Source &source, qint64 startMs, qint64 endMs);
    void setVideoOverlay(bool enabled);
    void setPreview(qint64 positionMs);
    const QVector<float> &peaks() const { return samples; }
    QSize sizeHint() const override;

signals:
    void waveformReady(bool available);

protected:
    void paintEvent(QPaintEvent *event) override;
    void mousePressEvent(QMouseEvent *event) override;
    void mouseMoveEvent(QMouseEvent *event) override;
    void mouseReleaseEvent(QMouseEvent *event) override;
    void leaveEvent(QEvent *event) override;
    void showEvent(QShowEvent *event) override;
    void hideEvent(QHideEvent *event) override;

private:
    int positionAt(int x) const;
    void setHoverPosition(int x);
    void clearPreview();
    void decodeLocal(const QUrl &file, qint64 startMs, qint64 endMs, const QString &profileId);

    QFutureWatcher<QVector<float>> decoder;
    QVector<float> samples;
    QPointer<SeekPreview> preview;
    QPointer<StreamAudio> observer;
    QUrl localMedia;
    bool localVideo = false;
    QString profile;
    qint64 clipStart = 0;
    qint64 clipEnd = -1;
    qint64 previewMs = -1;
    QList<QMetaObject::Connection> streamConnections;
    bool videoOverlay = false;
    int hoverX = -1;
};

}
