#pragma once

#include "core/models.h"
#include <QNetworkAccessManager>
#include <functional>

namespace videre {

class AccountClient : public QNetworkAccessManager {
public:
    explicit AccountClient(const Instance &instance, QObject *parent = nullptr);
    static constexpr int maxTokenBytes = 65536;
    static bool validToken(const QByteArray &token);
    void signInWithToken(const QByteArray &token, const Headers &headers,
                         std::function<void(const QString &error)> done);
    bool hasCredentials(const QUrl &url) const;
    QByteArray providerKey() const { return key; }
    QByteArray savedSession() const;
    bool restoreSession(const QByteArray &data);
    void verify(const Headers &headers, std::function<void(bool verified, bool expired)> done);
    static void bound(QNetworkReply *reply);

protected:
    QNetworkReply *createRequest(Operation operation, const QNetworkRequest &request,
                                 QIODevice *data) override;
    virtual QNetworkReply *sendScopedRequest(Operation operation, const QNetworkRequest &request,
                                             QIODevice *data);

private:
    class Jar;
    const QString accountId;
    const QUrl base;
    Jar *const jar;
    const bool provider;
    QByteArray bearer;
    QByteArray key;
};

}
