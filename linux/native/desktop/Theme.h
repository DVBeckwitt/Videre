#pragma once

#include <QString>

class QApplication;
class QToolButton;
class QWidget;

namespace videre {

void installPopupControls(QApplication &application);
QToolButton *popupCloseButton(QWidget *parent);
void applyTheme(const QString &name, const QString &palette = QStringLiteral("purple"),
                bool blackBackground = false, bool reduceMotion = false);
int feedbackDuration(const QWidget *widget);
bool isPurpleTheme();

}
