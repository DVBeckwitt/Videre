#pragma once

#include "playback/segments.h"

namespace videre::download_policy {

inline bool eligible(const MediaItem &item) {
    static const QRegularExpression videoId(R"(\A[A-Za-z0-9_-]{11}\z)");
    if ((item.kind != Kind::Song && item.kind != Kind::Video) || !item.isPublic || item.live ||
        !item.url.isEmpty() || !videoId.match(item.id).hasMatch())
        return false;
    const auto &extra = item.extra;
    for (const auto *key : {"isListed", "isPublic"})
        if (extra.contains(key) && !extra.value(key).toBool())
            return false;
    for (const auto *key : {"authenticated", "isUpcoming", "isPrivate", "private", "isUnlisted",
                            "membersOnly", "isMembersOnly", "paid", "premium", "downloaded", "libraryPath",
                            "openedFile", "downloadPlaybackOnly", "sponsorSegmentsRemoved"})
        if (extra.contains(key) && extra.value(key).toBool(true))
            return false;
    for (const auto *key : {"privacy", "visibility"})
        if (extra.contains(key) && extra.value(key).toString().trimmed().toLower() != "public")
            return false;
    return true;
}

inline QJsonArray skipCategories(const Store &store) {
    const auto enabled = store.setting("sponsorBlock", false);
    const auto incognito = store.setting("incognito", false);
    if (enabled.typeId() != QMetaType::Bool || !enabled.toBool() || incognito.typeId() != QMetaType::Bool ||
        incognito.toBool())
        return {};
    QJsonArray selected;
    const auto policies = sponsorPolicies(store);
    for (const auto &category : sponsorCategories())
        if (policies.value(category.id) == SponsorPolicy::Skip)
            selected.append(category.id);
    return selected;
}

}
