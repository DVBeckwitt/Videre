#pragma once

#include "core/app.h"
#include <QHash>
#include <QSet>
#include <QTimer>
#include <optional>

namespace videre {

class FeedNotifications final : public QObject {
    Q_OBJECT

public:
    explicit FeedNotifications(App &app);
    void check();

signals:
    void newUploads(int count);

private:
    void reset();
    void schedule();
    void saveSnapshot();
    void finished(quint64 id, const Result &result);

    App &app_;
    QTimer timer_;
    QHash<QString, QUrl> sessions_;
    QString instance_;
    QString endpoint_;
    std::optional<QSet<QString>> previous_;
    quint64 pending_ = 0;
    quint64 generation_ = 0;
};

class TargetNotifications final : public QObject {
    Q_OBJECT

public:
    explicit TargetNotifications(App &app);
    void check();

signals:
    void newUploads(const videre::MediaItem &target, qint64 count);

private:
    void stop();
    void reload();
    void next();
    void finished(quint64 id, const Result &result);
    void inspect(const MediaItem &target, const Result &result);

    App &app_;
    QTimer timer_;
    QHash<QString, MediaItem> targets_;
    QStringList queue_;
    QVariantMap checkpoints_;
    quint64 pending_ = 0;
    quint64 generation_ = 0;
};

}
