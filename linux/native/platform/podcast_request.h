#pragma once

#include <QByteArray>
#include <QNetworkProxy>
#include <QObject>
#include <QUrl>
#include <functional>
#include <optional>

namespace videre {
class Store;
}

namespace videre::podcasts {

std::optional<QNetworkProxy> podcastProxy(const Store &store);

enum class Purpose { Feed, Directory, Transcript };

struct Response {
    QUrl document;
    QByteArray data;
    QString error;
};

void fetch(QObject *context, QNetworkProxy proxy, QUrl url, QByteArray accept,
           std::function<void(Response)> finished, Purpose purpose = Purpose::Feed);

}
