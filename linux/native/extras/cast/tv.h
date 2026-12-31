#pragma once

#include "localhttp.h"
#include <QElapsedTimer>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QTimer>

namespace videre::cast {

bool validVideoId(const QString &id);

class TvReceiver final : public LocalServer {
    Q_OBJECT
public:
    explicit TvReceiver(QObject *parent = nullptr);
    bool start(const QHostAddress &local);
    void stop();
    QString code() const { return code_; }
    bool paired() const { return !session_.isEmpty(); }

signals:
    void changed();
    void loadRequested(const QString &id, qint64 positionMs, bool play);
    void pauseRequested(bool paused);

private:
    bool accepts(const QHostAddress &peer) const override;
    void received(QTcpSocket *socket, const LocalRequest &request) override;
    void clear();

    QString code_;
    QTimer expiry_;
    QHostAddress sender_;
    QByteArray session_;
    QElapsedTimer elapsed_;
    QList<qint64> attempts_;
    QElapsedTimer lastCommand_;
};

class TvSender final : public QObject {
    Q_OBJECT
public:
    explicit TvSender(QObject *parent = nullptr);
    void pair(const QString &address, const QString &code);
    void load(const QString &id, qint64 positionMs, bool play);
    void pause(bool paused);
    void disconnectFromTv();
    void reset();
    bool paired() const { return !session_.isEmpty(); }
    bool busy() const { return pending_ != nullptr; }
    QString address() const { return url_.authority(); }

signals:
    void changed();
    void sent(const QString &action);
    void failed(const QString &message);

private:
    void post(const QJsonObject &body);
    QNetworkAccessManager client_;
    QNetworkReply *pending_ = nullptr;
    QUrl url_;
    QByteArray session_;
};

}
