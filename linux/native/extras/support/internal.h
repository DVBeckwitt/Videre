#pragma once

#include "client.h"
#include "support.h"

class QDialog;
class QLabel;
class QVBoxLayout;
class QSize;

namespace videre::support {

inline constexpr auto automaticKey = "support/automaticUpdates";
inline constexpr auto statusKey = "support/updateStatus";

void attach(App &app, QMainWindow &window, const Network &network);
QDialog *notesDialog(QMainWindow &window);
QDialog *feedbackDialog(App &app, QMainWindow &window, const Network &network);
void fitDialog(QDialog &dialog, const QSize &preferred);
QVBoxLayout *scrollPanel(QVBoxLayout *outer);
QLabel *paragraph(const QString &text = {});

}
