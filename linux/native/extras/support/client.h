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

struct Package;

struct Network {
    std::function<QNetworkAccessManager *(QObject *)> createManager;
    int reportTimeoutMs = 40000;
    int updateTimeoutMs = 10000;
    int downloadTimeoutMs = 120000;
};

enum class Failure { None, Network, Proxy, Timeout, RouteChanged, Invalid };

struct Response {
    Failure failure = Failure::None;
    int httpStatus = 0;
    int retryAfter = 0;
    QJsonDocument json;
    QByteArray archive;
};

class Request final : public QObject {
    Q_OBJECT
public:
    Request(Store &store, const Network &network, QObject *parent);
    void postFeedback(const QByteArray &body);
    void checkUpdates(const QString &installed);
    void download(const Package &package);
    void cancel();
signals:
    void finished(const videre::support::Response &response);
    void progress(qint64 received);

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
    bool downloading = false;
    bool redirected = false;
    bool done = false;
};

}
}
