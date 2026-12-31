#pragma once

#include "core/store.h"

#include <QNetworkAccessManager>
#include <QTimer>

namespace videre::lyrics {

struct Recording {
    QString title;
    QString artist;
    QString album;
    qint64 durationMs = 0;
};

struct Match {
    Recording recording;
    QString text;
    bool synced = false;
    bool instrumental = false;
};

class Lookup final : public QObject {
    Q_OBJECT
public:
    Lookup(Store &store, QNetworkAccessManager &manager, QObject *parent);
    ~Lookup() override;
    bool available() const;
    bool busy() const;
    void consent(bool allow);
    void search(const Recording &track);
    void cancel();

signals:
    void completed(const QList<Match> &matches, const QString &error);
    void revoked();

private:
    Store &store;
    QNetworkAccessManager &manager;
    QNetworkReply *reply = nullptr;
    QTimer limit;
    QByteArray body;
    qint64 retryAt = 0;
    bool allowed = false;
    void revoke();
    void read();
    void finish(const Recording &track);
    void failed();
};

}
