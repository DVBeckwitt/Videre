#pragma once

#include "network/actions.h"
#include <QPointer>

class QMessageBox;
class QWidget;

namespace videre {

bool remoteVideo(const MediaItem &item);
bool accountOriginAllowed(const MediaItem &item, const QString &instanceId);
bool matchesPinnedInstance(const QString &instanceId, const Result &result, const MediaItem &detail);

class AccountHistory final : public QObject {
    Q_OBJECT
public:
    AccountHistory(App &app, QWidget *parent);
    bool handle(const QString &action, const MediaItem &item = {});

signals:
    void changed(const QString &route, const QString &instanceId);

private:
    void reset();
    bool current() const;
    void confirm(AccountOperation operation);
    void receive(quint64 id, const Result &result);

    App &app_;
    QWidget *parent_;
    AccountActions &actions_;
    std::optional<AccountTarget> target_;
    QString server_;
    QString id_;
    QString title_;
    quint64 query_ = 0;
    quint64 generation_ = 0;
    QPointer<QMessageBox> confirmation_;
};

}
