#pragma once

class QMainWindow;
class QWidget;

namespace videre {
class App;
QWidget *createMusicCharts(App &app);
void installCharts(App &app, QMainWindow &window);
}
