#pragma once

#include "document.h"
#include "core/store.h"

namespace videre::sync {

class Ledger {
public:
    explicit Ledger(Store &store);
    bool load(const QString &collection);
    const Document &document() const;
    std::optional<qint64> position(const MediaItem &item);
    bool record(const MediaItem &item, qint64 positionMs, qint64 durationMs, bool completed);
    bool apply(const Document &updated, const QString &operation = {});
    bool choose(const QString &key, const Point &selected, const Alternatives &shown);
    bool resetWatch(const QString &videoId = {});
    QString pendingClear() const;
    std::optional<Document> prepare(const Document &remote, const QString &operation);
    static QString keyFor(const MediaItem &item);

private:
    Store &store;
    QString device;
    QString clearOperation;
    Document points;
    QMap<QString, Point> bases;

    bool advance(const QString &key, Point point, bool resolve);
    bool replace(Document updated, QMap<QString, Point> selections, const QString &operation);
    bool clearVideos(const Document &targets, const QString &operation);
    MediaItem row(const QString &key) const;
};

}
