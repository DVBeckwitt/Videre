#pragma once

#include "core/models.h"
#include <QObject>

class QWidget;

namespace videre {

class App;

class AccountPlaylists final : public QObject {
    Q_OBJECT
public:
    AccountPlaylists(App &app, QWidget *parent);
    bool handle(const QString &action, const MediaItem &item = {}, const MediaItem &playlist = {});

signals:
    void changed(const QString &instanceId, const QString &playlistId);

private:
    App &app_;
    QWidget *parent_;
};

}
