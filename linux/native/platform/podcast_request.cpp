#include "podcast_request.h"
#include "network/proxy.h"
#include "podcast_feed.h"

#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QSet>
#include <QTimer>

namespace videre::podcasts {

std::optional<QNetworkProxy> podcastProxy(const Store &store) {
    const auto proxy = profileProxy(store);
    if (!proxy || proxy->type() == QNetworkProxy::NoProxy)
        return proxy;
    QUrl address;
    address.setScheme("http");
    address.setHost(proxy->hostName());
    if (publisherUrl(address).isEmpty())
        return std::nullopt;
    return proxy;
}

namespace {

class Request final : public QObject {
public:
    Request(QObject *context, const QNetworkProxy &proxy, QUrl url, QByteArray accept,
            std::function<void(Response)> finished, Purpose purpose)
        : QObject(context), purpose_(purpose), accept_(std::move(accept)), finished_(std::move(finished)) {
        manager_.setProxy(proxy);
        QTimer::singleShot(purpose_ == Purpose::Transcript ? 12000 : 30000, this,
                           [this] { fail("The publisher took too long to respond."); });
        QMetaObject::invokeMethod(this, [this, url] { get(url); }, Qt::QueuedConnection);
    }

    ~Request() override {
        for (auto *reply : manager_.findChildren<QNetworkReply *>())
            disconnect(reply, nullptr, this, nullptr);
    }

private:
    void get(const QUrl &target) {
        const auto url = publisherUrl(target);
        if (url.isEmpty() || visited_.contains(url) || visited_.size() > 5 ||
            (url.host().endsWith(".onion") && manager_.proxy().type() != QNetworkProxy::Socks5Proxy)) {
            fail("Publisher address or redirect is blocked or invalid.");
            return;
        }
        visited_.insert(url);
        QNetworkRequest request(url);
        request.setRawHeader("Accept", accept_);
        request.setRawHeader("User-Agent", "Videre-Podcasts");
        request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
        for (const auto key :
             {QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::CookieSaveControlAttribute,
              QNetworkRequest::AuthenticationReuseAttribute})
            request.setAttribute(key, QNetworkRequest::Manual);
        auto *reply = manager_.get(request);
        reply->setReadBufferSize(64 * 1024);
        connect(reply, &QIODevice::readyRead, this, [this, reply] { consume(reply); });
        connect(reply, &QNetworkReply::finished, this, [this, reply] {
            reply->deleteLater();
            if (!finished_)
                return;
            const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
            if (reply->error() != QNetworkReply::NoError) {
                fail("The publisher could not provide this content.");
                return;
            }
            if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
                const auto redirect = reply->attribute(QNetworkRequest::RedirectionTargetAttribute).toUrl();
                const auto next = reply->url().resolved(redirect);
                if (purpose_ == Purpose::Directory || redirect.isEmpty() ||
                    (reply->url().scheme() == "https" && next.scheme() != "https")) {
                    fail("The publisher redirected to an invalid address.");
                    return;
                }
                data_.clear();
                get(next);
                return;
            }
            const auto type = reply->header(QNetworkRequest::ContentTypeHeader)
                                  .toString()
                                  .section(';', 0, 0)
                                  .trimmed()
                                  .toLower();
            if (status != 200 ||
                (purpose_ == Purpose::Transcript && type == "text/html" && accept_ != "text/html")) {
                fail("The publisher could not provide this content.");
                return;
            }
            consume(reply);
            if (finished_)
                finish({reply->url(), std::move(data_), {}});
        });
    }

    void consume(QNetworkReply *reply) {
        if (!finished_)
            return;
        const int limit = purpose_ == Purpose::Directory ? maxOpmlBytes : maxFeedBytes;
        if (reply->header(QNetworkRequest::ContentLengthHeader).toLongLong() > limit ||
            reply->bytesAvailable() > limit - data_.size()) {
            fail("The publisher response exceeds the size limit.");
            return;
        }
        data_.append(reply->readAll());
    }

    void fail(const QString &message) { finish({{}, {}, message}); }

    void finish(Response response) {
        auto callback = std::move(finished_);
        finished_ = {};
        deleteLater();
        if (callback)
            callback(std::move(response));
    }

    QNetworkAccessManager manager_;
    Purpose purpose_;
    QByteArray accept_;
    std::function<void(Response)> finished_;
    QSet<QUrl> visited_;
    QByteArray data_;
};

}

void fetch(QObject *context, QNetworkProxy proxy, QUrl url, QByteArray accept,
           std::function<void(Response)> finished, Purpose purpose) {
    new Request(context, proxy, std::move(url), std::move(accept), std::move(finished), purpose);
}

}
