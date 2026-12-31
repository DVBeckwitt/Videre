#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QMap>
#include <QStringList>

namespace videre::transfer {

void readNavigation(const QMap<QString, QString> &layout, QJsonObject &preferences, QStringList &warnings);
void writeNavigation(const QJsonObject &preferences, QJsonArray &settings, QStringList &warnings);

}
