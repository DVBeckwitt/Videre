#pragma once

#include "charts.h"
#include <QNetworkAccessManager>
#include <memory>

class QDialog;

namespace videre {
struct MediaItem;
}

namespace videre::charts {
QWidget *page(App &app, std::unique_ptr<QNetworkAccessManager> network);
QDialog *similar(App &app, QMainWindow &window, const MediaItem &item,
                 std::unique_ptr<QNetworkAccessManager> network);
}
