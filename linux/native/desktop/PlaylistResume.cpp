#include "PlaylistResume.h"
#include "core/durable.h"
#include "core/portable.h"
#include "core/store.h"

#include <algorithm>

namespace videre {

bool PlaylistPosition::matches(const MediaItem &item) const {
    if (item.key() != itemKey)
        return false;
    if (!profile::editedTimeline(item.extra))
        return sponsorEditId.isEmpty();
    return !sponsorEditId.isEmpty() && item.extra.value("sponsorEditId").toString() == sponsorEditId;
}

MediaItem withoutPlaybackContext(MediaItem item) {
    if (item.extra.isEmpty())
        return item;
    for (const auto key : {"watchedAt", "positionMs", "playedMs", "skipped", "musicPlays", "source",
                           "playlistId", "playlistTitle", "playlistOccurrence"})
        item.extra.remove(QLatin1String(key));
    return item;
}

bool validResumePlaylistId(const QString &id) {
    return profile::playlistContext(id);
}

std::optional<PlaylistPosition> playlistPosition(const Store &store, const QString &playlistId,
                                                  const QString &collection) {
    if (!validResumePlaylistId(playlistId) || store.setting("incognito", false).toBool()
        || !store.setting("rememberHistory", true).toBool())
        return {};

    constexpr int historyLimit = 500;
    constexpr int pageSize = 64;
    for (int offset = 0; offset < historyLimit; offset += pageSize) {
        const auto limit = qMin(pageSize, historyLimit - offset);
        const auto history = store.items("history", limit, offset);
        for (const auto &item : history) {
            if (item.extra.value("playlistId").toString() != playlistId)
                continue;
            if (!item.isPlayable() || item.kind == Kind::Episode || item.live || item.durationMs <= 0
                || item.id.isEmpty() || restrictedPlaybackOrigin(item)
                || (item.isAudio() && store.setting("musicHistoryRecordingPaused", false).toBool()))
                return {};
            const auto position = store.progress(item);
            if (position <= 0 || position >= item.durationMs - item.durationMs / 10)
                return {};
            PlaylistPosition checkpoint{item.key(), item.title.isEmpty() ? item.id : item.title, position, {}};
            const auto occurrence = item.extra.value("playlistOccurrence");
            if (!occurrence.isUndefined()) {
                checkpoint.occurrence = occurrence.toInt(-1);
                if (checkpoint.occurrence < 0)
                    return {};
            }
            if (profile::editedTimeline(item.extra)) {
                checkpoint.sponsorEditId = item.extra.value("sponsorEditId").toString();
                if (checkpoint.sponsorEditId.isEmpty())
                    return {};
            }
            if (!collection.isEmpty()) {
                const auto members = store.itemsByKeys(collection, {checkpoint.itemKey});
                const auto matches = std::count_if(members.cbegin(), members.cend(), [&](const MediaItem &member) {
                    return checkpoint.matches(member);
                });
                if (matches <= checkpoint.occurrence)
                    return {};
            }
            return checkpoint;
        }
        if (history.size() < limit)
            break;
    }
    return {};
}

}
