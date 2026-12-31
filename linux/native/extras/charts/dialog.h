#pragma once

#include "charts.h"
#include <QNetworkAccessManager>
#include <memory>

class QDialog;

namespace videre::charts {
QDialog *open(App &app, QMainWindow &window, std::unique_ptr<QNetworkAccessManager> network);
}
