#pragma once

#include "core/app.h"
#include <QHash>
#include <QPointer>
#include <QSet>

class QDialog;
class QMenu;

namespace videre {

class Catalog;

MediaItem creatorFor(const MediaItem &item);

class Subscriptions final : public QObject {
    Q_OBJECT
public:
    Subscriptions(App &app, Catalog *view);
    ~Subscriptions() override;

    static QList<QPair<QString, QString>> groups(const Store &store);
    static void addNotificationAction(QMenu &menu, App &app, const MediaItem &item);
    void manage();
    void open(const QString &groupId = {});
    void cancel();
    void more();

private:
    void receive(quint64 id, const Result &result);
    void nextBatch();

    App &app_;
    Catalog *view_;
    QPointer<QDialog> editor_;
    QString profile_;
    QString title_;
    qint64 oldestCacheMs_ = 0;
    QString refreshError_;
    QHash<quint64, Query> pending_;
    QHash<QString, MediaItem> restrictedOrigins_;
    QList<Query> remaining_;
    qsizetype eligible_ = 0;
    QHash<QString, QSet<QString>> cursors_;
    QStringList errors_;
    QSet<QString> seen_;
    Items page_;
    bool first_ = true;
    bool missingSource_ = false;
};

}
