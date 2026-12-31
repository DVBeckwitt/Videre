#pragma once

#include "core/models.h"
#include <QJsonArray>
#include <QJsonDocument>

namespace videre::catalog {

struct Request {
    QUrl relative;
    bool authenticated = false;
    QString error;
};

Request request(const Query &query, const QString &region, const QString &language);
QJsonArray sponsorCategories(const Query &query);
bool isArtwork(const Instance &instance, const QUrl &url);
Result parse(const Query &query, const Instance &instance, const QJsonDocument &document);

}
