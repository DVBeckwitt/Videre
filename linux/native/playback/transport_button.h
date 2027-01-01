#pragma once

#include <QToolButton>

class QVariantAnimation;

namespace videre {

class TransportButton final : public QToolButton {
public:
    enum Icon {
        Play, Pause, Previous, Next, Stop, Mute, Low, High, Shuffle, Repeat, RepeatOne,
        Queue, Expand, Collapse, Fullscreen, PictureInPicture, Captions, Sound,
        Options, Clock, Rewind, Forward, Music, Video, Close, CopyTranscript, Download, Theater,
        ExitFullscreen, Pin, Maximize, Restore
    };

    explicit TransportButton(Icon icon, const QString &description, QWidget *parent,
                             int size = 36);
    void setActionIcon(Icon icon, const QString &description);
    void setEmphasized(bool emphasized);
    void setCompact(bool compact);
    void setOverlay(bool overlay);
    void setSeekSeconds(int seconds);
    int seekSeconds() const { return seekSeconds_; }

protected:
    void paintEvent(QPaintEvent *) override;
    void keyPressEvent(QKeyEvent *event) override;
    void enterEvent(QEnterEvent *event) override;
    void leaveEvent(QEvent *event) override;

private:
    void setHover(bool hovered);

    QVariantAnimation *fade_ = nullptr;
    qreal hover_ = 0;
    Icon icon_;
    const int regularSize_;
    bool compact_ = false;
    bool overlay_ = false;
    bool emphasized_ = false;
    int seekSeconds_ = 10;
};

QString playbackTime(qint64 milliseconds);

}
