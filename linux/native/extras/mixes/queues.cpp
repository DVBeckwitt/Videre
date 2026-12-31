#include "mixes.h"
#include "core/durable.h"

#include <QUuid>
#include <algorithm>

namespace videre::mixes {
namespace {

bool validId(const QString &id) {
    const auto uuid = QUuid(id);
    return !uuid.isNull() && uuid.toString(QUuid::WithoutBraces) == id;
}

bool available(const SavedQueue &queue, const Store &store) {
    if (queue.profile != store.profileId() || !validId(queue.id) || !validName(queue.name, 512) ||
        queue.items.isEmpty() || queue.items.size() > maxSongs ||
        queue.index < 0 || queue.index >= queue.items.size() || queue.positionMs < 0 ||
        queue.repeat < Repeat::None || queue.repeat > Repeat::One)
        return false;
    return std::all_of(queue.items.cbegin(), queue.items.cend(), [](const MediaItem &item) {
        return item.isPlayable() && !item.id.isEmpty() && !item.extra.value("openedFile").toBool();
    });
}

}

std::optional<SavedQueue> SavedQueue::capture(const App &app, const QString &name) {
    if (!app.canSaveQueue())
        return std::nullopt;
    SavedQueue saved;
    saved.id = QUuid::createUuid().toString(QUuid::WithoutBraces);
    saved.profile = app.store().profileId();
    saved.name = name.trimmed();
    saved.index = qMax(0, app.currentIndex());
    saved.repeat = app.repeat();
    saved.shuffle = app.shuffled();
    if (app.currentIndex() >= 0 && !app.state().item.live)
        saved.positionMs = qMax<qint64>(0, app.state().positionMs);
    saved.items.reserve(app.queue().size());
    for (const auto &item : app.queue())
        saved.items.append(storedPlaybackItem(item));
    if (!available(saved, app.store()))
        return std::nullopt;
    return saved;
}

std::optional<SavedQueue> SavedQueue::read(const Store &store, const QString &id) {
    if (!validId(id))
        return std::nullopt;
    SavedQueue saved;
    saved.items = store.items("namedQueue:" + id, maxSongs + 2);
    if (saved.items.size() < 2)
        return std::nullopt;
    const auto header = saved.items.takeFirst();
    if (header.id != id || header.kind != Kind::Playlist || header.extra.value("version").toInt() != 1 ||
        !header.extra.value("shuffle").isBool() || header.extra.value("count").toInteger(-1) != saved.items.size())
        return std::nullopt;
    saved.id = id;
    saved.profile = store.profileId();
    saved.name = header.title;
    saved.index = header.extra.value("index").toInt(-1);
    saved.repeat = Repeat(header.extra.value("repeat").toInt(-1));
    saved.shuffle = header.extra.value("shuffle").toBool();
    saved.positionMs = header.extra.value("positionMs").toInteger(-1);
    if (!available(saved, store))
        return std::nullopt;
    return saved;
}

bool SavedQueue::save(Store &store) const {
    if (!available(*this, store))
        return false;
    MediaItem header;
    header.id = id;
    header.kind = Kind::Playlist;
    header.title = name;
    header.extra = {{"version", 1}, {"count", items.size()}, {"index", index}, {"positionMs", positionMs},
                    {"repeat", int(repeat)}, {"shuffle", shuffle}};
    Items entries;
    entries.reserve(items.size() + 1);
    entries.append(header);
    for (const auto &item : items)
        entries.append(storedPlaybackItem(item));
    store.replace("namedQueue:" + id, entries);
    return true;
}

bool SavedQueue::resume(App &app) const {
    if (!available(*this, app.store()) || !app.store().count("namedQueue:" + id))
        return false;
    app.setRepeat(repeat);
    app.setShuffle(shuffle);
    app.resumeQueue(items, index, positionMs);
    return true;
}

}
