#pragma once

#include "core/models.h"

namespace videre {

struct LocalRevision {
    QJsonValue revision;
    qint64 bytes = 0;
    QString format;
    QString sponsorEditId;
    bool downloaded = false;
    bool sponsorSegmentsRemoved = false;

    bool operator==(const LocalRevision &) const = default;
};

inline LocalRevision localRevision(const MediaItem &item) {
    const auto &data = item.extra;
    return {data["revision"], data["downloadBytes"].toInteger(), data["downloadFormat"].toString(),
            data["sponsorEditId"].toString(), data["downloaded"].toBool(),
            data["sponsorSegmentsRemoved"].toBool()};
}

}
