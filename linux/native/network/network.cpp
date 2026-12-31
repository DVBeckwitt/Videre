#include "network.h"
#include "core/modules.h"

#include "accounts.h"
#include "actions.h"
#include "catalog.h"
#include "discovery_cache.h"
#include "streams.h"
#include "transport.h"

#include <QApplication>
#include <QBuffer>
#include <QCache>
#include <QFutureWatcher>
#include <QImageReader>
#include <QJsonArray>
#include <QRegularExpression>
#include <QSharedPointer>
#include <QThread>
#include <QThreadPool>
#include <QTimer>
#include <QUrlQuery>
#include <QWidget>
#include <QtConcurrentRun>
#include <algorithm>

namespace videre {

QUrl sponsorSegmentUrl(const Query &query, const Source &source, const Store &store) {
    static const QRegularExpression videoId(R"(\A[A-Za-z0-9_-]{11}\z)");
    const auto &item = source.item;
    if (query.type != QueryType::SponsorSegments || !source.lease || source.instanceId.isEmpty() ||
        (item.kind != Kind::Video && item.kind != Kind::Song) || !item.isPublic || item.live ||
        item.id != query.id || !videoId.match(query.id).hasMatch() ||
        !store.setting("sponsorBlock", false).toBool() || store.setting("incognito", false).toBool())
        return {};
    const auto categories = catalog::sponsorCategories(query);
    const auto saved = store.setting("sponsorBlockPolicies", QVariantMap{});
    if (categories.isEmpty() || !saved.canConvert<QVariantMap>())
        return {};
    const auto policies = saved.toMap();
    for (const auto &value : categories) {
        const auto category = value.toString();
        const bool selected = category == "sponsor" || category == "music_offtopic";
        const auto policy = policies.value(category, selected ? "skip" : "off").toString();
        if (policy != "prompt" && policy != "skip")
            return {};
    }
    QUrl url("https://sponsor.ajay.app/api/skipSegments");
    QUrlQuery params;
    params.addQueryItem("videoID", query.id);
    params.addQueryItem("categories",
                        QString::fromUtf8(QJsonDocument(categories).toJson(QJsonDocument::Compact)));
    url.setQuery(params);
    return url;
}

namespace {

bool musicQuery(const Query &query) {
    return query.type == QueryType::MusicHome || query.type == QueryType::MusicSearch ||
           query.type == QueryType::Album || query.type == QueryType::Artist ||
           query.options.value("music").toBool();
}

bool publicFeed(const Query &query) {
    return query.type == QueryType::Popular || query.type == QueryType::Trending ||
           query.type == QueryType::MusicHome;
}

bool restrictedOrigin(const MediaItem &item) {
    return item.extra.value("authenticated").toBool() || !item.extra.value("isListed").toBool(true);
}

bool fromPublicListing(const Query &query) {
    return query.type == QueryType::Video && !query.instanceId.isEmpty() && query.text.isEmpty() &&
           query.page == 1 && query.continuation.isEmpty() && query.options.value("knownPublic").toBool() &&
           query.options.value("knownPublicId").toString() == query.id &&
           !query.options.value("authenticated").toBool();
}

QImage decodeThumbnail(const QByteArray &bytes, const QSize &wanted) {
    QBuffer buffer;
    buffer.setData(bytes);
    if (!buffer.open(QIODevice::ReadOnly))
        return {};
    QImageReader reader(&buffer);
    const auto format = reader.format();
    if (format != "jpeg" && format != "png" && format != "webp")
        return {};
    const QSize size = reader.size();
    constexpr int maxPixels = 16 * 1024 * 1024;
    if (size.isEmpty() || qint64(size.width()) * size.height() > maxPixels)
        return {};
    auto target = wanted.isEmpty() ? QSize(320, 320) : wanted.boundedTo({1024, 1024});
    if (size.width() > target.width() || size.height() > target.height())
        reader.setScaledSize(size.scaled(target, Qt::KeepAspectRatio));
    return reader.read();
}

struct Job {
    Query query;
    catalog::Request plan;
    MediaItem item;
    QList<Instance> routes;
    bool resolving = false;
    QSharedPointer<QTimer> awaitingKey;
    bool publicDetails = false;
    quint64 discoveryEpoch = 0;
    bool offlineAllowed = true;
    bool cacheSuperseded = false;
    bool audioOnly = false;
    bool download = false;
    int index = 0;
    QDeadlineTimer budget;
};

struct Artwork {
    quint64 id;
    QUrl url;
    QSize size;
    QString account;
};

using CacheKey = QPair<QString, QPair<QUrl, QSize>>;

struct Decode {
    QFutureWatcher<QImage> *watcher = nullptr;
    QList<quint64> consumers;
};

class Network final : public QObject {
  public:
    Network(App &app, SessionVault &vault, int requestBudgetMs)
        : QObject(&app), app(app), accounts(app.store(), nullptr, vault), requestBudgetMs(requestBudgetMs) {
        imageWorkers.setMaxThreadCount(qMin(2, qMax(1, QThread::idealThreadCount())));
        installAccountActions(app, accounts);
        connect(&app, &App::stateChanged, this, &Network::playbackChanged);
        connect(
            &accounts, &Accounts::accessChanged, this,
            [this] {
                const auto ids = jobs.keys();
                for (const auto id : ids) {
                    const auto it = jobs.find(id);
                    if (it != jobs.end() && it->awaitingKey)
                        request(id, *it);
                }
            },
            Qt::QueuedConnection);
        connect(&accounts, &Accounts::warning, &app, &App::notice);
        connect(&app.store(), &Store::profileAboutToChange, &transport, &Transport::reset);
        connect(&accounts, &Accounts::changed, this, &Network::reset);
        connect(&accounts, &Accounts::discoveryCleared, this, [this] { ++discoveryEpoch; });
        connect(&accounts, &Accounts::sessionChanged, this, [this] { ++discoveryEpoch; });
        connect(&app.store(), &Store::collectionChanged, this, [this](const QString &collection) {
            if (collection != "subscriptions" || !this->app.store().setting("discoveryCache").toBool())
                return;
            ++discoveryEpoch;
            if (!discovery.clearChannels())
                this->app.notice(tr("Could not remove saved channel uploads. Check your profile folder."));
        });
        connect(&accounts, &Accounts::sessionChanged, &app, &App::accountSessionChanged);
        connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "discoveryCache" || key == "incognito")
                ++discoveryEpoch;
            if (key != "sponsorBlock" && key != "sponsorBlockPolicies" && key != "incognito")
                return;
            const auto ids = jobs.keys();
            for (auto id : ids) {
                const auto it = jobs.constFind(id);
                if (it != jobs.cend() && it->query.type == QueryType::SponsorSegments &&
                    segmentUrl(it->query).isEmpty()) {
                    transport.cancel(id);
                    fail(id, tr("Segment lookup cancelled."));
                }
            }
        });
        connect(&app, &App::accountsRequested, this,
                [this] { accounts.edit(QApplication::activeWindow(), &transport); });
        connect(&app, &App::queryRequested, this, [this](quint64 id, const Query &query) {
            Job job;
            job.query = query;
            enqueue(id, std::move(job));
        });
        connect(&app, &App::resolveRequested, this,
                [this](quint64 id, const MediaItem &item, bool audioOnly, bool download) {
                    if (item.kind == Kind::Episode) {
                        if (download || !profileProxy(this->app.store())) {
                            error(id, true, tr("Check your proxy settings before playing an episode."));
                            return;
                        }
                        const auto source = streams.episode(item, &publishers);
                        emit this->app.resolved(id, source);
                        return;
                    }
                    if (item.extra.value("authenticated").toBool() && item.instanceId.isEmpty())
                        return error(id, true, tr("This account item has no original instance."));
                    Job job;
                    job.item = item;
                    if (restrictedOrigin(item))
                        job.item.isPublic = false;
                    job.resolving = true;
                    job.audioOnly = audioOnly;
                    job.download = download;
                    job.query.type = QueryType::Video;
                    job.query.id = item.id;
                    if (item.kind == Kind::Song)
                        job.query.options.insert("music", true);
                    if (!job.item.isPublic)
                        job.query.instanceId = item.instanceId;
                    enqueue(id, std::move(job));
                });
        connect(&app, &App::imageRequested, this, [this](quint64 id, const MediaItem &item, QSize size) {
            artwork.insert(id);
            fetchArtwork({id, item.thumbnail, size, item.instanceId});
        });
        connect(&app, &App::cancelRequested, this, [this](quint64 id) {
            jobs.remove(id);
            artwork.remove(id);
            transport.cancel(id);
        });
        reset();
    }

  private:
    void playbackChanged(const PlayerState &state) {
        if (state.status != PlaybackStatus::Error || !app.source().lease)
            return;
        const std::weak_ptr<void> failed = app.source().lease;
        QMetaObject::invokeMethod(
            this,
            [this, failed] {
                const auto lease = failed.lock();
                if (!lease || lease != app.source().lease || app.state().status != PlaybackStatus::Error)
                    return;
                const auto message = streams.takePlaybackError(app.source());
                if (!message.isEmpty())
                    app.notice(message);
            },
            Qt::QueuedConnection);
    }

    void reset() {
        ++discoveryEpoch;
        transport.cancelAll();
        streams.invalidate();
        for (auto *manager : {&metadata, &media, &images, &publishers}) {
            manager->clearAccessCache();
            manager->setProxy(accounts.proxy());
        }
        performance.clear();
        thumbnails.clear();
        decoding.clear();
        imageWorkers.clear();
        const auto pending = jobs.keys();
        const auto pictures = artwork;
        for (auto id : pending) {
            if (jobs.contains(id))
                fail(id, tr("The playback connection changed."));
        }
        for (auto id : pictures) {
            if (artwork.remove(id))
                emit app.imageReady(id, {});
        }
    }

    bool discoveryRequested(const Query &query) const {
        if (!query.options.value("discoveryCache").toBool() || query.page != 1 ||
            !query.continuation.isEmpty() || !query.text.isEmpty() ||
            query.options.value("authenticated").toBool() ||
            !app.store().setting("discoveryCache").toBool() || app.store().setting("incognito").toBool())
            return false;
        if (publicFeed(query))
            return query.id.isEmpty();
        if (query.type != QueryType::Channel || query.id.isEmpty() || query.instanceId.isEmpty() ||
            query.options.value("tab") != "videos" || query.options.value("sort") != "newest")
            return false;
        MediaItem channel;
        channel.id = query.id;
        channel.kind = Kind::Channel;
        const auto rows = app.store().itemsByKeys("subscriptions", {channel.key()});
        return std::any_of(rows.cbegin(), rows.cend(), [&](const MediaItem &entry) {
            return entry.id == query.id && entry.kind == Kind::Channel && entry.isPublic &&
                   entry.url.isEmpty() && !restrictedOrigin(entry) &&
                   accounts.instance(entry.instanceId).id == query.instanceId;
        });
    }

    bool anonymous(const Instance &instance) const {
        return !accounts.needsProviderKey(instance) && !accounts.restoring(instance.id) &&
               !accounts.authenticatedClient(instance) && accounts.headers(instance).isEmpty();
    }

    bool showSaved(quint64 id, const Job &job, const QString &error = {}) {
        if (job.discoveryEpoch != discoveryEpoch || !job.offlineAllowed)
            return false;
        auto query = job.query;
        query.options.remove("cacheOnly");
        for (const auto &instance : job.routes) {
            if (!anonymous(instance))
                continue;
            auto result = discovery.read(query, instance, job.plan.relative);
            if (result.items.isEmpty())
                continue;
            if (!error.isEmpty()) {
                result.extra.insert("offline", true);
                result.extra.insert("refreshError", error);
            }
            jobs.remove(id);
            emit app.queryFinished(id, result);
            return true;
        }
        return false;
    }

    void enqueue(quint64 id, Job job) {
        if (!job.resolving && discoveryRequested(job.query))
            job.discoveryEpoch = discoveryEpoch;
        job.budget.setRemainingTime(requestBudgetMs, Qt::PreciseTimer);
        jobs.insert(id, std::move(job));
        QTimer::singleShot(0, this, [this, id] {
            auto it = jobs.find(id);
            if (it == jobs.end())
                return;
            auto &job = *it;
            const auto &query = job.query;
            const bool preview = query.options.value("cacheOnly").toBool();
            if (preview && job.discoveryEpoch != discoveryEpoch) {
                jobs.erase(it);
                emit app.queryFinished(id, {});
                return;
            }
            const bool music = musicQuery(query);
            const bool approved = job.resolving ? job.item.isPublic : publicFeed(query);
            if (query.type == QueryType::SponsorSegments)
                return sponsorSegments(id, job);
            job.plan = catalog::request(query, accounts.region(), accounts.language());
            if (!job.plan.error.isEmpty())
                return fail(id, job.plan.error);
            if (!query.instanceId.isEmpty() || job.plan.authenticated) {
                const auto selected = accounts.instance(query.instanceId);
                if (!selected.id.isEmpty())
                    job.routes.append(selected);
                if (!job.resolving && !job.plan.authenticated && fromPublicListing(query)) {
                    auto allowed = accounts.routes(music, true);
                    const auto origin =
                        std::find_if(allowed.begin(), allowed.end(),
                                     [&](const Instance &route) { return route.id == query.instanceId; });
                    if (origin != allowed.end()) {
                        std::rotate(allowed.begin(), origin, origin + 1);
                        job.routes = std::move(allowed);
                        job.publicDetails = true;
                    }
                }
            } else if (job.download) {
                job.routes = accounts.downloadRoutes(approved);
            } else {
                job.routes = accounts.routes(music, approved);
            }
            if (!job.download && job.routes.size() > 2 && accounts.ranked(music)) {
                std::stable_sort(job.routes.begin() + 1, job.routes.end(),
                                 [this, music](const Instance &a, const Instance &b) {
                                     return performance.value({music, a.id}, Transport::idleMs) <
                                            performance.value({music, b.id}, Transport::idleMs);
                                 });
            }
            if (job.resolving) {
                const auto failed = job.item.extra.value("failedInstance").toString();
                const auto previous = job.item.extra.value("failedInstances").toArray();
                job.routes.removeIf([&](const Instance &candidate) {
                    return candidate.id == failed || previous.contains(candidate.id);
                });
            }
            if (preview) {
                if (!showSaved(id, job)) {
                    jobs.remove(id);
                    emit app.queryFinished(id, {});
                }
                return;
            }
            if (job.routes.isEmpty()) {
                fail(id, tr("No available instance. Check your instance and proxy settings."));
                return;
            }
            request(id, job);
        });
    }

    QUrl segmentUrl(const Query &query) const {
        const auto &source = app.source();
        if (accounts.instance(source.instanceId).id.isEmpty())
            return {};
        return sponsorSegmentUrl(query, source, app.store());
    }

    void sponsorSegments(quint64 id, Job &job) {
        const auto url = segmentUrl(job.query);
        if (url.isEmpty())
            return fail(id, tr("Segment lookup is unavailable."));
        job.query.options.insert("durationMs", app.source().item.durationMs);
        transport.get(id, metadata, {}, url, {}, false, false, Transport::idleMs,
                      [this](quint64 token, const Response &response) {
                          const auto job = jobs.take(token);
                          Result result;
                          if (segmentUrl(job.query).isEmpty())
                              result.error = tr("The recording changed.");
                          else if (response.status == 404)
                              result.extra.insert("segments", QJsonArray{});
                          else if (!response.error.isEmpty())
                              result.error = response.error;
                          else
                              result = catalog::parse(job.query, {}, QJsonDocument::fromJson(response.body));
                          emit app.queryFinished(token, result);
                      });
    }

    void request(quint64 id, Job &job) {
        const auto &plan = job.plan;
        const auto &instance = job.routes.at(job.index);
        const auto remaining = job.budget.remainingTime();
        if (remaining <= 0)
            return fail(id, tr("The instance took too long to respond."));
        auto *client = plan.authenticated ? accounts.authenticatedClient(instance) : &metadata;
        const bool missingKey = accounts.needsProviderKey(instance);
        if ((!client || missingKey) && accounts.restoring(instance.id)) {
            if (!job.awaitingKey) {
                job.awaitingKey.reset(new QTimer(this), [](QTimer *timer) {
                    timer->stop();
                    timer->deleteLater();
                });
                job.awaitingKey->setTimerType(Qt::PreciseTimer);
                job.awaitingKey->setSingleShot(true);
                connect(job.awaitingKey.data(), &QTimer::timeout, this, [this, id] {
                    fail(id, tr("Restoring access took too long. Check your desktop keyring and try again."));
                });
                job.awaitingKey->start(int(remaining));
            }
            return;
        }
        job.awaitingKey.reset();
        if (missingKey)
            return fail(id, tr("Enter a NerdVPN API key in Instances and accounts."));
        if (!client)
            return fail(id, tr("Sign in to this instance to view your account."));
        auto url = instance.url;
        url.setPath(url.path() + plan.relative.path());
        url.setQuery(plan.relative.query(QUrl::FullyEncoded), QUrl::StrictMode);
        // A silent primary must leave part of the same startup budget for every approved backup.
        const auto timeout = qMax<qint64>(1, remaining / (job.routes.size() - job.index));
        transport.get(
            id, *client, instance, url, accounts.headers(instance), plan.authenticated, false, int(timeout),
            [this](quint64 token, const Response &response) { received(token, response); },
            job.discoveryEpoch == discoveryEpoch && anonymous(instance) ? discoveryEpoch : 0);
    }

    void discardPage(const Job &job) {
        for (const auto &instance : job.routes)
            discovery.discard(job.query, instance, job.plan.relative);
    }

    void received(quint64 id, const Response &response) {
        auto it = jobs.find(id);
        if (it == jobs.end())
            return;
        auto &job = *it;
        const auto &instance = job.routes.at(job.index);
        const bool canSave = !job.cacheSuperseded && job.discoveryEpoch == discoveryEpoch &&
                             response.discoveryEpoch == discoveryEpoch;
        if (canSave && !response.retryable) {
            for (auto older = jobs.begin(); older != jobs.end(); ++older) {
                if (older.key() < id && older->query.type == job.query.type &&
                    older->query.id == job.query.id)
                    older->cacheSuperseded = true;
            }
        }
        if (!response.error.isEmpty()) {
            if (!response.retryable) {
                job.offlineAllowed = false;
                if (canSave && response.status)
                    discardPage(job);
            }
            if (response.retryable && job.index + 1 == job.routes.size() &&
                showSaved(id, job, response.error))
                return;
            if (response.retryable || (response.cooldown && job.index != 0))
                return advance(id, job, response.error);
            return fail(id, response.error);
        }
        job.offlineAllowed = false;
        if (canSave && !response.discoveryExpiry)
            discardPage(job);
        if (job.budget.hasExpired())
            return fail(id, tr("The instance took too long to respond."));
        const auto data = QJsonDocument::fromJson(response.body);
        if (data.isNull()) {
            if (canSave && response.discoveryExpiry)
                discardPage(job);
            if (response.body.trimmed().startsWith('<'))
                return fail(id, tr("The instance returned a web page instead of catalog data."));
            return advance(id, job, tr("The instance returned invalid data."));
        }
        auto result = catalog::parse(job.query, instance, data);
        const bool restricted = result.extra.value("restricted").toBool();
        if (canSave && response.discoveryExpiry) {
            if (restricted || !result.error.isEmpty() || result.items.isEmpty() ||
                result.extra.value("receivedCount").toInteger(result.items.size()) != result.items.size() ||
                std::any_of(result.items.cbegin(), result.items.cend(),
                            [](const MediaItem &item) { return !item.isPublic || restrictedOrigin(item); }))
                discardPage(job);
            else
                discovery.save(job.query, instance, job.plan.relative, result, response.discoveryExpiry);
        }
        if (!result.error.isEmpty()) {
            if (restricted)
                return fail(id, result.error);
            return advance(id, job, result.error);
        }
        if (!job.resolving) {
            if (job.publicDetails && !restricted && !result.items.isEmpty() &&
                result.items.first().id == job.query.id)
                result.items.first().isPublic = true;
            jobs.erase(it);
            emit app.queryFinished(id, result);
            return;
        }
        if (result.items.isEmpty() || result.items.first().id != job.item.id)
            return fail(id, tr("The instance returned a different recording."));
        auto item = result.items.first();
        if (item.extra.value("isUpcoming").toBool())
            return fail(id, tr("This recording has not started yet."));
        if (job.item.kind == Kind::Song)
            item.kind = Kind::Song;
        if (item.album.isEmpty())
            item.album = job.item.album;
        if (item.thumbnail.isEmpty() && job.item.instanceId == instance.id)
            item.thumbnail = job.item.thumbnail;
        if (restrictedOrigin(job.item)) {
            item.isPublic = false;
            if (job.item.extra.value("authenticated").toBool())
                item.extra.insert("authenticated", true);
            if (!job.item.extra.value("isListed").toBool(true))
                item.extra.insert("isListed", false);
        } else if (!restricted && job.item.isPublic) {
            item.isPublic = true;
        }
        if (item.kind == Kind::Song && !job.download && item.isPublic && !restricted &&
            !restrictedOrigin(item)) {
            static const QRegularExpression playlistId(
                R"(\A(?:local:|PL|UU|LL|FL|RD|OLAK5uy_)[A-Za-z0-9_-]{1,240}\z)");
            const auto playlist = job.item.extra.value("playlistId").toString();
            if (playlistId.match(playlist).hasMatch()) {
                item.extra["playlistId"] = playlist;
                const auto title = job.item.extra.value("playlistTitle");
                if (title.isString())
                    item.extra["playlistTitle"] = title.toString().left(512);
            }
        }
        auto quality = accounts.playbackQuality();
        if (job.download && job.audioOnly)
            quality.downloadAudioKbps = job.item.extra.value("downloadAudioKbps").toInt();
        auto source = streams.resolve(data.object(), item, instance, &media, accounts.headers(instance),
                                      job.audioOnly, job.download, quality);
        if (!source.error.isEmpty()) {
            if (!restricted && source.extra.value("unsupported").toBool())
                return advance(id, job, source.error);
            return fail(id, source.error);
        }
        auto failures = job.item.extra.value("failedInstances").toArray();
        for (int index = 0; index < job.index; ++index)
            failures.append(job.routes.at(index).id);
        source.extra.insert("failedInstances", failures);
        if (!item.isPublic || restricted || job.index + 1 >= job.routes.size())
            source.extra.insert("noRetry", true);
        if (!job.download) {
            QJsonArray related;
            for (qsizetype index = 1; index < result.items.size(); ++index)
                related.append(result.items.at(index).toJson());
            if (!related.isEmpty())
                source.extra.insert("recommendations", related);
        }
        if (!job.download)
            performance.insert({musicQuery(job.query), instance.id}, response.elapsedMs);
        jobs.erase(it);
        emit app.resolved(id, source);
    }

    void advance(quint64 id, Job &job, const QString &message) {
        if (job.resolving && !job.download)
            performance.insert({musicQuery(job.query), job.routes.at(job.index).id}, Transport::deadlineMs);
        if (++job.index >= job.routes.size())
            return fail(id, message);
        request(id, job);
    }

    void fail(quint64 id, const QString &message) {
        const bool resolving = jobs.take(id).resolving;
        error(id, resolving, message);
    }

    void error(quint64 id, bool resolving, const QString &message) {
        if (resolving) {
            Source source;
            source.error = message;
            emit app.resolved(id, source);
        } else {
            Result result;
            result.error = message;
            emit app.queryFinished(id, result);
        }
    }

    void fetchArtwork(const Artwork &picture) {
        const auto instance = accounts.instance(picture.account);
        const auto id = picture.id;
        if (instance.id.isEmpty() || accounts.needsProviderKey(instance) ||
            !catalog::isArtwork(instance, picture.url)) {
            artwork.remove(id);
            emit app.imageReady(id, {});
            return;
        }
        const CacheKey key{instance.id, {picture.url, picture.size}};
        if (const auto *hit = thumbnails.object(key)) {
            const auto image = *hit;
            artwork.remove(id);
            emit app.imageReady(id, image);
            return;
        }
        if (auto found = decoding.find(key); found != decoding.end()) {
            found->consumers.append(id);
            return;
        }
        transport.get(id, images, instance, picture.url, accounts.headers(instance), false, true,
                      Transport::deadlineMs, [this, key](quint64 id, const Response &response) {
                          if (!response.error.isEmpty() || response.body.isEmpty()) {
                              artwork.remove(id);
                              emit app.imageReady(id, {});
                              return;
                          }
                          if (auto found = decoding.find(key); found != decoding.end()) {
                              found->consumers.append(id);
                              return;
                          }
                          auto *watcher = new QFutureWatcher<QImage>(this);
                          decoding.insert(key, {watcher, {id}});
                          connect(watcher, &QFutureWatcher<QImage>::finished, this, [this, watcher, key] {
                              watcher->deleteLater();
                              if (decoding.value(key).watcher != watcher)
                                  return;
                              const auto consumers = decoding.take(key).consumers;
                              const auto image = watcher->result();
                              if (!image.isNull())
                                  thumbnails.insert(key, new QImage(image), image.sizeInBytes());
                              for (auto token : consumers) {
                                  if (artwork.remove(token))
                                      emit app.imageReady(token, image);
                              }
                          });
                          watcher->setFuture(QtConcurrent::run(&imageWorkers, decodeThumbnail, response.body,
                                                               key.second.second));
                      });
    }

    App &app;
    Accounts accounts;
    DiscoveryCache discovery{app.store()};
    quint64 discoveryEpoch = 1;
    const int requestBudgetMs;
    QNetworkAccessManager metadata;
    QNetworkAccessManager media;
    QNetworkAccessManager images;
    QNetworkAccessManager publishers;
    Transport transport;
    Streams streams;
    QHash<quint64, Job> jobs;
    QHash<QPair<bool, QString>, qint64> performance;
    QThreadPool imageWorkers;
    QHash<CacheKey, Decode> decoding;
    QSet<quint64> artwork;
    QCache<CacheKey, QImage> thumbnails{16 * 1024 * 1024};
};

}

void installNetworkWithVault(App &app, SessionVault &vault, int requestBudgetMs) {
    new Network(app, vault, requestBudgetMs);
}

void installNetwork(App &app) {
    installNetworkWithVault(app, desktopSessionVault(), Transport::deadlineMs);
}

}
