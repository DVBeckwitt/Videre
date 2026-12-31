#pragma once

#include <QNetworkRequest>
#include <QSet>
#include <QTcpServer>
#include <QTcpSocket>
#include <optional>
#include <utility>

namespace videre::cast {

struct Endpoint {
    QHostAddress address;
    quint16 port;

    QUrl url() const;
};

bool localAddress(const QHostAddress &address);
std::optional<Endpoint> parseEndpoint(const QString &text, quint16 defaultPort = 0);
QNetworkRequest singleRequest(const QUrl &url);
QByteArray sessionId();

struct LocalRequest {
    QByteArray method;
    QByteArray path;
    QByteArray authorization;
    QByteArray range;
    QByteArray body;
    bool hasOrigin = false;
};

class LocalServer : public QTcpServer {
public:
    explicit LocalServer(QObject *parent = nullptr);
    void stopListening();

protected:
    virtual bool accepts(const QHostAddress &peer) const = 0;
    virtual void received(QTcpSocket *socket, const LocalRequest &request) = 0;
    static void respond(QTcpSocket *socket, int status, const QByteArray &body = "{}");

private:
    void incomingConnection(qintptr descriptor) override;
    QSet<QTcpSocket *> clients_;
};

}
