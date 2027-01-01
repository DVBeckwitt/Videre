#pragma once

#include <QString>

class QWidget;

namespace videre {

void applyTheme(const QString &name, const QString &palette = QStringLiteral("purple"),
                bool blackBackground = false, bool reduceMotion = false);
int feedbackDuration(const QWidget *widget);
bool isPurpleTheme();

}
