#pragma once

#include "core/app.h"

class QDialog;

namespace videre::lyrics {

struct Appearance {
    int textSize = 20;
    bool centered = false;
    bool multiline = true;
    bool trim = false;
    int delay = 0;
};

Appearance appearance(const Store &store, const QString &recording);
QDialog *readerSettings(QWidget *parent, App &app, const QString &recording);
QDialog *editLyrics(QWidget *parent, App &app, const MediaItem &item, const QString &key,
                    const QString &previous, const QString &text, int delay);

}
