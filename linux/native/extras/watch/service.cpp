#include "service.h"
#include "settings.h"

#include "core/modules.h"
#include "network/proxy.h"
#include <QBuffer>
#include <QCache>
#include <QDateTime>
#include <QDeadlineTimer>
#include <QDialog>
#include <QFutureWatcher>
#include <QImageReader>
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QPointer>
#include <QRegularExpression>
#include <QSet>
#include <QTimer>
#include <QtConcurrentRun>
#include <algorithm>
#include <array>
#include <limits>
#include <utility>

namespace videre::watch {
namespace {

enum Part { Branding, Picture, Ratings };
constexpr int deadlineMs = 3000;
constexpr int cardSlots = 2;
constexpr int totalSlots = 4;
constexpr int artworkBudget = 8 * 1024 * 1024;
constexpr int maxImageBytes = 1024 * 1024;
constexpr int maxMetadataBytes = 128 * 1024;
constexpr int maxImagePixels = 4 * 1024 * 1024;
constexpr int retryMs = 60 * 1000;
constexpr int refreshMs = 30 * 60 * 1000;

struct Flight {
    QString id;
    Part part;
    QByteArray body;
};

struct Brand {
    QString title;
    QString time;
    QDeadlineTimer nextImage;
    QDeadlineTimer expires{retryMs};
};

struct Counts {
    qint64 likes = -1;
    qint64 dislikes = -1;
    QDeadlineTimer expires{retryMs};
};

bool eligible(const MediaItem &item) {
    static const QRegularExpression videoId(R"(\A[A-Za-z0-9_-]{11}\z)");
    const auto listed = item.extra["isListed"];
    return item.kind == Kind::Video && item.isPublic && item.url.isEmpty() &&
           (listed.isUndefined() || listed.toBool()) && !item.extra["authenticated"].toBool() &&
           videoId.match(item.id).hasMatch();
}

Brand branding(const QJsonObject &data) {
    Brand value;
    const auto title = data["titles"].toArray().at(0).toObject();
    const auto text = title["title"].toString().simplified();
    if (!title["original"].toBool() && text.size() <= 512 && !text.contains(QChar::Null))
        value.title = text;
    const auto thumbnail = data["thumbnails"].toArray().at(0).toObject();
    const auto seconds = thumbnail["timestamp"].toDouble(-1);
    if (!thumbnail["original"].toBool() && seconds >= 0 && seconds <= std::numeric_limits<int>::max())
        value.time = QString::number(seconds, 'g', 12);
    if (!value.title.isEmpty() || !value.time.isEmpty())
        value.expires.setRemainingTime(refreshMs);
    return value;
}

Counts ratings(const QJsonObject &data, const QString &id) {
    Counts value;
    if (data.contains("id") && data["id"].toString() != id)
        return value;
    value.likes = std::max<qint64>(-1, data["likes"].toInteger(-1));
    value.dislikes = std::max<qint64>(-1, data["dislikes"].toInteger(-1));
    if (value.likes >= 0 || value.dislikes >= 0)
        value.expires.setRemainingTime(refreshMs);
    return value;
}

QImage decodeImage(QByteArray bytes, const QByteArray &type) {
    const auto format = type.mid(6);
    if (format != "jpeg" && format != "png" && format != "webp")
        return {};
    QBuffer buffer(&bytes);
    buffer.open(QIODevice::ReadOnly);
    QImageReader reader(&buffer, format);
    reader.setAutoDetectImageFormat(false);
    const auto size = reader.size();
    if (size.isEmpty() || qint64(size.width()) * size.height() > maxImagePixels)
        return {};
    constexpr QSize bounds(384, 216);
    if (size.width() > bounds.width() || size.height() > bounds.height()) {
        const auto target = size.scaled(bounds, Qt::KeepAspectRatio);
        if (target.isEmpty())
            return {};
        reader.setScaledSize(target);
    }
    return reader.read().convertToFormat(QImage::Format_ARGB32_Premultiplied);
}

QDeadlineTimer retryAfter(const QByteArray &header) {
    bool valid = false;
    auto seconds = header.trimmed().toLongLong(&valid);
    if (!valid) {
        const auto date = QDateTime::fromString(QString::fromLatin1(header), Qt::RFC2822Date);
        seconds = date.isValid() ? QDateTime::currentDateTimeUtc().secsTo(date) + 1 : retryMs / 1000;
    }
    return QDeadlineTimer(std::clamp<qint64>(seconds, 1, 365 * 86400) * 1000);
}

class Controller final : public QObject {
public:
    Controller(App &app, WatchServices &service, std::unique_ptr<QNetworkAccessManager> manager)
        : QObject(&service), app(app), service(service), manager(std::move(manager)) {
        service.lookup = [this](const MediaItem &item, bool details, bool images) {
            return view(item, details, images);
        };
        auto &store = app.store();
        connect(&store, &Store::profileAboutToChange, this, &Controller::clear);
        connect(&store, &Store::profileChanged, this, &Controller::reset);
        connect(&store, &Store::instancesChanged, this, &Controller::reset);
        connect(&app, &App::accountSessionChanged, this, &Controller::reset);
        connect(&store, &Store::settingChanged, this, [this](const QString &key) {
            if (key == preferenceKey || key == "incognito" || key == "showThumbnails" ||
                key.startsWith("network/proxy"))
                reset();
        });
        connect(&app, &App::windowRequested, this, [this](const QString &action) {
            if (action != "watch-services")
                return;
            if (!settings)
                settings = openSettings(this->app);
            settings->raise();
            settings->activateWindow();
        });
        load();
    }

    ~Controller() override { clear(); }

private:
    App &app;
    WatchServices &service;
    std::unique_ptr<QNetworkAccessManager> manager;
    QPointer<QDialog> settings;
    Preferences options;
    QNetworkProxy proxy;
    QCache<QString, Brand> brands{512};
    QCache<QString, Counts> votes{128};
    QCache<QString, QImage> thumbnails{artworkBudget};
    QHash<QNetworkReply *, Flight> pending;
    QSet<QString> decoding;
    std::array<QDeadlineTimer, 3> cooldown;
    quint64 generation = 0;
    bool deferred = false;

    void clear() {
        ++generation;
        options = {};
        deferred = false;
        brands.clear();
        votes.clear();
        thumbnails.clear();
        decoding.clear();
        cooldown = {};
        const auto replies = pending.keys();
        pending.clear();
        for (auto *reply : replies)
            dispose(reply);
        if (manager)
            manager->clearAccessCache();
    }

    void load() {
        const auto &store = app.store();
        const auto route = profileProxy(store);
        if (!route || store.setting("incognito").toBool())
            return;
        proxy = *route;
        options = preferences(store);
        options.thumbnails &= store.setting("showThumbnails", true).toBool();
        if (options.server.host().endsWith(".onion") && proxy.type() != QNetworkProxy::Socks5Proxy)
            options.estimates = false;
    }

    void reset() {
        clear();
        const auto epoch = generation;
        QMetaObject::invokeMethod(
            this,
            [this, epoch] {
                if (epoch != generation)
                    return;
                load();
                emit service.changed({});
            },
            Qt::QueuedConnection);
    }

    WatchData view(const MediaItem &item, bool details, bool images) {
        WatchData result;
        if ((!options.titles && !(details && options.estimates)) || !eligible(item))
            return result;
        const auto &id = item.id;
        if (options.titles) {
            auto *brand = brands.object(id);
            if (!brand || brand->expires.hasExpired()) {
                start(id, Branding, QUrl("https://sponsor.ajay.app/api/branding?videoID=" + id), details);
            } else {
                result.title = brand->title;
                if (images && options.thumbnails && !brand->time.isEmpty() &&
                    (item.durationMs <= 0 || brand->time.toDouble() * 1000 < item.durationMs)) {
                    if (const auto *art = thumbnails.object(id))
                        result.thumbnail = *art;
                    else if (brand->nextImage.hasExpired() && !decoding.contains(id)) {
                        const auto url = "https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=" + id +
                                         "&time=" + brand->time;
                        if (start(id, Picture, QUrl(url), details))
                            brand->nextImage.setRemainingTime(retryMs);
                    }
                }
            }
        }
        if (details && options.estimates) {
            const auto *counts = votes.object(id);
            if (!counts || counts->expires.hasExpired())
                start(id, Ratings, options.server.resolved(QUrl("votes?videoId=" + id)), true);
            else {
                result.estimatedLikes = counts->likes;
                result.dislikes = counts->dislikes;
            }
        }
        return result;
    }

    bool start(const QString &id, Part part, const QUrl &url, bool details) {
        if (!cooldown[part].hasExpired())
            return false;
        for (const auto &flight : std::as_const(pending))
            if (flight.part == part && flight.id == id)
                return false;
        if (pending.size() + decoding.size() >= (details ? totalSlots : cardSlots)) {
            deferred = true;
            return false;
        }
        if (!manager)
            manager = std::make_unique<QNetworkAccessManager>();
        if (manager->proxy() != proxy)
            manager->setProxy(proxy);
        QNetworkRequest request(url);
        request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
        request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
        request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
        request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
        request.setAttribute(QNetworkRequest::CacheSaveControlAttribute, false);
        request.setRawHeader("Accept",
                             part == Picture ? "image/jpeg,image/png,image/webp" : "application/json");
        request.setRawHeader("User-Agent", "Videre/" VIDERE_VERSION);
        request.setTransferTimeout(deadlineMs);
        auto *reply = manager->get(request);
        pending.insert(reply, Flight{id, part, {}});
        reply->setReadBufferSize(64 * 1024);
        connect(reply, &QNetworkReply::readyRead, this, [this, reply] {
            if (!read(reply))
                complete(reply, false);
        });
        connect(reply, &QNetworkReply::finished, this,
                [this, reply] { complete(reply, reply->error() == QNetworkReply::NoError && read(reply)); });
        auto *timeout = new QTimer(reply);
        timeout->setSingleShot(true);
        connect(timeout, &QTimer::timeout, this, [this, reply] { complete(reply, false); });
        timeout->start(deadlineMs);
        return true;
    }

    bool read(QNetworkReply *reply) {
        auto active = pending.find(reply);
        if (active == pending.end())
            return false;
        const auto limit = active->part == Picture ? maxImageBytes : maxMetadataBytes;
        if (reply->header(QNetworkRequest::ContentLengthHeader).toLongLong() > limit)
            return false;
        const auto count = reply->bytesAvailable();
        if (count > limit - active->body.size())
            return false;
        if (count > 0)
            active->body.append(reply->read(count));
        return true;
    }

    void dispose(QNetworkReply *reply) {
        reply->disconnect(this);
        if (!reply->isFinished())
            reply->abort();
        reply->deleteLater();
    }

    void complete(QNetworkReply *reply, bool valid) {
        if (!pending.contains(reply))
            return;
        auto result = pending.take(reply);
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const auto type = reply->rawHeader("Content-Type").split(';').first().trimmed().toLower();
        if (status == 429 || status == 503)
            cooldown[result.part] = retryAfter(reply->rawHeader("Retry-After"));
        dispose(reply);
        valid &= status == 200;
        const auto &id = result.id;
        if (result.part == Picture) {
            if (valid && type.startsWith("image/") && !result.body.isEmpty()) {
                decode(id, std::move(result.body), type);
                return;
            }
        } else {
            const auto json = valid && type == "application/json"
                                  ? QJsonDocument::fromJson(result.body).object()
                                  : QJsonObject{};
            if (result.part == Branding) {
                thumbnails.remove(id);
                brands.insert(id, new Brand(branding(json)));
            } else {
                votes.insert(id, new Counts(ratings(json, id)));
            }
        }
        notify(id);
    }

    void decode(const QString &id, QByteArray bytes, const QByteArray &type) {
        const auto epoch = generation;
        decoding.insert(id);
        auto *watcher = new QFutureWatcher<QImage>(this);
        connect(watcher, &QFutureWatcher<QImage>::finished, this, [this, watcher, id, epoch] {
            watcher->deleteLater();
            if (epoch != generation)
                return;
            decoding.remove(id);
            const auto image = watcher->result();
            if (!image.isNull() && brands.contains(id))
                thumbnails.insert(id, new QImage(image), image.sizeInBytes());
            notify(id);
        });
        watcher->setFuture(QtConcurrent::run(decodeImage, std::move(bytes), type));
    }

    void notify(const QString &id) { emit service.changed(std::exchange(deferred, false) ? QString{} : id); }
};
}

void attach(App &app, std::unique_ptr<QNetworkAccessManager> manager) {
    auto &service = WatchServices::forApp(app);
    if (!service.lookup)
        new Controller(app, service, std::move(manager));
}
}

namespace videre {
void installWatch(App &app) {
    watch::attach(app, nullptr);
}
}
