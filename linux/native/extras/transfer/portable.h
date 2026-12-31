#pragma once

#include <QJsonObject>
#include <QStringList>

namespace videre::transfer {

inline constexpr qsizetype playlistLimit = 10000;
inline constexpr qsizetype musicLimit = 5 * 1024 * 1024;

enum class Format { Native, Android, NewPipe, MusicHistory, PlayCounts };

struct Import {
    QJsonObject profile;
    QString error;
    QStringList skipped;
    qsizetype count = 0;
    Format format = Format::Native;
};

Import decode(const QByteArray &data);
QByteArray encode(const QJsonObject &profile, Format format, QString &error, QStringList &skipped);

}
