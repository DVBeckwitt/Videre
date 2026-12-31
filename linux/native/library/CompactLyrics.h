#pragma once

#include "core/app.h"

class QDialog;
class QPushButton;

namespace videre::library {

QString lyricStorageKey(const MediaItem &item);
void installLyricDisplays(App &app);
void refreshLocalLyricDisplays(App &app);
QPushButton *compactLyricsButton(QDialog *reader, App &app, const MediaItem &item);

}
