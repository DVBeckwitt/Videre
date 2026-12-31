#pragma once

#include <QJsonDocument>
#include <QObject>
#include <QTimer>
#include <functional>

class QNetworkAccessManager;
class QNetworkReply;

namespace videre {

class Store;

namespace support {

struct Network {
    std::function<QNetworkAccessManager *(QObject *)> createManager;
    int reportTimeoutMs = 40000;
    int updateTimeoutMs = 10000;
};

enum class Failure { None, Network, Proxy, Timeout, RouteChanged, Invalid };

struct Response {
    Failure failure = Failure::None;
    int httpStatus = 0;
    int retryAfter = 0;
    QJsonDocument json;
};

class Request final : public QObject {
    Q_OBJECT
public:
    Request(Store &store, const Network &network, QObject *parent);
    void postFeedback(const QByteArray &body);
    void checkUpdates(const QString &installed);
    void cancel();
signals:
    void finished(const videre::support::Response &response);

private:
    void send(const QUrl &url, const QByteArray &body, int cap, int timeout);
    bool collect();
    void fail(Failure reason);
    void finish(Response response);
    Store &store;
    Network network;
    QTimer deadline;
    QNetworkReply *reply = nullptr;
    QByteArray bytes;
    int limit = 0;
    bool done = false;
};

}
}
