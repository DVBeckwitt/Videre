#pragma once

#include <QRegularExpression>
#include <QUrl>

namespace videre {

inline QUrl publisherUrl(QUrl url) {
    if (!url.isValid() || (url.scheme() != "https" && url.scheme() != "http") || url.authority().contains('@') ||
        url.hasFragment() || url.port() == 0 || url.toEncoded().size() > 4096)
        return {};
    QString host = url.host().toLower();
    while (host.endsWith('.'))
        host.chop(1);
    if (host.isEmpty() || host.contains('%'))
        return {};
    static const QRegularExpression blocked(
        R"((?:^|\.)(?:(?:google|youtube)\.(?:com(?:\.[a-z]{2})?|co\.[a-z]{2}|[a-z]{2})|youtube|youtu\.be|yt\.be|g\.co|(?:feedburner|youtube-nocookie|youtubeeducation|youtubekids|googleapis|googlevideo|ytimg|ggpht|googleusercontent|gstatic)\.com)$)");
    if (blocked.match(host).hasMatch())
        return {};
    url.setHost(host);
    if (url.path().isEmpty())
        url.setPath("/");
    if ((url.scheme() == "https" && url.port() == 443) || (url.scheme() == "http" && url.port() == 80))
        url.setPort(-1);
    return url;
}

}
