#include "client.h"
#include "models.h"
#include "package.h"
#include "network/proxy.h"

#include <QNetworkAccessManager>
#include <QNetworkReply>

namespace videre::support {

Request::Request(Store &store, const Network &network, QObject *parent)
    : QObject(parent), store(store), network(network) {
    deadline.setSingleShot(true);
    connect(&deadline, &QTimer::timeout, this, [this] { fail(Failure::Timeout); });
    connect(&store, &Store::profileAboutToChange, this, [this] { fail(Failure::RouteChanged); });
    connect(&store, &Store::settingChanged, this, [this](const QString &key) {
        if (key.startsWith("network/proxy"))
            fail(Failure::RouteChanged);
    });
}

void Request::postFeedback(const QByteArray &body) {
    if (body.isEmpty() || body.size() > reportLimit) {
        fail(Failure::Invalid);
        return;
    }
    send(QUrl(QStringLiteral("https://feedback.dvbeckwitt.duckdns.org/v1/reports")), body, 64 * 1024,
         network.reportTimeoutMs);
}

void Request::checkUpdates(const QString &installed) {
    send(releasesEndpoint(installed), {}, 512 * 1024, network.updateTimeoutMs);
}

void Request::download(const Package &package) {
    if (package.url.host() != "github.com" || !package.url.userInfo().isEmpty() || package.url.port(443) != 443 ||
        !package.url.path().startsWith("/DVBeckwitt/Videre/releases/download/") || package.url.hasQuery() ||
        package.url.hasFragment() || package.size <= 0 || package.size > archiveLimit)
        return fail(Failure::Invalid);
    downloading = true;
    send(package.url, {}, package.size, network.downloadTimeoutMs);
}

void Request::send(const QUrl &url, const QByteArray &body, int cap, int timeout) {
    if (done || reply)
        return;
    if (url.scheme() != "https" || !url.isValid()) {
        fail(Failure::Invalid);
        return;
    }
    std::optional<QNetworkProxy> proxy;
    try {
        proxy = profileProxy(store);
    } catch (const std::exception &) {
        fail(Failure::Proxy);
        return;
    }
    if (!proxy) {
        fail(Failure::Proxy);
        return;
    }
    limit = cap;
    auto *manager = network.createManager ? network.createManager(this) : new QNetworkAccessManager(this);
    manager->setProxy(*proxy);
    QNetworkRequest request(url);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CacheLoadControlAttribute, QNetworkRequest::AlwaysNetwork);
    request.setAttribute(QNetworkRequest::CacheSaveControlAttribute, false);
    request.setRawHeader("Accept-Encoding", "identity");
    if (body.isEmpty()) {
        request.setRawHeader("Accept", downloading ? "application/octet-stream" : "application/vnd.github+json");
        request.setRawHeader("User-Agent", "Videre");
        reply = manager->get(request);
    } else {
        request.setRawHeader("Accept", "application/json");
        request.setRawHeader("User-Agent", "Videre-Feedback");
        request.setHeader(QNetworkRequest::ContentTypeHeader, "application/json; charset=utf-8");
        reply = manager->post(request, body);
    }
    reply->setReadBufferSize(limit + 1);
    connect(reply, &QNetworkReply::metaDataChanged, this, [this] {
        if (reply->header(QNetworkRequest::ContentLengthHeader).toLongLong() > limit)
            fail(Failure::Invalid);
    });
    connect(reply, &QNetworkReply::readyRead, this, [this] { collect(); });
    connect(reply, &QNetworkReply::finished, this, [this] {
        if (!collect())
            return;
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        if (!status || (status < 400 && reply->error() != QNetworkReply::NoError)) {
            fail(Failure::Network);
            return;
        }
        if (downloading && (status == 302 || status == 307)) {
            const auto target = reply->attribute(QNetworkRequest::RedirectionTargetAttribute).toUrl();
            if (redirected || target.scheme() != "https" || !target.userInfo().isEmpty() ||
                target.port(443) != 443 || target.hasFragment() ||
                (target.host() != "release-assets.githubusercontent.com" &&
                 target.host() != "objects.githubusercontent.com"))
                return fail(Failure::Invalid);
            redirected = true;
            disconnect(reply, nullptr, this, nullptr);
            reply->deleteLater();
            reply = nullptr;
            bytes.clear();
            return send(target, {}, limit, network.downloadTimeoutMs);
        }
        const int wait = reply->rawHeader("Retry-After").toInt();
        Response response;
        response.httpStatus = status;
        if (wait > 0 && wait <= 86400)
            response.retryAfter = wait;
        if (downloading) {
            if (status != 200 || bytes.size() != limit)
                return fail(Failure::Invalid);
            response.archive = std::move(bytes);
        } else if (status == 200 || status == 201)
            response.json = QJsonDocument::fromJson(bytes);
        finish(response);
    });
    if (!deadline.isActive())
        deadline.start(timeout);
}

bool Request::collect() {
    if (done)
        return false;
    if (reply->bytesAvailable() > 0) {
        bytes.append(reply->read(limit - bytes.size() + 1));
        if (downloading)
            emit progress(bytes.size());
    }
    if (bytes.size() <= limit)
        return true;
    fail(Failure::Invalid);
    return false;
}

void Request::cancel() {
    if (done)
        return;
    done = true;
    deadline.stop();
    if (reply) {
        disconnect(reply, nullptr, this, nullptr);
        if (reply->isRunning())
            reply->abort();
    }
    bytes.clear();
    deleteLater();
}

void Request::fail(Failure reason) {
    Response response;
    response.failure = reason;
    finish(response);
}

void Request::finish(Response response) {
    if (done)
        return;
    cancel();
    emit finished(response);
}

}
