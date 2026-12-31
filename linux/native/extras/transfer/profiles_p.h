#pragma once

#include "profiles.h"
#include <QJsonObject>

namespace videre::transfer {

struct Invalid {
    QString message;
};

QJsonObject androidProfile(const QJsonObject &profile, QStringList &warnings);
QJsonObject linuxProfile(const QJsonObject &android, QStringList &warnings);
QByteArray sealProfiles(const QJsonObject &payload, const QString &password);
QJsonObject unsealProfiles(const QByteArray &data, const QString &password);

}
