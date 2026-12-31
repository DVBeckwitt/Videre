#pragma once

#include "charts.h"
#include <QNetworkAccessManager>
#include <memory>

class QDialog;

namespace videre {
struct MediaItem;
}

namespace videre::charts {
QDialog *open(App &app, QMainWindow &window, std::unique_ptr<QNetworkAccessManager> network);
QDialog *similar(App &app, QMainWindow &window, const MediaItem &item,
                 std::unique_ptr<QNetworkAccessManager> network);
}
