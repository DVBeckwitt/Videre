#include "transport.h"
#include "discovery_policy.h"

#include <QDateTime>
#include <QElapsedTimer>
#include <QNetworkReply>
#include <QTimer>
#include <limits>

namespace videre {
namespace {

constexpr int maxJsonBytes = 8 * 1024 * 1024;
constexpr int maxArtworkBytes = 4 * 1024 * 1024;

bool transient(QNetworkReply::NetworkError error) {
    switch (error) {
    case QNetworkReply::ConnectionRefusedError:
    case QNetworkReply::RemoteHostClosedError:
    case QNetworkReply::HostNotFoundError:
    case QNetworkReply::TimeoutError:
    case QNetworkReply::TemporaryNetworkFailureError:
    case QNetworkReply::NetworkSessionFailedError:
        return true;
    default:
        return false;
    }
}

qint64 retryDelay(const QByteArray &header) {
    bool parsed = false;
    const auto seconds = header.trimmed().toLongLong(&parsed);
    if (parsed && seconds >= 0)
        return qMin<qint64>(seconds, std::numeric_limits<int>::max()) * 1000;
    const auto until = httpDateMs(header);
    if (until >= 0)
        return qMax<qint64>(0, until - QDateTime::currentMSecsSinceEpoch());
    const auto date = QDateTime::fromString(QString::fromLatin1(header), Qt::RFC2822Date);
    return date.isValid() ? qMax<qint64>(0, QDateTime::currentDateTimeUtc().msecsTo(date)) : 0;
}

Response oversizedResponse() {
    Response response;
    response.error = QObject::tr("The instance response is too large.");
    return response;
}

QString statusMessage(int status) {
    switch (status) {
    case 401:
    case 403:
        return QObject::tr("Access denied. Check the account on this instance.");
    case 404:
        return QObject::tr("The requested item was not found on this instance.");
    case 429:
        return QObject::tr("This instance is rate limiting requests. Try again later.");
    default:
        return status ? QObject::tr("The instance returned HTTP %1.").arg(status)
                      : QObject::tr("Could not connect to this instance.");
    }
}

}

struct Transport::Request : QObject {
    struct Subscriber {
        Complete complete;
        QTimer *deadline;
    };

    QPair<QString, QUrl> key;
    QHash<quint64, Subscriber> callbacks;
    QPointer<QNetworkReply> reply;
    QElapsedTimer clock;
    QTimer idle;
    quint64 discoveryEpoch = 0;

    ~Request() {
        if (!reply)
            return;
        if (reply->isRunning())
            reply->abort();
        reply->deleteLater();
    }
};

Transport::Transport(QObject *parent) : QObject(parent) {}
Transport::~Transport() {
    reset();
}

void Transport::reset() {
    cooldowns.clear();
    cancelAll();
}

void Transport::cancelAll() {
    subscribers.clear();
    while (!requests.isEmpty()) {
        auto *request = requests.begin().value();
        finish(request, {});
    }
}

void Transport::cancel(quint64 id) {
    auto *request = subscribers.take(id);
    if (!request)
        return;
    const auto subscriber = request->callbacks.take(id);
    if (request->callbacks.isEmpty())
        return finish(request, {});
    subscriber.deadline->stop();
    subscriber.deadline->deleteLater();
}

void Transport::finish(Request *request, Response response) {
    requests.remove(request->key);
    if (request->reply)
        request->reply->disconnect(this);
    response.elapsedMs = request->clock.elapsed();
    response.discoveryEpoch = request->discoveryEpoch;
    auto callbacks = std::move(request->callbacks);
    const QPointer<Transport> current(this);
    for (auto it = callbacks.cbegin(); it != callbacks.cend(); ++it) {
        if (subscribers.contains(it.key()))
            subscribers[it.key()] = nullptr;
    }
    delete request;
    for (auto it = callbacks.cbegin(); it != callbacks.cend(); ++it) {
        if (!current)
            return;
        if (subscribers.remove(it.key()))
            it.value().complete(it.key(), response);
    }
}

void Transport::get(quint64 id, QNetworkAccessManager &manager, const Instance &instance, const QUrl &url,
                    const Headers &headers, bool authenticated, bool image, int timeout, Complete complete,
                    quint64 discoveryEpoch, int bodyLimit) {
    const auto key = qMakePair(instance.id, url);
    const auto subscribe = [&](Request *request) {
        subscribers.insert(id, request);
        auto *deadline = new QTimer(request);
        deadline->setSingleShot(true);
        deadline->setTimerType(Qt::PreciseTimer);
        request->callbacks.insert(id, {std::move(complete), deadline});
        connect(deadline, &QTimer::timeout, request, [this, request, id] {
            if (subscribers.value(id) != request)
                return;
            auto callback = std::move(request->callbacks[id].complete);
            Response response;
            response.elapsedMs = request->clock.elapsed();
            response.error = tr("The instance took too long to respond.");
            response.retryable = true;
            cancel(id);
            callback(id, response);
        });
        deadline->start(timeout);
    };
    if (auto *pending = requests.value(key)) {
        subscribe(pending);
        return;
    }
    const auto origin = url.adjusted(QUrl::RemovePath | QUrl::RemoveQuery | QUrl::RemoveFragment);
    if (const auto it = cooldowns.constFind(origin); it != cooldowns.cend()) {
        if (!it->hasExpired()) {
            Response response;
            response.error = tr("This instance asked Videre to wait. Try again later.");
            response.cooldown = true;
            complete(id, response);
            return;
        }
        cooldowns.remove(origin);
    }

    QNetworkRequest outgoing(url);
    outgoing.setPriority(image ? QNetworkRequest::LowPriority : QNetworkRequest::HighPriority);
    outgoing.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    outgoing.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
    if (!authenticated) {
        outgoing.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
        outgoing.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    }
    outgoing.setHeader(QNetworkRequest::UserAgentHeader, "Videre/" VIDERE_VERSION);
    outgoing.setRawHeader("Accept", image ? "image/jpeg, image/png, image/webp" : "application/json");
    outgoing.setRawHeader("Accept-Encoding", "identity");
    for (auto it = headers.cbegin(); it != headers.cend(); ++it)
        outgoing.setRawHeader(it.key(), it.value());

    auto *request = new Request;
    request->key = key;
    if (!authenticated && !image && headers.isEmpty())
        request->discoveryEpoch = discoveryEpoch;
    request->clock.start();
    requests.insert(key, request);
    subscribe(request);

    auto *reply = manager.get(outgoing);
    request->reply = reply;
    const auto maximum = image ? maxArtworkBytes : maxJsonBytes;
    const int limit = bodyLimit > 0 ? qMin(bodyLimit, maximum) : maximum;
    reply->setReadBufferSize(limit + 1);
    const auto expired = [this, request] {
        Response response;
        response.error = tr("The instance took too long to respond.");
        response.retryable = true;
        finish(request, response);
    };
    request->idle.setSingleShot(true);
    request->idle.setTimerType(Qt::PreciseTimer);
    connect(&request->idle, &QTimer::timeout, this, expired);
    request->idle.start(idleMs);
    connect(reply, &QObject::destroyed, this, [this, request] {
        Response response;
        response.error = tr("The connection changed.");
        finish(request, response);
    });
    connect(reply, &QNetworkReply::readyRead, this, [this, request, reply, limit] {
        if (reply->bytesAvailable() > limit)
            return finish(request, oversizedResponse());
        request->idle.start();
    });
    connect(reply, &QNetworkReply::metaDataChanged, this, [this, request, reply, limit, origin] {
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const bool wait = reply->hasRawHeader("Retry-After");
        if (wait) {
            const qint64 delay = retryDelay(reply->rawHeader("Retry-After"));
            if (delay > 0) {
                cooldowns.removeIf([](auto it) { return it.value().hasExpired(); });
                const QDeadlineTimer until(delay);
                if (cooldowns.value(origin) < until)
                    cooldowns.insert(origin, until);
            }
        }
        const bool denied = wait || reply->hasRawHeader("WWW-Authenticate") ||
                            reply->hasRawHeader("Proxy-Authenticate") || status == 401 || status == 403 ||
                            status == 407 || status == 429 || status == 451;
        const auto type = reply->rawHeader("Content-Type").toLower();
        const bool html = type.startsWith("text/html") || type.startsWith("application/xhtml+xml");
        if (!denied && status == 200 && !html) {
            if (reply->header(QNetworkRequest::ContentLengthHeader).toLongLong() > limit)
                finish(request, oversizedResponse());
            return;
        }
        if (!status && !denied)
            return;
        Response response;
        response.status = status;
        response.refused = denied || html;
        response.error =
            status == 200 ? tr("The instance requested additional authentication.") : statusMessage(status);
        response.retryable =
            !denied && (status == 408 || status == 500 || status == 502 || status == 503 || status == 504);
        finish(request, std::move(response));
    });
    connect(reply, &QNetworkReply::finished, this, [this, request, reply, limit] {
        Response response;
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        if (status != 200 || reply->error() != QNetworkReply::NoError) {
            response.error = statusMessage(status == 200 ? 0 : status);
            response.retryable = (status == 0 || status == 200) && transient(reply->error());
        } else if (reply->bytesAvailable() > limit) {
            return finish(request, oversizedResponse());
        } else {
            response.body = reply->readAll();
            if (request->discoveryEpoch)
                response.discoveryExpiry = discoveryExpiryMs(*reply, QDateTime::currentMSecsSinceEpoch());
        }
        finish(request, std::move(response));
    });
}

}
