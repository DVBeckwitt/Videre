#pragma once

#include "LocalLyrics.h"
#include "core/app.h"
#include <functional>

class QDialog;
class QPlainTextEdit;
class QWidget;

namespace videre::library {

struct LyricAppearance {
    int textSize = 20;
    bool centered = false;
    bool multiline = true;
    bool trim = false;
    int delay = 0;

    void applyTo(QPlainTextEdit *view) const;
    QString formatText(const QString &text) const;
};

LyricAppearance lyricAppearance(const Store &store, const QString &recording);
QDialog *lyricPreferences(QWidget *parent, App &app, const QString &recording);
bool stampLyricLine(QPlainTextEdit *editor, qint64 positionMs);

using EmbedLyrics = std::function<void(const QString &, std::function<void(bool)>)>;

void showLyrics(QWidget *parent, App &app, const Track &track, LocalLyrics lyrics,
                std::function<bool()> current, EmbedLyrics embed);

}
