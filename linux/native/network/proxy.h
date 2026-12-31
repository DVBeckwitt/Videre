#pragma once

#include "core/publisher.h"
#include "core/store.h"

#include <QHostAddress>
#include <QNetworkProxy>
#include <QRegularExpression>
#include <optional>

namespace videre {

inline QString canonicalHost(QString host) {
    if (host.contains(':'))
        return QHostAddress(host).toString();
    host = QString::fromLatin1(QUrl::toAce(host)).toLower();
    while (host.endsWith('.'))
        host.chop(1);
    return host;
}

inline bool isRestrictedHost(QString host) {
    QUrl url;
    url.setScheme("https");
    url.setHost(canonicalHost(host), QUrl::StrictMode);
    return publisherUrl(url).isEmpty();
}

inline bool proxyHostValid(const QString &host) {
    static const QRegularExpression invalid(R"([^a-zA-Z0-9.:\-])");
    return !host.isEmpty() && !host.contains(invalid) && !isRestrictedHost(host) &&
           !canonicalHost(host).endsWith(".onion");
}

inline std::optional<QNetworkProxy> profileProxy(const Store &store) {
    if (!store.setting("network/proxyEnabled", false).toBool())
        return QNetworkProxy(QNetworkProxy::NoProxy);
    const auto host = store.setting("network/proxyHost", "127.0.0.1").toString();
    const int port = store.setting("network/proxyPort", 9050).toInt();
    if (!proxyHostValid(host) || port < 1 || port > 65535)
        return std::nullopt;
    return QNetworkProxy(QNetworkProxy::Socks5Proxy, host, quint16(port));
}

}
