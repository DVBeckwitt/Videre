#include "network/discovery_policy.h"

#include <QDateTime>
#include <QLocale>
#include <QNetworkReply>
#include <QSet>
#include <algorithm>
#include <limits>

namespace videre {
namespace {

constexpr qint64 maximumLifetimeMs = 24 * 60 * 60 * 1000;

bool anonymous(const QNetworkRequest &request) {
    const auto url = request.url();
    if (!url.isValid() || url.authority().contains('@') || url.path().contains("/api/v1/auth/"))
        return false;
    static const QSet<QByteArray> allowed{"accept", "accept-encoding", "connection", "host", "user-agent"};
    for (const auto &name : request.rawHeaderList())
        if (!allowed.contains(name.toLower()))
            return false;
    return true;
}

bool supportedVary(const QNetworkReply &reply) {
    if (!reply.hasRawHeader("Vary"))
        return true;
    const auto request = reply.request();
    for (const auto &name : reply.rawHeader("Vary").toLower().split(',')) {
        const auto key = name.trimmed();
        if (key == "accept" && request.rawHeader("Accept") == "application/json")
            continue;
        if (key == "accept-encoding" && request.rawHeader("Accept-Encoding") == "identity")
            continue;
        return false;
    }
    return true;
}

qint64 durationMs(const QByteArray &digits) {
    if (digits.isEmpty() ||
        !std::all_of(digits.cbegin(), digits.cend(), [](char c) { return c >= '0' && c <= '9'; }))
        return -1;
    bool ok = false;
    const auto seconds = digits.toLongLong(&ok);
    return ok ? qMin(seconds, maximumLifetimeMs / 1000) * 1000 : -1;
}

qint64 allowedLifetimeMs(const QByteArray &control) {
    qint64 lifetime = maximumLifetimeMs;
    QSet<QByteArray> seen;
    for (const auto &field : control.toLower().split(',')) {
        const auto directive = field.trimmed();
        if (directive == "public" || directive == "immutable" || directive == "no-transform")
            continue;
        const auto separator = directive.indexOf('=');
        if (separator < 1)
            return 0;
        const auto key = directive.left(separator).trimmed();
        if (seen.contains(key))
            return 0;
        seen.insert(key);
        auto value = directive.mid(separator + 1).trimmed();
        if (value.size() >= 2 && value.startsWith('"') && value.endsWith('"'))
            value = value.mid(1, value.size() - 2);
        const auto ms = durationMs(value);
        if (ms < 0)
            return 0;
        if (key == "max-age" || key == "s-maxage")
            lifetime = qMin(lifetime, ms);
        else if (key != "stale-while-revalidate" && key != "stale-if-error")
            return 0;
    }
    return lifetime;
}

}

qint64 httpDateMs(const QByteArray &header) {
    const auto text = QString::fromLatin1(header.trimmed());
    if (!text.endsWith(" GMT"))
        return -1;
    const auto date = QDateTime::fromString(text.chopped(3) + "+0000", Qt::RFC2822Date);
    if (!date.isValid() || QLocale::c().toString(date.toUTC(), "ddd, dd MMM yyyy HH:mm:ss 'GMT'") != text)
        return -1;
    return date.toMSecsSinceEpoch();
}

qint64 discoveryExpiryMs(const QNetworkReply &reply, qint64 nowMs) {
    if (nowMs < 0 || nowMs > std::numeric_limits<qint64>::max() - maximumLifetimeMs ||
        reply.operation() != QNetworkAccessManager::GetOperation || reply.error() != QNetworkReply::NoError ||
        reply.attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt() != 200 ||
        !anonymous(reply.request()) || !supportedVary(reply))
        return 0;
    for (const auto *header : {"Pragma", "Set-Cookie", "Set-Cookie2", "WWW-Authenticate",
                               "Proxy-Authenticate", "Authentication-Info", "Proxy-Authentication-Info",
                               "Retry-After", "Location", "Content-Range", "X-Invidious-Token"})
        if (reply.hasRawHeader(header))
            return 0;
    if (reply.rawHeader("Content-Type").toLower().contains("html"))
        return 0;

    qint64 lifetime = reply.hasRawHeader("Cache-Control")
                          ? allowedLifetimeMs(reply.rawHeader("Cache-Control"))
                          : maximumLifetimeMs;
    const auto date = reply.hasRawHeader("Date") ? httpDateMs(reply.rawHeader("Date")) : nowMs;
    const auto age = reply.hasRawHeader("Age") ? durationMs(reply.rawHeader("Age").trimmed()) : 0;
    if (date < 0 || age < 0)
        return 0;
    if (reply.hasRawHeader("Expires")) {
        const auto expires = httpDateMs(reply.rawHeader("Expires"));
        if (expires <= nowMs || expires <= date)
            return 0;
        lifetime = qMin(lifetime, expires - date);
    }
    const auto residence = qMax(age, nowMs - date);
    return residence < lifetime ? nowMs + (lifetime - residence) : 0;
}

}
