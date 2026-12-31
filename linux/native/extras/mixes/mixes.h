#pragma once

#include "core/app.h"
#include "core/music_rule.h"

class QMainWindow;

namespace videre {

void installMixes(App &app, QMainWindow &window);

namespace mixes {

struct SavedQueue {
    QString id;
    QString profile;
    QString name;
    Items items;
    int index = 0;
    qint64 positionMs = 0;
    Repeat repeat = Repeat::None;
    bool shuffle = false;

    static std::optional<SavedQueue> capture(const App &app, const QString &name);
    static std::optional<SavedQueue> read(const Store &store, const QString &id);
    bool save(Store &store) const;
    bool resume(App &app) const;
};

}
}
