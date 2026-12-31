#pragma once

#include <QString>
#include <functional>

namespace videre::transfer {

struct TakeoutError {
    QString message;
};

using ReadCsv = std::function<void(const QString &, const QByteArray &)>;
void readTakeoutFiles(const QString &path, const ReadCsv &read);

}
