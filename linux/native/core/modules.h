#pragma once

#include "core/app.h"

class QWidget;
class QMainWindow;

namespace videre {

struct Views {
    QWidget *player = nullptr;
    QWidget *transport = nullptr;
    QWidget *queue = nullptr;
    QWidget *localMusic = nullptr;
    QWidget *downloads = nullptr;
    QWidget *podcasts = nullptr;
    QWidget *playerMetadata = nullptr;
    QWidget *(*musicCharts)(App &) = nullptr;
};

void installNetwork(App &app);
void installPlayback(App &app, Views &views);
void installLibrary(App &app, Views &views);
void installPlatform(App &app, Views &views);
QMainWindow *createWindow(App &app, const Views &views);
void installTransfer(App &app);
void installCast(App &app);
void installLyrics(App &app);
void installWatch(App &app);

}
