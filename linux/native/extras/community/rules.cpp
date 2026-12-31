#include "rules.h"

#include <utility>

namespace videre::community {
namespace {

constexpr int maxAliases = 4096;

}

bool Rules::enabled(List source) const {
    return source == List::Aislist ? youtubeBlock != Action::Off || youtubeWarn != Action::Off
                                   : music != Action::Off;
}

void Matcher::setSnapshot(List source, Snapshot snapshot) {
    (source == List::Aislist ? youtubeList : musicList) = std::move(snapshot);
}

void Matcher::clearAliases() {
    idsByHandle.clear();
    handlesById.clear();
    insertionOrder.clear();
    nextOrder = 0;
}

void Matcher::forget(const QString &id) {
    const auto found = handlesById.find(id);
    if (found == handlesById.end())
        return;
    idsByHandle.remove(found->handle);
    insertionOrder.remove(found->order);
    handlesById.erase(found);
}

void Matcher::remember(const QString &id, const QString &handle) {
    const auto previous = idsByHandle.value(handle);
    if (previous == id)
        return;
    forget(id);
    if (!previous.isEmpty())
        forget(previous);
    if (handlesById.size() >= maxAliases) {
        const auto oldest = insertionOrder.first();
        forget(oldest);
    }
    handlesById.insert(id, Alias{handle, nextOrder});
    idsByHandle.insert(handle, id);
    insertionOrder.insert(nextOrder++, id);
}

QList<Match> Matcher::match(const MediaItem &item, bool music) {
    const bool channel = item.kind == Kind::Channel || item.kind == Kind::Artist;
    if (!channel && item.kind != Kind::Video && item.kind != Kind::Song && item.kind != Kind::Album &&
        item.kind != Kind::Playlist)
        return {};
    const bool musicItem = item.kind == Kind::Song || item.kind == Kind::Artist || item.kind == Kind::Album;
    return match(channel ? item.id : item.authorId, item.extra.value("authorUrl").toString(),
                 music || musicItem);
}

QList<Match> Matcher::match(const QString &authorId, const QString &authorUrl, bool music) {
    const bool youtubeEnabled = rules.enabled(List::Aislist);
    const bool musicEnabled = music && rules.enabled(List::Aimusic);
    if (!youtubeEnabled && !musicEnabled)
        return {};

    auto id = normalizeChannelId(authorId);
    auto author = parseAuthorUrl(authorUrl);
    if (id.isEmpty())
        id = author.id;
    auto handle = author.handle;
    if (!id.isEmpty() && !handle.isEmpty())
        remember(id, handle);
    else if (!id.isEmpty())
        handle = handlesById.value(id).handle;
    else if (!handle.isEmpty())
        id = idsByHandle.value(handle);
    else
        return {};

    const auto identity = id.isEmpty() ? '@' + handle : id;
    const auto allowed = [&](const QSet<QString> &exceptions) {
        return !exceptions.isEmpty() &&
               (exceptions.contains(identity) ||
                (!id.isEmpty() && !handle.isEmpty() && exceptions.contains('@' + handle)));
    };
    QList<Match> matches;
    if (youtubeEnabled && !allowed(rules.youtubeExceptions)) {
        const bool block = youtubeList.blockIds.contains(id) || youtubeList.blockHandles.contains(handle);
        const bool warn =
            !block && (youtubeList.warnIds.contains(id) || youtubeList.warnHandles.contains(handle));
        const auto action = block ? rules.youtubeBlock : rules.youtubeWarn;
        if ((block || warn) && action != Action::Off)
            matches.append({List::Aislist, action, warn, identity});
    }
    if (musicEnabled && !id.isEmpty() && musicList.blockIds.contains(id) && !allowed(rules.musicExceptions))
        matches.append({List::Aimusic, rules.music, false, identity});
    return matches;
}

}
