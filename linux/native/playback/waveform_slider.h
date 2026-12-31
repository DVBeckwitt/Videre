#pragma once

#include <QFutureWatcher>
#include <QSlider>
#include <QUrl>

namespace videre {

class WaveformSlider final : public QSlider {
    Q_OBJECT
public:
    explicit WaveformSlider(QWidget *parent = nullptr);
    ~WaveformSlider() override;

    void setSource(const QUrl &localFile, qint64 startMs = 0, qint64 endMs = -1,
                   const QString &profileId = {});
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

private:
    int positionAt(int x) const;
    QFutureWatcher<QVector<float>> decoder;
    QVector<float> samples;
    int hoverX = -1;
};

}
