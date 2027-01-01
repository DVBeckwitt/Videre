#pragma once

#include <QByteArray>
#include <QString>

namespace videre::support {

inline constexpr int archiveLimit = 64 * 1024 * 1024;

bool stageInstaller(const QByteArray &bytes, const QByteArray &sha256, const QString &asset,
                    const QString &destination);

}
