#include "PlaylistResume.h"
#include "core/store.h"

#include <QRegularExpression>

namespace videre {

bool validResumePlaylistId(const QString &id) {
    static const QRegularExpression pattern(R"(\A(?:local:|PL|UU|LL|FL|RD|OLAK5uy_)[A-Za-z0-9_-]{1,240}\z)");
    return pattern.match(id).hasMatch();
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
                || item.id.isEmpty() || item.extra.value("authenticated").toBool()
                || !item.extra.value("isListed").toBool(true)
                || (item.isAudio() && store.setting("musicHistoryRecordingPaused", false).toBool())
                || (!collection.isEmpty() && !store.contains(collection, item)))
                return {};
            const auto position = store.progress(item);
            if (position <= 0 || position >= item.durationMs - item.durationMs / 10)
                return {};
            return PlaylistPosition{item.key(), item.title.isEmpty() ? item.id : item.title, position};
        }
        if (history.size() < limit)
            break;
    }
    return {};
}

}
