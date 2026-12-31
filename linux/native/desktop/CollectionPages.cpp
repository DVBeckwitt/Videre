#include "CollectionPages.h"
#include "core/sources.h"

#include <utility>

namespace videre {

CollectionPages::CollectionPages(App &app, QString bucket)
    : app_(app), bucket_(std::move(bucket)) {}

Items CollectionPages::read(int &offset) {
    constexpr int pageSize = 128;
    auto rows = app_.store().items(bucket_, pageSize + 1, offset);
    more_ = rows.size() > pageSize;
    if (more_)
        rows.removeLast();
    offset += rows.size();
    if (bucket_ != "downloads")
        return rows;
    Items available;
    const auto &lookup = PlaybackSources::forApp(app_).download;
    if (lookup) {
        for (const auto &item : std::as_const(rows)) {
            if (auto copy = lookup(item))
                available.append(*copy);
        }
    }
    return available;
}

Items CollectionPages::next() {
    return read(offset_);
}

void CollectionPages::readPages(std::optional<int> minimumRows, Loaded loaded) {
    if (!loaded_) {
        scanOffset_ = offset_;
        QMetaObject::invokeMethod(this, &CollectionPages::advance, Qt::QueuedConnection);
    }
    minimumRows_ = minimumRows;
    loaded_ = std::move(loaded);
}

void CollectionPages::stop() {
    loaded_ = {};
    pending_.clear();
}

void CollectionPages::advance() {
    if (!loaded_)
        return;
    pending_.append(read(scanOffset_));
    if (more_ && (!minimumRows_ || pending_.size() < *minimumRows_)) {
        QMetaObject::invokeMethod(this, &CollectionPages::advance, Qt::QueuedConnection);
        return;
    }
    offset_ = scanOffset_;
    auto loaded = std::exchange(loaded_, {});
    loaded(std::exchange(pending_, {}));
}

}
