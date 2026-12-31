#pragma once

#include <QJsonArray>
#include <QStringList>

namespace videre::transfer {

constexpr int minimumPasswordLength = 12;
constexpr int maximumPasswordLength = 256;

struct BackupFile {
    QByteArray bytes;
    QStringList notices;
    QString error;
};

struct ProfileArchive {
    QJsonArray profiles;
    int accounts = 0;
    int sessions = 0;
    QStringList notices;
    QString error;
};

BackupFile saveProfiles(const QJsonArray &profiles, const QString &active, const QString &password);
ProfileArchive openProfiles(const QByteArray &data, const QString &password);

}
