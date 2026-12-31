#pragma once

#include <QString>

class QWidget;

namespace videre {
class App;
class Downloads;

bool downloadSpaceAvailable(const QString &directory, qint64 growth);
void manageDownloads(App &app, Downloads &downloads, QWidget *parent);
}
