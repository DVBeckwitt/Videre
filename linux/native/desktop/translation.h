#pragma once

#include <QList>
#include <QPair>
#include <QString>

class QApplication;

namespace videre {

class Store;

QList<QPair<QString, QString>> availableLanguages();
QString uiLanguage(const Store &store);
bool setUiLanguage(const Store &store, const QString &code);
void installTranslations(QApplication &application, const Store &store);

}
