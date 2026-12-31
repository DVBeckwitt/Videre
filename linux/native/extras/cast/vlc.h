#pragma once

#include "relay.h"
#include <QProcess>
#include <QTimer>

namespace videre::cast {

class VlcSession final : public QObject {
    Q_OBJECT
public:
    explicit VlcSession(QObject *parent);
    ~VlcSession() override;
    static bool available();
    void start(Media media, qint64 positionMs);
    void stop();

signals:
    void started();
    void finished(const QString &error);

private:
    void finish(const QString &error);
    Relay relay_;
    QProcess process_;
    QTimer timeout_;
    bool stopping_ = false;
    bool finished_ = false;
};

}
