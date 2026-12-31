#pragma once

#include "core/app.h"
#include <QElapsedTimer>
#include <QHash>
#include <QHostAddress>
#include <QPointer>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTimer>

namespace videre::mixes {

class SharedQueue final : public QObject {
    Q_OBJECT
public:
    explicit SharedQueue(App &app, QObject *parent = nullptr);
    ~SharedQueue() override;
    static bool local(const QHostAddress &address);
    bool start(const QHostAddress &address);
    void stop();
    bool active() const;
    bool canInvite() const;
    QString address() const;
    QString invitation() const;
    QString code() const;
    QList<int> guests() const;
    void revoke(int guest);
signals:
    void changed();

private:
    struct Guest {
        int number = 0;
        qint64 lastQuery = -1;
        QHash<QString, MediaItem> candidates;
        QStringList order;
        struct Request {
            QString candidate;
            int result = 0;
        };
        QHash<QString, Request> requests;
    };
    struct Pending {
        QString guest;
        QString request;
        MediaItem item;
        QList<QPointer<QTcpSocket>> clients;
    };
    App &app;
    QTcpServer server;
    QSet<QTcpSocket *> connections;
    QElapsedTimer elapsed;
    QTimer expiry;
    QString pin;
    QString secret;
    QHash<QString, Guest> participants;
    QList<qint64> joins;
    int nextGuest = 0;
    quint64 searchId = 0;
    quint64 resolveId = 0;
    QPointer<QTcpSocket> searchSocket;
    QString searching;
    QList<Pending> adding;
    void accept();
    void read(QTcpSocket *client, QTimer *timeout);
    void post(QTcpSocket *client, const QByteArray &path, const QString &guest, const QJsonObject &data);
    void completeSearch(quint64 id, const Result &result);
    void startNext();
    void completeAdd(quint64 id, const Source &source);
};

}
