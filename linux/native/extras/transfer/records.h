#pragma once

#include <QJsonArray>
#include <QString>

namespace videre::transfer {

QJsonArray convertRecords(const QString &section, const QJsonArray &rows, bool fromAndroid);

}
