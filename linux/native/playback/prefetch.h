#pragma once

#include "core/app.h"
#include "local_revision.h"

#include <QFutureWatcher>
#include <atomic>
#include <memory>

namespace videre {

class LocalPrefetch final : public QObject {
    Q_OBJECT
public:
    explicit LocalPrefetch(App &app);
    ~LocalPrefetch() override;

signals:
    void requested(const QUrl &url, qint64 bytes);

private:
    void settings();
    void refresh();
    void cancel();
    void next();
    void resolved(quint64 id, const Source &source);

    App &app_;
    QFutureWatcher<qint64> worker_;
    std::shared_ptr<std::atomic_bool> cancelled_;
    QUrl pending_;
    LocalRevision pendingRevision_;
    Items upcoming_;
    QHash<QUrl, LocalRevision> prepared_;
    quint64 request_ = 0;
    int limit_ = 0;
    bool playing_ = false;
    bool reportedFailure_ = false;
};

}
