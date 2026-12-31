#pragma once

#include "mixes.h"

class QDialog;
class QWidget;

namespace videre::mixes {

QWidget *smartPlaylists(App &app, QWidget *parent);
QDialog *playlistEditor(App &app, const QString &target, QWidget *parent);
QDialog *savedQueues(App &app, QWidget *parent);
QDialog *shareQueue(App &app, QWidget *parent);

}
