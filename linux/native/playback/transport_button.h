#pragma once

#include <QToolButton>

namespace videre {

class TransportButton final : public QToolButton {
public:
    enum Icon {
        Play, Pause, Previous, Next, Stop, Mute, Low, High, Shuffle, Repeat, RepeatOne,
        Queue, Expand, Collapse, Fullscreen, PictureInPicture, Captions, Sound,
        Options, Clock, Rewind, Forward, Music, Video, Close
    };

    explicit TransportButton(Icon icon, const QString &description, QWidget *parent,
                             int size = 36);
    void setActionIcon(Icon icon, const QString &description);
    void setEmphasized(bool emphasized);
    void setSeekSeconds(int seconds);
    int seekSeconds() const { return seekSeconds_; }

protected:
    void paintEvent(QPaintEvent *) override;
    void enterEvent(QEnterEvent *event) override;
    void leaveEvent(QEvent *event) override;

private:
    Icon icon_;
    bool emphasized_ = false;
    int seekSeconds_ = 10;
};

QString playbackTime(qint64 milliseconds);

}
