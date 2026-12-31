#pragma once

#include "core/app.h"

class QDialog;
class QNetworkAccessManager;

namespace videre::lyrics {

QDialog *openLyrics(App &app, const MediaItem &item, QNetworkAccessManager *manager = nullptr);

}
