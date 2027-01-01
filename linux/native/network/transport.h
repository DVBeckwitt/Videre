#pragma once

#include "core/models.h"

#include <QDeadlineTimer>
#include <QJsonDocument>
#include <QNetworkAccessManager>
#include <QPointer>
#include <functional>
#include <optional>

namespace videre {

struct Response {
    QByteArray body;
    QString error;
    qint64 elapsedMs = 0;
    int status = 0;
    bool retryable = false;
    bool cooldown = false;
    bool refused = false;
    quint64 discoveryEpoch = 0;
    qint64 discoveryExpiry = 0;

    const QJsonDocument &json() const {
        if (!document)
            document = QJsonDocument::fromJson(body);
        return *document;
    }

  private:
    mutable std::optional<QJsonDocument> document;
};

class Transport final : public QObject {
  public:
    explicit Transport(QObject *parent = nullptr);
    ~Transport() override;
    using Complete = std::function<void(quint64, const Response &)>;
    static constexpr int deadlineMs = 15000;
    static constexpr int idleMs = 6000;
    void get(quint64 id, QNetworkAccessManager &manager, const Instance &instance, const QUrl &url,
             const Headers &headers, bool authenticated, bool image, int timeout, Complete complete,
             quint64 discoveryEpoch = 0, int bodyLimit = 0);
    void cancel(quint64 id);
    void cancelAll();
    void reset();

  private:
    struct Request;
    void finish(Request *request, Response response);
    QHash<QPair<QString, QUrl>, Request *> requests;
    QHash<quint64, Request *> subscribers;
    QHash<QUrl, QDeadlineTimer> cooldowns;
};

}
