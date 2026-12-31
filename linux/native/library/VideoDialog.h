#pragma once

#include "VideoPairings.h"

class QWidget;

namespace videre::library {

struct VideoChoice {
    QString path;
    qint64 offsetMs = 0;
    bool selectedFile = false;
};

std::optional<VideoChoice> chooseVideo(QWidget *parent, const QString &title,
                                       const std::optional<VideoPairing> &current);

}
