#pragma once

#include "network/proxy.h"
#include <QJsonArray>

class QWidget;

namespace videre {

class App;
struct Source;

inline constexpr int maxMediaCompanions = 8;

inline QUrl mediaCompanionOrigin(const QString &input) {
    static const QRegularExpression origin(
        R"(\A[Hh][Tt][Tt][Pp][Ss]://([a-zA-Z0-9.-]+)(?::([0-9]{1,5}))?/?\z)");
    static const QRegularExpression dnsName(
        R"(\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?\z)");
    static const QRegularExpression localZone(
        R"((?:^|\.)(?:onion|local|localhost|localdomain|lan|internal|home|home\.arpa)\z)");
    const auto match = origin.match(input.trimmed());
    if (!match.hasMatch())
        return {};
    const auto host = match.captured(1).toLower();
    const auto port = match.capturedStart(2) < 0 ? 443 : match.captured(2).toInt();
    if (port < 1 || port > 65535 || host.size() > 253 || !dnsName.match(host).hasMatch() ||
        localZone.match(host).hasMatch() || isRestrictedHost(host))
        return {};
    QUrl url("https://" + host, QUrl::StrictMode);
    if (!url.isValid() || url.host(QUrl::FullyEncoded) != host)
        return {};
    if (port != 443)
        url.setPort(port);
    return url;
}

inline QUrl companionFrontend(const Instance &instance) {
    const auto &url = instance.url;
    if (instance.id.trimmed().isEmpty() || !url.isValid() || url.scheme() != "https" ||
        url.authority().contains('@') || url.hasQuery() || url.hasFragment())
        return {};
    return mediaCompanionOrigin(url.toString(QUrl::RemovePath | QUrl::FullyEncoded));
}

inline QList<QUrl> approvedCompanions(const Instance &instance) {
    const auto values = instance.options.value("mediaCompanionOrigins").toArray();
    if (values.isEmpty() || values.size() > maxMediaCompanions)
        return {};
    const auto frontend = companionFrontend(instance);
    if (frontend.isEmpty())
        return {};
    QList<QUrl> result;
    for (const auto &entry : values) {
        const auto origin = mediaCompanionOrigin(entry.toString());
        if (!origin.isEmpty() && origin != frontend && !result.contains(origin))
            result.append(origin);
    }
    return result;
}

QList<QUrl> suggestedCompanions(const QUrl &base);
bool editCompanions(Instance &instance, QWidget *parent);
void offerPlaybackHost(App &app, const QUrl &origin, QWidget *parent);
void reportBlockedPlaybackHost(App &app, quint64 id, const Source &blocked);

}
