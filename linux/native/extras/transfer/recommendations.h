#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QStringList>

namespace videre::transfer {

bool readRecommendationSetting(const QString &key, const QString &text, QJsonObject &settings,
                               QJsonObject &collections, QStringList &notices);
void writeRecommendationSettings(const QJsonObject &profile, QJsonArray &settings, QStringList &notices);
QJsonArray portableStarterArtists(const QJsonValue &value);

}
