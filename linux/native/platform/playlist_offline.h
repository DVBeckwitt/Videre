#pragma once

#include "core/app.h"
#include <QSet>

class QWidget;

namespace videre {

class Downloads;

struct OfflinePlaylist {
    QString id;
    QString title;
    QString format;
    bool enabled = false;
    bool wifiOnly = false;
    int total = 0;
    int available = 0;
    int edited = 0;
    int queued = 0;
};

class PlaylistOffline final : public QObject {
    Q_OBJECT

public:
    PlaylistOffline(App &app, Downloads &downloads);
    QList<OfflinePlaylist> playlists() const;
    bool setEnabled(const QString &profileId, const QString &id, bool enabled,
                    const QString &format = QStringLiteral("original"), bool wifiOnly = false);
    void sync(const QString &profileId, const QString &id);
    bool protects(const QString &key) const;
    void manage(QWidget *parent);

signals:
    void changed();

private:
    struct Pin {
        QString id;
        QString identity;
        QString format;
        QStringList songs;
        bool wifiOnly = false;
        bool operator==(const Pin &) const = default;
    };

    void load();
    void updateMembership();
    void schedule();
    QList<Pin> activePins() const;
    void suspend();
    bool save(const QList<Pin> &pins);
    void reconcile(const QString &requested = {});

    App &app_;
    Downloads &downloads_;
    QString profile_;
    QList<Pin> pins_;
    QSet<QString> protected_;
    quint64 generation_ = 0;
    bool scheduled_ = false;
};

}
