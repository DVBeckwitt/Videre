#pragma once

#include "core/app.h"
#include <QJsonArray>

namespace videre::lyrics {

enum class Format { Plain, Timed, WebVtt, SubRip };

QString formatTranscript(const QJsonArray &lines, Format format);
QString transcriptName(const QString &title, const QString &language);
void exportTranscript(App &app, const MediaItem &item, const QJsonArray &lines, const QString &language);

}
