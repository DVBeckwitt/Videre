#include "network/account_client.h"
#include "network/accounts.h"
#include "network/transport.h"

#include <QDateTime>
#include <QJsonDocument>
#include <QNetworkCookie>
#include <QNetworkCookieJar>
#include <QNetworkReply>
#include <QTimer>
#include <algorithm>
#include <utility>

namespace videre {
namespace {

constexpr qint64 maxLoginBytes = 1024 * 1024;
constexpr qsizetype maxSavedBytes = 16 * 1024;

bool inScope(const QUrl &base, const QUrl &url) {
    return !base.isEmpty() && url.isValid() && url.scheme() == "https" && base.host() == url.host() &&
           base.port(443) == url.port(443) && !url.authority().contains('@') && !url.hasFragment();
}

bool login(const QUrl &base, const QUrl &url) {
    return inScope(base, url) && url.path(QUrl::FullyEncoded) == base.path(QUrl::FullyEncoded) + "/login" &&
           url.query(QUrl::FullyEncoded) == "type=invidious";
}

bool accountApi(const QUrl &base, const QUrl &url) {
    if (!inScope(base, url))
        return false;
    const auto path = url.path(QUrl::FullyEncoded);
    if (!path.startsWith(base.path(QUrl::FullyEncoded) + "/api/v1/auth/") || path.contains('%') ||
        path.contains("//"))
        return false;
    const auto components = path.split('/');
    return !components.contains(".") && !components.contains("..");
}

QUrl verificationUrl(QUrl base) {
    base.setPath(base.path() + "/api/v1/auth/subscriptions");
    base.setQuery("fields=authorId");
    return base;
}

bool firstParty(const QNetworkCookie &cookie, const QUrl &base) {
    if (cookie.name() != "SID")
        return false;
    auto domain = cookie.domain();
    if (domain.startsWith('.'))
        domain.remove(0, 1);
    return cookie.domain().isEmpty() || domain.compare(base.host(), Qt::CaseInsensitive) == 0;
}

bool persistent(const QNetworkCookie &cookie, const QUrl &base) {
    const auto value = cookie.value();
    return firstParty(cookie, base) && cookie.isSecure() && cookie.isHttpOnly() &&
           !cookie.isSessionCookie() && cookie.expirationDate() > QDateTime::currentDateTimeUtc() &&
           !value.isEmpty() && std::all_of(value.cbegin(), value.cend(), [](char c) {
               return c >= '!' && c <= '~' && c != '"' && c != ',' && c != ';' && c != '\\';
           });
}

}

class AccountClient::Jar final : public QNetworkCookieJar {
public:
    Jar(const QUrl &base, QObject *parent) : QNetworkCookieJar(parent), base(base) {}

    QList<QNetworkCookie> cookiesForUrl(const QUrl &url) const override {
        if (!accountApi(base, url))
            return {};
        const auto cookies = QNetworkCookieJar::cookiesForUrl(url);
        if (cookies.size() != 1 || !firstParty(cookies.first(), base) || cookies.first().value().isEmpty())
            return {};
        return cookies;
    }

    bool setCookiesFromUrl(const QList<QNetworkCookie> &cookies, const QUrl &url) override {
        if (!login(base, url) && cookiesForUrl(url).isEmpty())
            return false;
        QList<QNetworkCookie> accepted;
        for (const auto &cookie : cookies)
            if (firstParty(cookie, base))
                accepted.append(cookie);
        return !accepted.isEmpty() && QNetworkCookieJar::setCookiesFromUrl(accepted, url);
    }

    bool restore(const QNetworkCookie &cookie) {
        const auto url = verificationUrl(base);
        if (!allCookies().isEmpty() || !persistent(cookie, base) || cookie.domain().isEmpty() ||
            cookie.path().isEmpty() || !QNetworkCookieJar::setCookiesFromUrl({cookie}, url))
            return false;
        if (!cookiesForUrl(url).isEmpty())
            return true;
        setAllCookies({});
        return false;
    }

private:
    const QUrl base;
};

AccountClient::AccountClient(const Instance &instance, QObject *parent)
    : QNetworkAccessManager(parent), accountId(instance.id),
      base(accountId.trimmed().isEmpty() || instance.url.scheme() != "https"
               ? QUrl{}
               : normalizedInstance(instance.url.toString(QUrl::FullyEncoded))),
      jar(new Jar(base, this)) {
    setCookieJar(jar);
    setRedirectPolicy(QNetworkRequest::ManualRedirectPolicy);
}

QNetworkReply *AccountClient::createRequest(Operation operation, const QNetworkRequest &request,
                                            QIODevice *data) {
    const auto url = request.url();
    if (cookieJar() != jar || (!accountApi(base, url) && !(operation == PostOperation && login(base, url))))
        return QNetworkAccessManager::createRequest(GetOperation, QNetworkRequest(), nullptr);
    auto scoped = request;
    scoped.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    scoped.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
    scoped.setAttribute(QNetworkRequest::CacheLoadControlAttribute, QNetworkRequest::AlwaysNetwork);
    scoped.setAttribute(QNetworkRequest::CacheSaveControlAttribute, false);
    return QNetworkAccessManager::createRequest(operation, scoped, data);
}

QByteArray AccountClient::savedSession() const {
    if (cookieJar() != jar)
        return {};
    const auto cookies = jar->cookiesForUrl(verificationUrl(base));
    if (cookies.isEmpty() || !persistent(cookies.first(), base))
        return {};
    const QJsonObject record{{"version", 1},
                             {"account", accountId},
                             {"url", base.toString(QUrl::FullyEncoded)},
                             {"session", QString::fromLatin1(cookies.first().toRawForm())}};
    const auto data = QJsonDocument(record).toJson(QJsonDocument::Compact);
    return data.size() <= maxSavedBytes ? data : QByteArray{};
}

bool AccountClient::restoreSession(const QByteArray &data) {
    if (cookieJar() != jar || base.isEmpty() || data.isEmpty() || data.size() > maxSavedBytes)
        return false;
    const auto document = QJsonDocument::fromJson(data);
    const auto record = document.object();
    if (record.size() != 4 || record.value("version").toInt() != 1 ||
        record.value("account").toString() != accountId ||
        record.value("url").toString() != base.toString(QUrl::FullyEncoded) ||
        document.toJson(QJsonDocument::Compact) != data)
        return false;
    const auto raw = record.value("session").toString().toLatin1();
    const auto cookies = QNetworkCookie::parseCookies(raw);
    return cookies.size() == 1 && cookies.first().toRawForm() == raw && jar->restore(cookies.first());
}

void AccountClient::bound(QNetworkReply *reply) {
    reply->setReadBufferSize(maxLoginBytes + 1);
    connect(reply, &QNetworkReply::metaDataChanged, reply, [reply] {
        if (reply->header(QNetworkRequest::ContentLengthHeader).toLongLong() > maxLoginBytes)
            reply->abort();
    });
    connect(reply, &QNetworkReply::readyRead, reply, [reply] {
        if (reply->bytesAvailable() > maxLoginBytes)
            reply->abort();
    });
    auto *deadline = new QTimer(reply);
    deadline->setSingleShot(true);
    deadline->setTimerType(Qt::PreciseTimer);
    connect(deadline, &QTimer::timeout, reply, &QNetworkReply::abort);
    connect(reply, &QNetworkReply::finished, deadline, &QTimer::stop);
    deadline->start(Transport::deadlineMs);
}

void AccountClient::verify(const Headers &headers, std::function<void(bool, bool)> done) {
    const auto url = verificationUrl(base);
    if (cookieJar() != jar || jar->cookiesForUrl(url).isEmpty()) {
        QTimer::singleShot(0, this, [done = std::move(done)] { done(false, false); });
        return;
    }
    QNetworkRequest request(url);
    for (auto it = headers.cbegin(); it != headers.cend(); ++it)
        request.setRawHeader(it.key(), it.value());
    auto *reply = get(request);
    bound(reply);
    connect(reply, &QNetworkReply::finished, this, [this, reply, url, done = std::move(done)] {
        reply->deleteLater();
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const bool challenged = reply->hasRawHeader("Retry-After") ||
                                reply->hasRawHeader("WWW-Authenticate") ||
                                reply->hasRawHeader("Proxy-Authenticate") ||
                                reply->rawHeader("Content-Type").toLower().contains("html");
        const bool verified =
            status == 200 && !challenged && reply->url() == url && reply->error() == QNetworkReply::NoError &&
            reply->bytesAvailable() <= maxLoginBytes && cookieJar() == jar &&
            !jar->cookiesForUrl(url).isEmpty() && QJsonDocument::fromJson(reply->readAll()).isArray();
        done(verified, status == 401 || status == 403);
    });
}

}
