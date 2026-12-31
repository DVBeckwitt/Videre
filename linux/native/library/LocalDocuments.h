#pragma once

#include "Track.h"

#include <QByteArray>
#include <functional>
#include <stop_token>

class QFile;

namespace videre::library {

std::optional<QByteArray> readDocument(const QString &path, qint64 maxBytes);
std::optional<QString> decodeDocument(const QByteArray &data, bool legacy = false);
bool sameRevision(int directory, const QByteArray &name, const FileRevision &revision);
using FileWriter = std::function<bool(QFile &source, QFile &target, QString *error)>;
bool saveFile(const QString &path, const std::optional<FileRevision> &approved, const FileWriter &writer,
              QString *error, std::stop_token stop = {});
bool writeDocument(const QString &path, const QByteArray &data, const std::optional<FileRevision> &approved,
                   QString *error);

}
