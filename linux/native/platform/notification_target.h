#pragma once

#include "core/durable.h"
#include "core/store.h"

#include <QRegularExpression>
#include <optional>

namespace videre {

inline std::optional<MediaItem> notificationTarget(const Instance &selected, const MediaItem &item) {
    static const QRegularExpression identifier(R"(\A[A-Za-z0-9_-]{1,128}\z)");
    if ((item.kind != Kind::Channel && item.kind != Kind::Playlist) || !item.isPublic ||
        !identifier.match(item.id).hasMatch() || item.title.trimmed().isEmpty() ||
        restrictedPlaybackOrigin(item) || item.extra.value("mix").toBool() ||
        (item.kind == Kind::Playlist && item.id.startsWith("RD") && !item.id.startsWith("RDCLAK5uy_")) ||
        selected.id.isEmpty() || selected.id != item.instanceId || selected.url.isEmpty())
        return {};
    const auto endpoint = selected.url.toString(QUrl::FullyEncoded);
    if (item.extra.contains("notificationEndpoint") &&
        item.extra.value("notificationEndpoint").toString() != endpoint)
        return {};
    MediaItem target;
    target.kind = item.kind;
    target.id = item.id;
    target.title = item.title.trimmed();
    target.isPublic = true;
    target.instanceId = selected.id;
    target.extra.insert("notificationEndpoint", endpoint);
    return target;
}

inline std::optional<MediaItem> notificationTarget(const Store &store, const MediaItem &item) {
    if (store.setting("incognito", false).toBool())
        return {};
    const auto instances = store.instances();
    return instances.isEmpty() ? std::nullopt : notificationTarget(instances.first(), item);
}

inline bool notificationEnabled(const Store &store, const MediaItem &item) {
    const auto target = notificationTarget(store, item);
    if (!target)
        return false;
    const auto saved = store.items("notificationTargets");
    for (const auto &row : saved) {
        if (row.kind == item.kind && row.id == item.id)
            return row.instanceId == target->instanceId && row.isPublic && !restrictedPlaybackOrigin(row) &&
                   row.extra.value("notificationEndpoint") == target->extra.value("notificationEndpoint");
    }
    return false;
}

inline bool setNotificationEnabled(Store &store, const MediaItem &item, bool enabled) {
    const auto target = notificationTarget(store, item);
    if (!target)
        return false;
    if (enabled)
        store.save("notificationTargets", *target);
    else if (notificationEnabled(store, *target))
        store.remove("notificationTargets", *target);
    return true;
}

}
