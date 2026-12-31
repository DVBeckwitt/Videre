#pragma once

#include "core/app.h"

class QDialog;

namespace videre::lyrics {

QDialog *editLyrics(QWidget *parent, App &app, const MediaItem &item, const QString &key,
                    const QString &previous, const QString &text, int delay);

}
