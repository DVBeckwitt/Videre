#pragma once

#include "LocalLyrics.h"
#include "core/app.h"
#include <functional>

class QWidget;

namespace videre::library {

using EmbedLyrics = std::function<void(const QString &, std::function<void(bool)>)>;

void showLyrics(QWidget *parent, App &app, const Track &track, LocalLyrics lyrics,
                std::function<bool()> current, EmbedLyrics embed);

}
