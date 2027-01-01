#pragma once

#include "core/models.h"

#include <QNetworkAccessManager>
#include <QTcpServer>
#include <QTimer>
#include <memory>

namespace videre {

class BrowserSignIn final : public QObject {
    Q_OBJECT
public:
    explicit BrowserSignIn(QObject *parent = nullptr, std::unique_ptr<QNetworkAccessManager> exchange = {});
    bool start(const Instance &instance);

signals:
    void granted(const QByteArray &token);
    void failed(const QString &message);

private:
    void acceptConnection();
    void readCallback(QTcpSocket *socket);
    void exchangeCode(const QByteArray &code);

    QTcpServer server;
    QTimer deadline;
    QUrl callback;
    QUrl tokenEndpoint;
    QByteArray verifier;
    std::unique_ptr<QNetworkAccessManager> network;
};

}
