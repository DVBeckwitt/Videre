#include "network.h"
#include "core/durable.h"
#include "core/instance_presets.h"
#include "core/modules.h"

#include "accounts.h"
#include "actions.h"
#include "catalog.h"
#include "companions.h"
#include "discovery_cache.h"
#include "download_policy.h"
#include "storyboard.h"
#include "stream_audio.h"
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
#include <utility>

namespace videre {

QUrl sponsorSegmentUrl(const Query &query, const Source &source, const Store &store) {
    static const QRegularExpression videoId(R"(\A[A-Za-z0-9_-]{11}\z)");
    const auto &item = source.item;
    if (query.type != QueryType::SponsorSegments || !source.lease || source.instanceId.isEmpty() ||
        (item.kind != Kind::Video && item.kind != Kind::Song) || !item.isPublic || item.live ||
        item.id != query.id || !videoId.match(query.id).hasMatch() || restrictedPlaybackOrigin(item) ||
        !QJsonValue::fromVariant(store.setting("sponsorBlock")).toBool() ||
        QJsonValue::fromVariant(store.setting("incognito", false)).toBool(true))
        return {};
    const auto categories = catalog::sponsorCategories(query);
    if (categories.isEmpty())
        return {};
    const auto policies = sponsorPolicies(store);
    for (const auto &value : categories)
        if (policies.value(value.toString(), SponsorPolicy::Off) == SponsorPolicy::Off)
            return {};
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

bool fromPublicListing(const Query &query) {
    return query.type == QueryType::Video && !query.instanceId.isEmpty() && query.text.isEmpty() &&
           query.page == 1 && query.continuation.isEmpty() && query.options.value("knownPublic").toBool() &&
           query.options.value("knownPublicId").toString() == query.id &&
           !restrictedPlaybackOrigin(query.options);
}

struct PlaybackStoryboard {
    Storyboard board;
    QUrl pattern;
    std::weak_ptr<void> lease;

    QUrl sheetUrl(int number) const {
        auto url = pattern;
        auto path = url.path();
        path.replace("$M", QString::number(number));
        url.setPath(path);
        return url;
    }
};

QUrl storyboardPattern(const QString &input, const QUrl &base, const QString &videoId) {
    if (input.isEmpty() || input.size() > 8192 || input.contains('\\'))
        return {};
    const QUrl value(input, QUrl::StrictMode);
    if (!value.isValid() || value.authority().contains('@') || value.hasFragment())
        return {};
    auto path = value.path(QUrl::FullyEncoded);
    const auto prefix = base.path();
    if (!value.authority().isEmpty()) {
        const auto scheme = value.scheme().isEmpty() ? base.scheme() : value.scheme();
        const int port = scheme == "https" ? 443 : 80;
        static const QRegularExpression imageHost(R"(\A(i[0-9]?)\.ytimg\.com\z)");
        const auto match = imageHost.match(value.host());
        if (match.hasMatch() && (scheme == "https" || scheme == "http") && value.port(port) == port &&
            path.startsWith("/sb/")) {
            path.insert(4, match.captured(1) + '/');
        } else if (scheme != base.scheme() || value.host() != base.host() ||
                   value.port(port) != base.port(port)) {
            return {};
        }
    } else if (value.scheme().isEmpty()) {
        if (!path.startsWith('/'))
            path.prepend('/');
    } else {
        return {};
    }
    if (!prefix.isEmpty() && path.startsWith(prefix + '/'))
        path.remove(0, prefix.size());
    static const QRegularExpression placeholder(R"(\$M|%24M)", QRegularExpression::CaseInsensitiveOption);
    path.replace(placeholder, "$M");
    static const QRegularExpression route(
        R"(\A/sb/i[0-9]?/([A-Za-z0-9_-]{11})/(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9_$-]+\.(?:jpg|jpeg|webp|png)\z)");
    const auto match = route.match(path);
    if (!match.hasMatch() || match.captured(1) != videoId || path.count('$') != path.count("$M") ||
        path.count('$') > 1)
        return {};
    auto result = base;
    result.setPath(prefix + path);
    result.setQuery(value.query(QUrl::FullyEncoded), QUrl::StrictMode);
    return result;
}

PlaybackStoryboard selectStoryboard(const QJsonArray &levels, const Instance &instance, const Source &source) {
    PlaybackStoryboard selected;
    constexpr int targetWidth = 160;
    for (const auto &entry : levels) {
        const auto data = entry.toObject();
        const auto board = Storyboard::fromJson(data);
        if (!board.count)
            continue;
        const int best = selected.board.width;
        if (best >= targetWidth ? (board.width < targetWidth || board.width >= best) : board.width <= best)
            continue;
        const auto pattern = storyboardPattern(data.value("templateUrl").toString(), instance.url,
                                               source.item.id);
        if (pattern.isEmpty() ||
            (board.sheets > 1 && board.count > board.columns * board.rows && !pattern.path().contains("$M")))
            continue;
        selected = {board, pattern, source.lease};
    }
    return selected;
}

QImage decodeThumbnail(const QByteArray &bytes, const QSize &wanted, const QSize &minimum) {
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
    if (!minimum.isEmpty()) {
        if (size != wanted && size != minimum)
            return {};
        auto image = reader.read();
        if (image.depth() > 32)
            image = std::move(image).convertToFormat(QImage::Format_ARGB32);
        return image;
    }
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
    std::shared_ptr<Source> downloadSource;
    bool publicDetails = false;
    quint64 discoveryEpoch = 0;
    quint64 rankingEpoch = 0;
    quint64 storyboardEpoch = 0;
    quint64 relatedEpoch = 0;
    bool offlineAllowed = true;
    bool cacheSuperseded = false;
    bool audioOnly = false;
    bool download = false;
    int index = 0;
    QDeadlineTimer budget;

    bool wantsEditedAudio() const {
        return download && audioOnly && item.extra.contains("downloadSponsorCategories");
    }
};

struct RelatedLookup {
    quint64 id = 0;
    std::weak_ptr<void> lease;
    QUrl url;
};

QUrl metadataUrl(const Instance &instance, const QUrl &relative) {
    auto url = instance.url;
    url.setPath(url.path() + relative.path());
    url.setQuery(relative.query(QUrl::FullyEncoded), QUrl::StrictMode);
    return url;
}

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
    Network(App &app, SessionVault &vault, int requestBudgetMs, QNetworkAccessManager *sponsorManager)
        : QObject(&app), app(app), accounts(app.store(), nullptr, vault), requestBudgetMs(requestBudgetMs) {
        sponsorClient = sponsorManager ? sponsorManager : &metadata;
        imageWorkers.setMaxThreadCount(qMin(2, qMax(1, QThread::idealThreadCount())));
        installAccountActions(app, accounts);
        connect(&app, &App::stateChanged, this, &Network::playbackChanged);
        connect(&app, &App::stopRequested, this, &Network::cancelRelated);
        connect(&app, &App::stopRequested, this, &Network::resetPreviews);
        connect(&app, &App::accountSessionChanged, this, &Network::resetPreviews);
        connect(&accounts, &Accounts::accessChanged, this, &Network::resetPreviews);
        connect(&accounts, &Accounts::sessionChanged, this, &Network::resetRelated);
        connect(&accounts, &Accounts::accessChanged, this, &Network::resetRelated);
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
        connect(&app.store(), &Store::historyErased, this, [this](const QString &videoId) {
            if (videoId.isEmpty() || videoId == this->app.source().item.id)
                cancelRelated();
        });
        connect(&accounts, &Accounts::changed, this, &Network::reset);
        connect(&accounts, &Accounts::discoveryCleared, this, [this] { ++discoveryEpoch; });
        connect(&accounts, &Accounts::sessionChanged, this, [this] { ++discoveryEpoch; });
        connect(&app.store(), &Store::collectionChanged, this, [this](const QString &collection) {
            if ((collection == "history" || collection == "playbackQueue") && related.id &&
                related.url.isEmpty() && !this->app.canSupplyRelated())
                cancelRelated();
            if (collection != "subscriptions" || !discoveryCacheEnabled(this->app.store()))
                return;
            ++discoveryEpoch;
            if (!discovery.clearChannels())
                this->app.notice(tr("Could not remove saved channel uploads. Check your profile folder."));
        });
        connect(&accounts, &Accounts::sessionChanged, &app, &App::accountSessionChanged);
        connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
            if (key == "incognito" || key == "rememberHistory" || key == "recommendations" ||
                key == "showRelated")
                resetRelated();
            if (key == "incognito")
                resetPreviews();
            else if (key == "showThumbnails")
                clearStoryboard();
            if (key == "discoveryCache" || key == "incognito")
                ++discoveryEpoch;
            if (key != "sponsorBlock" && key != "sponsorBlockPolicies" && key != "incognito" &&
                key != "downloadRemoveSponsors")
                return;
            const auto ids = jobs.keys();
            for (auto id : ids) {
                const auto it = jobs.constFind(id);
                if (it != jobs.cend() && it->query.type == QueryType::SponsorSegments &&
                    segmentUrl(*it).isEmpty()) {
                    transport.cancel(id);
                    fail(id, tr("Segment lookup cancelled."));
                }
            }
        });
        connect(&app, &App::accountsRequested, this,
                [this] { accounts.edit(QApplication::activeWindow(), &transport); });
        connect(&app, &App::windowRequested, this, [this](const QString &action) {
            if (!action.startsWith("add-instance:") || !this->app.store().instances().isEmpty())
                return;
            for (const auto &preset : instancePresets()) {
                if (action == "add-instance:" + preset.key) {
                    accounts.edit(QApplication::activeWindow(), &transport, preset.key);
                    return;
                }
            }
        });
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
                    if (restrictedPlaybackOrigin(item) && item.instanceId.isEmpty())
                        return error(id, true, tr("This private item has no original instance."));
                    Job job;
                    job.item = item;
                    preserveOrigin(job.item, item);
                    job.resolving = true;
                    job.storyboardEpoch = storyboardEpoch;
                    job.audioOnly = audioOnly;
                    job.download = download;
                    if (job.wantsEditedAudio() && !download_policy::eligible(job.item))
                        return error(id, true, tr("SponsorBlock removal requires a public recording."));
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
            if (item.thumbnail.scheme() == "videre-storyboard")
                return fetchSheet(id, item, size);
            fetchArtwork({id, item.thumbnail, size, item.instanceId});
        });
        connect(&app, &App::cancelRequested, this, [this](quint64 id) {
            jobs.remove(id);
            sheets.remove(id);
            artwork.remove(id);
            transport.cancel(id);
        });
        reset();
    }

  private:
    void cancelRelated() {
        if (related.id)
            transport.cancel(related.id);
        related = {};
    }

    void resetRelated() {
        cancelRelated();
        relatedInstances.clear();
        ++relatedEpoch;
    }

    bool relatedEnabled() const {
        const auto &store = app.store();
        return !QJsonValue::fromVariant(store.setting("incognito", false)).toBool(true) &&
               QJsonValue::fromVariant(store.setting("rememberHistory", true)).toBool() &&
               QJsonValue::fromVariant(store.setting("recommendations", true)).toBool() &&
               QJsonValue::fromVariant(store.setting("showRelated", true)).toBool();
    }

    static bool publicRecording(const QJsonObject &data) {
        return data.value("isListed").toBool() && !restrictedPlaybackOrigin(data) &&
               (!data.contains("liveNow") || !data.value("liveNow").toBool(true)) &&
               (!data.contains("isUpcoming") || !data.value("isUpcoming").toBool(true));
    }

    QUrl relatedRetryUrl(const Job &job, const Instance &instance, const QJsonObject &data,
                          const Result &result) {
        if (job.relatedEpoch != relatedEpoch || job.query.type != QueryType::Video || job.download ||
            job.audioOnly || musicQuery(job.query) || result.extra.value("restricted").toBool())
            return {};
        if (!job.publicDetails && (!job.resolving || job.item.kind != Kind::Video || !job.item.isPublic ||
                                   job.item.live || restrictedPlaybackOrigin(job.item)))
            return {};
        if (!publicRecording(data) || !anonymous(instance))
            return {};
        if (relatedInstances.contains(instance.id)) {
            if (job.resolving && !data.contains("recommendedVideos"))
                return metadataUrl(instance, job.plan.relative);
        } else if (result.items.size() > 1 && relatedEnabled() &&
                   std::any_of(result.items.cbegin() + 1, result.items.cend(),
                               [](const MediaItem &entry) { return entry.isPublic; })) {
            relatedInstances.insert(instance.id);
        }
        return {};
    }

    void requestRelated() {
        const auto &source = app.source();
        const auto instance = accounts.instance(source.instanceId);
        if (!app.canSupplyRelated() || !relatedEnabled() || instance.id != source.instanceId ||
            !anonymous(instance) || !relatedInstances.remove(instance.id))
            return cancelRelated();
        Query query;
        query.type = QueryType::Video;
        query.id = source.item.id;
        auto url = std::exchange(related.url, QUrl{});
        QUrlQuery params(url);
        params.addQueryItem("fields", "videoId,title,isListed,isPublic,isPrivate,private,isUnlisted,"
                                      "membersOnly,isMembersOnly,paid,premium,privacy,visibility,"
                                      "authenticated,liveNow,isUpcoming,error,errorCode,recommendedVideos");
        url.setQuery(params);
        transport.get(related.id, metadata, instance, url, {}, false, false, Transport::idleMs,
                      [this, query, instance](quint64 id, const Response &response) {
                          if (related.id != id)
                              return;
                          const auto lease = related.lease.lock();
                          related = {};
                          if (!response.error.isEmpty() || !lease || lease != app.source().lease ||
                              !app.canSupplyRelated() || !anonymous(instance))
                              return;
                          const auto &data = response.json();
                          if (!publicRecording(data.object()))
                              return;
                          auto result = catalog::parse(query, instance, data);
                          if (!result.error.isEmpty() || result.items.size() < 2 ||
                              result.extra.value("restricted").toBool())
                              return;
                          result.items.removeFirst();
                          const auto source = app.source();
                          app.supplyRelated(source, result.items);
                      });
    }

    void updateRelated(PlaybackStatus status) {
        if (!related.id)
            return;
        if (status == PlaybackStatus::Error || status == PlaybackStatus::Stopped ||
            !app.source().lease || related.lease.lock() != app.source().lease)
            return cancelRelated();
        if (status == PlaybackStatus::Playing && !related.url.isEmpty())
            requestRelated();
    }

    void playbackChanged(const PlayerState &state) {
        if (!storyboard.pattern.isEmpty() &&
            (state.status == PlaybackStatus::Stopped || state.status == PlaybackStatus::Error ||
             !app.source().lease || storyboard.lease.lock() != app.source().lease))
            clearStoryboard();
        updateRelated(state.status);
        if (state.status != PlaybackStatus::Error || !app.source().lease)
            return;
        const std::weak_ptr<void> failed = app.source().lease;
        QMetaObject::invokeMethod(
            this,
            [this, failed] {
                const auto lease = failed.lock();
                if (!lease || lease != app.source().lease || app.state().status != PlaybackStatus::Error)
                    return;
                QUrl requestedHost;
                const auto message = streams.takePlaybackError(app.source(), &requestedHost);
                if (!requestedHost.isEmpty() && qobject_cast<QApplication *>(QCoreApplication::instance()))
                    offerPlaybackHost(app, requestedHost, QApplication::activeWindow());
                else if (!message.isEmpty())
                    app.notice(message);
            },
            Qt::QueuedConnection);
    }

    void reset() {
        resetPreviews();
        resetRelated();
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
            restrictedPlaybackOrigin(query.options) || !discoveryCacheEnabled(app.store()) ||
            app.store().setting("incognito").toBool())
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
                   entry.url.isEmpty() && !restrictedPlaybackOrigin(entry) &&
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
        job.relatedEpoch = relatedEpoch;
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
            if (query.instanceId.isEmpty() && restrictedPlaybackOrigin(query.options) &&
                !(job.plan.authenticated && query.id.isEmpty()))
                return fail(id, tr("This private item has no original instance."));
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
                if (!job.resolving && !preview && (publicFeed(query) || job.publicDetails) &&
                    !app.store().setting("incognito", false).toBool())
                    job.rankingEpoch = discoveryEpoch;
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

    QUrl segmentUrl(const Job &job) const {
        const auto &source = job.downloadSource ? *job.downloadSource : app.source();
        if (!sponsorClient || accounts.instance(source.instanceId).id.isEmpty())
            return {};
        if (job.downloadSource) {
            const auto &item = job.item;
            if (!job.download || !job.audioOnly || !download_policy::eligible(item) ||
                !download_policy::eligible(source.item) || source.item.durationMs <= 0 ||
                source.instanceId != source.item.instanceId || source.item.id != item.id ||
                (!item.extra.value("downloadSponsorExplicit").toBool() &&
                 !QJsonValue::fromVariant(app.store().setting("downloadRemoveSponsors")).toBool()))
                return {};
            const auto requested = job.query.options.value("categories").toArray();
            const auto selected = download_policy::skipCategories(app.store());
            if (selected.isEmpty() || requested.size() != selected.size() ||
                !std::all_of(selected.cbegin(), selected.cend(),
                             [&](const QJsonValue &category) { return requested.contains(category); }))
                return {};
        }
        return sponsorSegmentUrl(job.query, source, app.store());
    }

    void sponsorSegments(quint64 id, Job &job) {
        const auto url = segmentUrl(job);
        if (url.isEmpty())
            return fail(id,
                        tr("Segment lookup is unavailable. Check the recording and SponsorBlock settings."));
        const auto remaining = job.budget.remainingTime();
        if (remaining <= 0)
            return fail(id, tr("The segment request timed out."));
        const auto &source = job.downloadSource ? *job.downloadSource : app.source();
        job.query.options.insert("durationMs", source.item.durationMs);
        transport.get(
            id, *sponsorClient, {}, url, {}, false, false, int(qMin<qint64>(remaining, Transport::idleMs)),
            [this](quint64 token, const Response &response) {
                auto job = jobs.take(token);
                Result result;
                if (segmentUrl(job).isEmpty())
                    result.error = tr("The recording or SponsorBlock settings changed.");
                else if (response.status == 404 && !response.refused)
                    result.extra.insert("segments", QJsonArray{});
                else if (!response.error.isEmpty())
                    result.error = response.error;
                else
                    result = catalog::parse(job.query, {}, response.json());
                if (!job.downloadSource) {
                    emit app.queryFinished(token, result);
                    return;
                }
                if (!result.error.isEmpty())
                    return error(token, true, result.error);
                job.downloadSource->extra.insert("downloadSponsorSegments", result.extra.value("segments"));
                emit app.resolved(token, *job.downloadSource);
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
            return fail(id, tr("Sign in with a token or enter a NerdVPN API key in Instances and accounts."), instance.id);
        if (!client)
            return fail(id, tr("Sign in to this instance to view your account."));
        // Keep playback metadata and media in one connection pool, separate from catalog traffic.
        if (job.resolving && !job.download && !plan.authenticated && job.item.isPublic && anonymous(instance))
            client = &media;
        const auto url = metadataUrl(instance, plan.relative);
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
        const auto &data = response.json();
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
                std::any_of(result.items.cbegin(), result.items.cend(), [](const MediaItem &item) {
                    return !item.isPublic || restrictedPlaybackOrigin(item);
                }))
                discardPage(job);
            else
                discovery.save(job.query, instance, job.plan.relative, result, response.discoveryExpiry);
        }
        if (!result.error.isEmpty()) {
            if (restricted)
                return fail(id, result.error);
            return advance(id, job, result.error);
        }
        const auto retryUrl = relatedRetryUrl(job, instance, data.object(), result);
        if (!job.resolving) {
            if (!result.items.isEmpty() && result.items.first().id == job.query.id) {
                if (job.publicDetails && !restricted)
                    result.items.first().isPublic = true;
                preserveOrigin(result.items.first(), job.query.options);
            }
            if (!restricted && !result.items.isEmpty() && result.items.first().isPublic)
                recordPerformance(job, response.elapsedMs);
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
        if (!restricted && job.item.isPublic)
            item.isPublic = true;
        preserveOrigin(item, job.item);
        if (item.kind == Kind::Song && !job.download && item.isPublic && !restricted &&
            !restrictedPlaybackOrigin(item)) {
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
        const bool observeAudio = !job.download && !job.audioOnly && !restricted &&
                                  job.storyboardEpoch == storyboardEpoch && download_policy::eligible(job.item) &&
                                  publicRecording(data.object()) &&
                                  !QJsonValue::fromVariant(app.store().setting("incognito", false)).toBool(true) &&
                                  anonymous(instance);
        streams.setAudioObserver(observeAudio ? audioObserver : nullptr);
        auto source = streams.resolve(data.object(), item, instance, &media, accounts.headers(instance),
                                      job.audioOnly, job.download, quality);
        if (!source.error.isEmpty()) {
            if (!job.download && job.item.isPublic && !restricted && anonymous(instance) &&
                source.extra.contains("requestedPlaybackHost")) {
                QMetaObject::invokeMethod(this, [this, id, source = std::move(source)] {
                    if (!jobs.remove(id))
                        return;
                    const auto current = accounts.instance(source.instanceId);
                    if (current.id.isEmpty() || !anonymous(current))
                        return error(id, true, source.error);
                    reportBlockedPlaybackHost(app, id, source);
                }, Qt::QueuedConnection);
                return;
            }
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
        if (job.wantsEditedAudio()) {
            const auto metadata = data.object();
            for (const auto *flag : {"liveNow", "isUpcoming"})
                if (metadata.contains(flag) && metadata.value(flag).toBool(true))
                    return fail(id, tr("Could not verify the recording for SponsorBlock removal."));
            job.downloadSource = std::make_shared<Source>(std::move(source));
            job.query.type = QueryType::SponsorSegments;
            job.query.options = {{"categories", job.item.extra.value("downloadSponsorCategories")},
                                 {"requireValidSegments", true}};
            return sponsorSegments(id, job);
        }
        recordPerformance(job, response.elapsedMs);
        const auto epoch = job.relatedEpoch;
        const auto previewEpoch = job.storyboardEpoch;
        PlaybackStoryboard preview;
        if (!job.download && !job.audioOnly && !restricted && previewEpoch == storyboardEpoch &&
            data.object().contains("storyboards") && job.item.kind == Kind::Video &&
            download_policy::eligible(job.item) && publicRecording(data.object()) &&
            anonymous(instance) && thumbnailsEnabled()) {
            preview = selectStoryboard(data.object().value("storyboards").toArray(), instance, source);
            if (preview.board.count)
                source.extra.insert("storyboard", preview.board.toJson());
        }
        jobs.erase(it);
        const QPointer<Network> current(this);
        emit app.resolved(id, source);
        if (current && preview.board.count && previewEpoch == storyboardEpoch && source.lease &&
            source.lease == app.source().lease)
            storyboard = std::move(preview);
        if (current && !retryUrl.isEmpty() && epoch == relatedEpoch && source.lease &&
            source.lease == app.source().lease) {
            related = {id, source.lease, retryUrl};
            updateRelated(app.state().status);
        }
    }

    void recordPerformance(const Job &job, qint64 elapsedMs) {
        if (job.download)
            return;
        const bool music = musicQuery(job.query);
        const auto &instance = job.routes.at(job.index);
        if (!job.resolving && (job.index == 0 || job.rankingEpoch != discoveryEpoch || !anonymous(instance)))
            return;
        performance.insert({music, instance.id}, elapsedMs);
    }

    void advance(quint64 id, Job &job, const QString &message) {
        recordPerformance(job, Transport::deadlineMs);
        if (++job.index >= job.routes.size())
            return fail(id, message);
        request(id, job);
    }

    void fail(quint64 id, QString message, QString requiredAccount = {}) {
        const bool resolving = jobs.take(id).resolving;
        error(id, resolving, message, requiredAccount);
    }

    void error(quint64 id, bool resolving, const QString &message, const QString &requiredAccount = {}) {
        if (resolving) {
            Source source;
            source.error = message;
            emit app.resolved(id, source);
        } else {
            Result result;
            result.error = message;
            if (!requiredAccount.isEmpty())
                result.extra["requiresSignIn"] = requiredAccount;
            emit app.queryFinished(id, result);
        }
    }

    bool thumbnailsEnabled() const {
        return QJsonValue::fromVariant(app.store().setting("showThumbnails", true)).toBool() &&
               !QJsonValue::fromVariant(app.store().setting("incognito", false)).toBool(true);
    }

    void resetPreviews() {
        audioObserver->reset();
        clearStoryboard();
    }

    void clearStoryboard() {
        ++storyboardEpoch;
        if (storyboard.pattern.isEmpty())
            return;
        storyboard = {};
        const auto pending = std::exchange(sheets, {});
        decoding.removeIf([](auto it) { return it.key().second.first.scheme() == "videre-storyboard"; });
        for (auto id : pending) {
            transport.cancel(id);
            if (artwork.remove(id))
                emit app.imageReady(id, {});
        }
    }

    void fetchSheet(quint64 id, const MediaItem &item, const QSize &size) {
        const auto &source = app.source();
        const auto &board = storyboard.board;
        const auto instance = accounts.instance(item.instanceId);
        bool ok = false;
        const int page = item.thumbnail.path().mid(1).toInt(&ok);
        if (!ok || page < 0 || !board.count || page >= board.sheets ||
            page > (board.count - 1) / (board.columns * board.rows) ||
            item.thumbnail != Storyboard::sheetRequest(page) || size != board.sheetSize() ||
            item.kind != Kind::Video || !download_policy::eligible(item) || item.id != source.item.id ||
            item.instanceId.isEmpty() || instance.id != source.instanceId || item.instanceId != instance.id ||
            !source.lease || storyboard.lease.lock() != source.lease || !anonymous(instance) ||
            !thumbnailsEnabled()) {
            artwork.remove(id);
            emit app.imageReady(id, {});
            return;
        }
        const int remaining = board.count - page * board.columns * board.rows;
        const int usedRows = std::min(board.rows, 1 + (remaining - 1) / board.columns);
        sheets.insert(id);
        requestImage({id, item.thumbnail, size, instance.id}, instance, storyboard.sheetUrl(page),
                     {size.width(), usedRows * board.height});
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
        requestImage(picture, instance, picture.url, {});
    }

    void requestImage(const Artwork &picture, const Instance &instance, const QUrl &url, QSize minimum) {
        const auto id = picture.id;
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
        const auto headers = minimum.isEmpty() ? accounts.headers(instance) : Headers{};
        transport.get(id, images, instance, url, headers, false, true,
                      Transport::deadlineMs, [this, key, minimum](quint64 id, const Response &response) {
                          if (!response.error.isEmpty() || response.body.isEmpty()) {
                              sheets.remove(id);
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
                          connect(watcher, &QFutureWatcher<QImage>::finished, this, [this, watcher, key, minimum] {
                              watcher->deleteLater();
                              if (decoding.value(key).watcher != watcher)
                                  return;
                              const auto consumers = decoding.take(key).consumers;
                              const auto image = watcher->result();
                              if (minimum.isEmpty() && !image.isNull())
                                  thumbnails.insert(key, new QImage(image), image.sizeInBytes());
                              for (auto token : consumers) {
                                  sheets.remove(token);
                                  if (artwork.remove(token))
                                      emit app.imageReady(token, image);
                              }
                          });
                          watcher->setFuture(QtConcurrent::run(&imageWorkers, decodeThumbnail, response.body,
                                                               key.second.second, minimum));
                      });
    }

    App &app;
    StreamAudio *audioObserver = new StreamAudio(&app);
    Accounts accounts;
    DiscoveryCache discovery{app.store()};
    quint64 discoveryEpoch = 1;
    quint64 relatedEpoch = 1;
    QSet<QString> relatedInstances;
    RelatedLookup related;
    PlaybackStoryboard storyboard;
    quint64 storyboardEpoch = 1;
    QSet<quint64> sheets;
    const int requestBudgetMs;
    QNetworkAccessManager metadata;
    QPointer<QNetworkAccessManager> sponsorClient;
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

void installNetworkWithVault(App &app, SessionVault &vault, int requestBudgetMs,
                             QNetworkAccessManager *sponsorManager) {
    new Network(app, vault, requestBudgetMs, sponsorManager);
}

void installNetwork(App &app) {
    installNetworkWithVault(app, desktopSessionVault(), Transport::deadlineMs);
}

}
