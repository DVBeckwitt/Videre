#pragma once

#include "core/store.h"
#include <optional>

namespace videre {

struct DownloadEdits {
    QList<QPair<qint64, qint64>> cuts;
    QString error;
};

bool eligiblePublicDownload(const MediaItem &item);
QJsonArray downloadSkipCategories(const Store &store);
std::optional<Query> downloadSegmentQuery(const Store &store, const MediaItem &item, bool requested);
DownloadEdits downloadEdits(const Store &store, const MediaItem &item, const Query &query,
                            const Result &result);

}
