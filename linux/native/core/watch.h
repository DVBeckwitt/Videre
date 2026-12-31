#pragma once

#include "core/app.h"

namespace videre {

struct WatchData {
    QString title;
    QImage thumbnail;
    qint64 estimatedLikes = -1;
    qint64 dislikes = -1;
};

class WatchServices final : public QObject {
    Q_OBJECT
public:
    static WatchServices &forApp(App &app) {
        auto *service = app.findChild<WatchServices *>(QString(), Qt::FindDirectChildrenOnly);
        return service ? *service : *new WatchServices(&app);
    }

    using Lookup = std::function<WatchData(const MediaItem &, bool details, bool thumbnails)>;
    Lookup lookup;

    WatchData view(const MediaItem &item, bool details, bool thumbnails) const {
        return lookup ? lookup(item, details, thumbnails) : WatchData{};
    }

signals:
    void changed(const QString &videoId);

private:
    explicit WatchServices(App *app) : QObject(app) {}
};

}
