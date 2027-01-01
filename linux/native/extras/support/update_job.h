#pragma once

#include "client.h"

namespace videre::support {

class UpdateJob final : public QObject {
    Q_OBJECT
public:
    UpdateJob(Store &store, const Network &network, QObject *parent);
    void start(const QString &version);

signals:
    void progress(const QString &text);
    void finished(const QString &message);

private:
    void fetch(const Package &package, const QString &version);
    void prepare(const Package &package, const QByteArray &archive, const QString &version);
    Store &store;
    Network network;
};

}
