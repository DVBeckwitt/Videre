#pragma once

#include "core/models.h"
#include <QNetworkAccessManager>
#include <functional>

namespace videre {

class AccountClient : public QNetworkAccessManager {
public:
    explicit AccountClient(const Instance &instance, QObject *parent = nullptr);
    QByteArray savedSession() const;
    bool restoreSession(const QByteArray &data);
    void verify(const Headers &headers, std::function<void(bool verified, bool expired)> done);
    static void bound(QNetworkReply *reply);

protected:
    QNetworkReply *createRequest(Operation operation, const QNetworkRequest &request,
                                 QIODevice *data) override;

private:
    class Jar;
    const QString accountId;
    const QUrl base;
    Jar *const jar;
};

}
