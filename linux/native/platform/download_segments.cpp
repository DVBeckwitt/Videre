#include "download_segments.h"
#include "download_mux.h"
#include "network/download_policy.h"

#include <algorithm>
#include <utility>

namespace videre {

bool eligiblePublicDownload(const MediaItem &item) {
    return download_policy::eligible(item);
}

QJsonArray downloadSkipCategories(const Store &store) {
    return download_policy::skipCategories(store);
}

std::optional<Query> downloadSegmentQuery(const Store &store, const MediaItem &item, bool requested) {
    if (!requested || !eligiblePublicDownload(item))
        return {};
    const auto categories = downloadSkipCategories(store);
    if (categories.isEmpty())
        return {};
    Query query;
    query.type = QueryType::SponsorSegments;
    query.id = item.id;
    query.options.insert("categories", categories);
    if (item.durationMs > 0)
        query.options.insert("durationMs", item.durationMs);
    return query;
}

DownloadEdits downloadEdits(const Store &store, const MediaItem &item, const Query &query,
                            const Result &result) {
    const auto current = downloadSegmentQuery(store, item, true);
    if (!current || current->type != query.type || current->id != query.id ||
        current->options.value("categories") != query.options.value("categories") ||
        (!result.instanceId.isEmpty() && result.instanceId != item.instanceId))
        return {{}, QObject::tr("The recording or SponsorBlock settings changed. Retry the download.")};
    const auto segments = result.extra.value("segments");
    if (!result.error.isEmpty() || !segments.isArray() || item.durationMs <= 0)
        return {{}, QObject::tr("Could not verify SponsorBlock segments for this recording.")};
    const auto rows = segments.toArray();
    if (rows.size() > maxDownloadCuts)
        return {{}, QObject::tr("There are too many SponsorBlock segments to edit this recording.")};
    const auto categories = query.options.value("categories").toArray();
    QList<QPair<qint64, qint64>> ranges;
    for (const auto &value : rows) {
        const auto row = value.toObject();
        const auto start = row.value("startMs").toInteger(-1);
        const auto end = row.value("endMs").toInteger(-1);
        if (!categories.contains(row.value("category")) ||
            (row.contains("actionType") && row.value("actionType") != "skip") || start < 0 || end <= start ||
            end > item.durationMs)
            return {{}, QObject::tr("SponsorBlock returned an invalid segment for this recording.")};
        ranges.append({start, end});
    }
    std::sort(ranges.begin(), ranges.end());
    DownloadEdits edits;
    for (const auto &range : std::as_const(ranges)) {
        if (edits.cuts.isEmpty() || edits.cuts.last().second < range.first)
            edits.cuts.append(range);
        else
            edits.cuts.last().second = qMax(edits.cuts.last().second, range.second);
    }
    if (edits.cuts.size() == 1 && edits.cuts.first().first == 0 &&
        edits.cuts.first().second == item.durationMs)
        return {{}, QObject::tr("These segments would remove the entire recording.")};
    return edits;
}

}
