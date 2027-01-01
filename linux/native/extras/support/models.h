#pragma once

#include <QByteArray>
#include <QDateTime>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStringList>
#include <QUrl>
#include <QUuid>
#include <optional>

class QImage;

namespace videre::support {

constexpr int titleLimit = 120;
constexpr int descriptionLimit = 8000;
constexpr int pictureLimit = 2 * 1024 * 1024;
constexpr int pictureSide = 1280;
constexpr int reportLimit = 3 * 1024 * 1024;
constexpr int maxReceipts = 20;

struct Draft {
    QString id = QUuid::createUuid().toString(QUuid::WithoutBraces);
    QString kind = "bug";
    QString title;
    QString description;
    QJsonObject diagnostics;
    QByteArray picture;
    bool attempted = false;

    bool setText(const QString &headline, const QString &body);
    bool ready() const;
    bool empty() const;
    QJsonObject request() const;
};

struct Reports {
    Draft draft;
    QJsonArray receipts;

    static std::optional<Reports> load(const QString &path);
    bool save(const QString &path) const;
    bool confirm(const QJsonObject &response);
};

QByteArray encodePicture(const QImage &image);
QUrl issueUrl(int issue);

struct Release {
    QString version;
    bool newer = false;
    QJsonArray assets;
};

struct Package {
    QString name;
    QUrl url;
    QByteArray sha256;
    int size;
};

struct Update {
    QDateTime checked;
    QString available;
    bool failed = false;

    QVariantMap toMap(const QString &installed) const;
    static Update read(const QVariantMap &value, const QString &installed);
    QUrl link() const;
    qint64 nextCheckMs(const QDateTime &now) const;
};

QStringList noteVersions();
QString linuxAsset();
QString systemAsset();
std::optional<Package> packageFor(const Release &release, const QString &asset);
QUrl releasesEndpoint(const QString &installed);
std::optional<Release> latest(const QJsonDocument &response, const QString &installed);

}
