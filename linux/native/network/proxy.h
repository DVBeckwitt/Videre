#pragma once

#include "core/publisher.h"
#include "core/store.h"

#include <QHostAddress>
#include <QJsonValue>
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

inline QJsonValue profileProxyChoice(const Store &store) {
    return QJsonValue::fromVariant(store.setting("network/proxyEnabled", false));
}

inline QString profileProxyHost(const Store &store) {
    return QJsonValue::fromVariant(store.setting("network/proxyHost", "127.0.0.1")).toString();
}

inline int profileProxyPort(const Store &store) {
    const auto port = QJsonValue::fromVariant(store.setting("network/proxyPort", 9050)).toInteger();
    return port >= 1 && port <= 65535 ? int(port) : 0;
}

inline std::optional<QNetworkProxy> profileProxy(const Store &store) {
    const auto enabled = profileProxyChoice(store);
    if (!enabled.isBool())
        return std::nullopt;
    if (!enabled.toBool())
        return QNetworkProxy(QNetworkProxy::NoProxy);
    const auto host = profileProxyHost(store);
    const auto port = profileProxyPort(store);
    if (!proxyHostValid(host) || !port)
        return std::nullopt;
    return QNetworkProxy(QNetworkProxy::Socks5Proxy, host, quint16(port));
}

}
