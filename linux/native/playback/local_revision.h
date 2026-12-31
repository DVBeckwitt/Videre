#pragma once

#include "core/models.h"

namespace videre {

struct LocalRevision {
    QJsonValue revision;
    qint64 bytes = 0;
    QString format;
    bool downloaded = false;

    bool operator==(const LocalRevision &) const = default;
};

inline LocalRevision localRevision(const MediaItem &item) {
    const auto &data = item.extra;
    return {data["revision"], data["downloadBytes"].toInteger(), data["downloadFormat"].toString(),
            data["downloaded"].toBool()};
}

}
