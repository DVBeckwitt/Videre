#pragma once

#include "core/app.h"

#include <functional>

namespace videre {

struct CommunityView {
    bool hidden = false;
    QStringList labels;
};

class CommunityServices final : public QObject {
    Q_OBJECT
public:
    static CommunityServices &forApp(App &app) {
        auto *service = app.findChild<CommunityServices *>(QString(), Qt::FindDirectChildrenOnly);
        return service ? *service : *new CommunityServices(&app);
    }

    std::function<CommunityView(const MediaItem &, bool music)> lookup;

    CommunityView view(const MediaItem &item, bool music = false) const {
        return lookup ? lookup(item, music) : CommunityView{};
    }

signals:
    void changed();
    void settingsRequested();
    void itemSettingsRequested(const videre::MediaItem &item, bool music);

private:
    explicit CommunityServices(App *app) : QObject(app) {}
};

}
