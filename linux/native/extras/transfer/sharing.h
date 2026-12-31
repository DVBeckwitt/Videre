#pragma once

#include "core/models.h"

class QImage;
class QWidget;

namespace videre {
class App;
namespace transfer {
QUrl shareLink(const MediaItem &item, const QUrl &instance, bool youtube, qint64 seconds = -1);
QImage renderCard(const QString &text, const QString &attribution, int palette);
void showSharing(App &app, const MediaItem &item, QWidget *parent);
}
}
