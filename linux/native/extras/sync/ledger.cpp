#include "core/durable.h"
#include "ledger.h"

#include <QJsonArray>
#include <QUuid>
#include <algorithm>
#include <exception>
#include <utility>

namespace videre::sync {
namespace {

constexpr auto bucket = "syncCheckpoints";
constexpr auto scope = "syncCollection";
constexpr auto client = "syncDevice";
constexpr auto pending = "clear-watch";

}

Ledger::Ledger(Store &store) : store(store) {}

bool Ledger::load(const QString &collection) {
    points = {};
    bases = {};
    clearOperation.clear();
    if (store.setting(scope).toString() != collection) {
        store.clear(bucket);
        store.setSetting(client, QUuid::createUuid().toString(QUuid::WithoutBraces));
        store.setSetting(scope, collection);
    }
    device = store.setting(client).toString();
    if (QUuid(device).isNull() || store.count(bucket) > maxItems + 1)
        return false;
    const auto rows = store.items(bucket);
    for (const auto &row : rows) {
        if (row.id == pending) {
            clearOperation = row.extra.value("operation").toString();
            if (QUuid(clearOperation).isNull())
                return false;
            continue;
        }
        const auto list = row.extra.value("checkpoints").toArray();
        if (!validKey(row.id) || list.isEmpty() || points.contains(row.id) || points.size() >= maxItems)
            return false;
        auto &alternatives = points[row.id];
        for (const auto &value : list) {
            const auto point = Point::decode(value.toObject());
            if (!point || !insert(alternatives, *point))
                return false;
        }
        if (row.extra.contains("base")) {
            const auto base = Point::decode(row.extra.value("base").toObject());
            if (!base)
                return false;
            bases.insert(row.id, *base);
        }
    }
    return true;
}

const Document &Ledger::document() const { return points; }

QString Ledger::keyFor(const MediaItem &item) {
    if (restrictedPlaybackOrigin(item))
        return {};
    QString key;
    if (item.kind == Kind::Video && !item.live && !item.extra.value("openedFile").toBool())
        key = "watch:" + item.id;
    if (item.kind == Kind::Episode)
        key = "podcast:" + item.extra.value("syncTimelineId").toString();
    return validKey(key) ? key : QString();
}

MediaItem Ledger::row(const QString &key) const {
    MediaItem item;
    item.id = key;
    QJsonArray saved;
    for (const auto &point : points.value(key))
        saved.append(point.encode());
    item.extra.insert("checkpoints", saved);
    if (auto base = bases.constFind(key); base != bases.cend())
        item.extra.insert("base", base->encode());
    return item;
}

std::optional<qint64> Ledger::position(const MediaItem &item) {
    const auto key = keyFor(item);
    const auto current = points.constFind(key);
    if (current == points.cend())
        return std::nullopt;
    const auto old = bases.constFind(key);
    const auto selected = resume(current.value(), item.durationMs,
                                 old == bases.cend() ? std::nullopt : std::optional<Point>(*old));
    if (!selected)
        return std::nullopt;
    if (old == bases.cend() || *selected != *old) {
        bases.insert(key, *selected);
        store.save(bucket, row(key));
    }
    return selected->position;
}

bool Ledger::record(const MediaItem &item, qint64 positionMs, qint64 durationMs, bool completed) {
    const auto key = keyFor(item);
    if (key.isEmpty() || durationMs <= 0 || durationMs > maxDurationMs)
        return false;
    Point point;
    point.position = completed ? 0 : std::clamp<qint64>(positionMs, 0, durationMs);
    point.duration = durationMs;
    point.intent = completed ? Intent::Completed : Intent::Position;
    if (bases.contains(key) && bases.value(key).samePosition(point))
        return false;
    return advance(key, point, false);
}

bool Ledger::advance(const QString &key, Point next, bool resolve) {
    if (!points.contains(key) && points.size() >= maxItems)
        return false;
    auto choices = points.value(key);
    next.revision = bases.value(key).revision;
    for (const auto &old : std::as_const(choices))
        for (auto it = old.revision.cbegin(); it != old.revision.cend(); ++it)
            if (resolve || it.key() == device)
                next.revision[it.key()] = qMax(next.revision.value(it.key()), it.value());
    ++next.revision[device];
    if (!insert(choices, next))
        return false;
    points.insert(key, choices);
    bases.insert(key, next);
    store.save(bucket, row(key));
    return true;
}

bool Ledger::choose(const QString &key, const Point &selected, const Alternatives &shown) {
    if (points.value(key) != shown || !shown.contains(selected) || !conflict(shown))
        return false;
    return advance(key, selected, true);
}

QString Ledger::pendingClear() const { return clearOperation; }

bool Ledger::resetWatch(const QString &videoId) {
    if (!videoId.isEmpty()) {
        const auto key = "watch:" + videoId;
        if (!validKey(key) || !advance(key, {0, 0, Intent::Reset, {}}, true))
            return false;
        MediaItem video;
        video.id = videoId;
        store.setProgress(video, 0);
        return true;
    }
    return clearVideos(points, QUuid::createUuid().toString(QUuid::WithoutBraces));
}

std::optional<Document> Ledger::prepare(const Document &remote, const QString &operation) {
    if (operation != clearOperation)
        return std::nullopt;
    if (!operation.isEmpty()) {
        Document unseen;
        for (auto it = remote.cbegin(); it != remote.cend(); ++it)
            if (it.key().startsWith("watch:") && !points.contains(it.key()))
                unseen.insert(it.key(), it.value());
        if (!unseen.isEmpty() && !clearVideos(unseen, operation))
            return std::nullopt;
    }
    return points;
}

bool Ledger::clearVideos(const Document &targets, const QString &operation) {
    Document updates = points;
    auto selected = bases;
    QStringList videos;
    for (auto it = targets.cbegin(); it != targets.cend(); ++it) {
        if (!it.key().startsWith("watch:"))
            continue;
        Point reset{0, 0, Intent::Reset, {}};
        for (const auto &point : it.value())
            for (auto version = point.revision.cbegin(); version != point.revision.cend(); ++version)
                reset.revision[version.key()] = qMax(reset.revision.value(version.key()), version.value());
        ++reset.revision[device];
        Alternatives replacement;
        if (!insert(replacement, reset))
            return false;
        updates.insert(it.key(), replacement);
        selected.insert(it.key(), reset);
        videos.append(it.key().mid(6));
    }
    if (updates.size() > maxItems || !replace(std::move(updates), std::move(selected), operation))
        return false;
    for (const auto &id : std::as_const(videos)) {
        MediaItem video;
        video.id = id;
        if (store.progress(video))
            store.setProgress(video, 0);
    }
    return true;
}

bool Ledger::apply(const Document &updated, const QString &operation) {
    if (operation != clearOperation)
        return false;
    auto result = merge(points, updated);
    if (!result)
        return false;
    if (operation.isEmpty() && equivalent(points, *result))
        return true;
    return replace(std::move(*result), bases, {});
}

bool Ledger::replace(Document updated, QMap<QString, Point> selections, const QString &operation) {
    auto previous = std::exchange(points, std::move(updated));
    auto previousBases = std::exchange(bases, std::move(selections));
    Items rows;
    rows.reserve(points.size() + 1);
    if (!operation.isEmpty()) {
        MediaItem marker;
        marker.id = pending;
        marker.extra["operation"] = operation;
        rows.append(marker);
    }
    for (auto it = points.cbegin(); it != points.cend(); ++it)
        rows.append(row(it.key()));
    try {
        store.replace(bucket, rows);
    } catch (const std::exception &) {
        points = std::move(previous);
        bases = std::move(previousBases);
        return false;
    }
    clearOperation = operation;
    return true;
}

}
