#include "core/home.h"
#include "core/discovery.h"
#include "recommendations/preferences.h"

#include <QDateTime>
#include <QElapsedTimer>
#include <QSet>
#include <algorithm>
#include <utility>

namespace videre {
namespace {

constexpr qsizetype maximumSources = 3;
constexpr int videoLimit = 40;
constexpr int musicLimit = 6;
constexpr qsizetype cachedSearches = 12;
constexpr qint64 cacheLifetimeMs = 5 * 60 * 1000;

bool selectedInstance(const Store &store, const QString &id, bool music) {
    const auto routes = store.instances();
    if (id.isEmpty() || routes.isEmpty())
        return false;
    const auto primary = music ? "musicPrimary" : "watchPrimary";
    QString selected;
    for (const auto &route : routes) {
        if (!route.options.value(primary).toBool())
            continue;
        if (!selected.isEmpty() || route.id.isEmpty())
            return false;
        selected = route.id;
    }
    return id == (selected.isEmpty() ? routes.first().id : selected);
}

bool publicItem(const MediaItem &item) {
    return item.isPublic && !preferences::restrictedSuggestion(item);
}

QString relatedVideo(const App &app, const RecommendationOptions &options, Items rows) {
    const auto now = QDateTime::currentMSecsSinceEpoch();
    rows.removeIf([&](const MediaItem &item) {
        return item.kind != Kind::Video || !publicItem(item) || item.live ||
               item.id.size() != 11 || !validRecordingId(item.id) ||
               !preferences::accepts(options, preferences::eventTime(item, now, false),
                                     item.extra.value("playlistId").toString());
    });
    const auto visible = discoveryFilter(app, false);
    const auto eligible = filterRecommendations(visible(std::move(rows)), options);
    return eligible.isEmpty() ? QString() : eligible.first().id;
}

QString subscription(const App &app, const RecommendationOptions &options, const Items &subscriptions) {
    const auto visible = discoveryFilter(app, false);
    const auto channels = visible(eligibleVideoSubscriptions(subscriptions, options));
    if (channels.isEmpty())
        return {};
    const auto hour = QDateTime::currentSecsSinceEpoch() / 3600;
    return channels.at(hour % channels.size()).id;
}

QList<Query> requests(const App &app, const QString &instanceId, bool music) {
    const auto &store = app.store();
    const bool songs = music && store.setting("discoveryMusic", false).toBool();
    const bool topics = !music && store.setting("discoveryTopics", false).toBool();
    const bool related = !music && store.setting("discoveryRelated", false).toBool();
    const bool follows = !music && store.setting("discoverySubscriptions", false).toBool();
    if ((!songs && !topics && !related && !follows) || store.setting("incognito", false).toBool() ||
        !preferences::learningAllowed(store, music) || !selectedInstance(store, instanceId, music))
        return {};
    auto options = profileOptions(store, music);
    if (!options.learningEnabled)
        return {};
    QList<Query> list;
    const auto region = store.setting("country", "US").toString();
    auto add = [&](QueryType type, const QString &id = {}, const QString &term = {}) {
        Query query;
        query.type = type;
        query.id = id;
        query.text = term;
        query.instanceId = instanceId;
        query.options.insert("region", region);
        if (type == QueryType::Channel)
            query.options.insert("tab", "videos");
        if (!term.isEmpty())
            query.options.insert("type", music ? "songs" : "video");
        list.append(query);
    };
    if (songs) {
        auto names = store.setting("musicInterests").toStringList();
        for (const auto &artist : std::as_const(options.starterArtists)) {
            if (!options.blockedCreators.contains(artist.id))
                names.append(artist.name);
        }
        const auto terms = videoDiscoveryQueries({}, {}, {}, names, options);
        if (!terms.isEmpty())
            add(QueryType::MusicSearch, {}, terms.first());
        return list;
    }
    const auto subscriptions = follows || topics ? store.items("subscriptions") : Items{};
    if (follows) {
        const auto id = subscription(app, options, subscriptions);
        if (!id.isEmpty())
            add(QueryType::Channel, id);
    }
    if (related) {
        const auto id = relatedVideo(app, options, store.discoveryItems("history", false));
        if (!id.isEmpty())
            add(QueryType::Video, id);
    }
    if (topics) {
        for (const auto &term : videoDiscoveryQueriesFor(app, options, subscriptions)) {
            if (list.size() == maximumSources)
                break;
            add(QueryType::Search, {}, term);
        }
    }
    return list;
}

bool invalidatesDiscovery(const QString &key) {
    static const QSet<QString> settings{"incognito", "recommendations", "rememberHistory", "watchLearningEnabled",
        "musicLearningEnabled", "interests", "musicInterests", "blockedTopics", "hideShorts", "hideLive",
        "watchSubscriptionInterests", "musicSubscriptionInterests", "music-starter-artists-v1", "country",
        "ranking/musicTimeline", "ranking/watchTimeline", "ranking/excludedPlaylists"};
    return settings.contains(key) || key.startsWith("network/") || key.startsWith("discovery");
}

struct DiscoveryPage {
    Query query;
    Items rows;
    bool done = false;
    bool failed = false;
};

struct CachedPage {
    Query query;
    Result result;
    QElapsedTimer age;
};

}

class HomeDiscovery::Impl {
public:
    Impl(HomeDiscovery &owner, App &app) : owner(owner), app(app), store(app.store()) {}

    HomeDiscovery &owner;
    App &app;
    Store &store;
    QList<DiscoveryPage> sources;
    QList<CachedPage> cache;
    QHash<quint64, qsizetype> pending;
    QSet<QString> shown;
    qsizetype next = 0;
    bool music = false;
    bool busy = false;
    bool remember = false;
    int parallel = 1;

    void cancel() {
        busy = false;
        sources.clear();
        shown.clear();
        const auto ids = pending.keys();
        pending.clear();
        for (const auto id : ids)
            app.cancel(id);
    }

    void reset() {
        cache.clear();
        const bool active = !sources.isEmpty();
        cancel();
        if (active)
            emit owner.pageReady({}, false, {});
    }

    bool hasMore() const {
        return !busy && std::any_of(sources.cbegin(), sources.cend(), [](const DiscoveryPage &page) {
            return !page.done;
        });
    }

    void more() {
        if (!hasMore())
            return;
        busy = true;
        next = 0;
        for (auto &page : sources) {
            page.rows.clear();
            page.failed = false;
        }
        schedule();
    }

    bool cacheable(const Query &query) const {
        return remember && query.page == 1 &&
               (query.type == QueryType::Search || query.type == QueryType::MusicSearch);
    }

    void schedule() {
        while (next < sources.size() && pending.size() < parallel) {
            const auto index = next++;
            auto &page = sources[index];
            if (page.done)
                continue;
            if (cacheable(page.query)) {
                cache.removeIf([](const CachedPage &entry) { return entry.age.hasExpired(cacheLifetimeMs); });
                const auto found = std::find_if(cache.cbegin(), cache.cend(), [&](const CachedPage &entry) {
                    return entry.query.type == page.query.type && entry.query.text == page.query.text &&
                           entry.query.instanceId == page.query.instanceId && entry.query.options == page.query.options;
                });
                if (found != cache.cend()) {
                    accept(page, found->result);
                    continue;
                }
            }
            pending.insert(app.query(page.query), index);
        }
        if (pending.isEmpty())
            finish();
    }

    void accept(DiscoveryPage &page, const Result &result) {
        auto &query = page.query;
        if (!result.error.isEmpty() || result.instanceId != query.instanceId) {
            page.failed = true;
            return;
        }
        if (query.type == QueryType::Video) {
            const auto &detail = result.items.value(0);
            if (detail.id != query.id || detail.kind != Kind::Video || !publicItem(detail) ||
                detail.instanceId != query.instanceId) {
                page.done = true;
                return;
            }
        }
        QSet<QString> accepted;
        const auto limit = music ? musicLimit : videoLimit;
        const auto &community = CommunityServices::forApp(app);
        for (const auto &item : result.items) {
            if (!publicItem(item) || item.kind != (music ? Kind::Song : Kind::Video) ||
                item.id.size() != 11 || !validRecordingId(item.id) ||
                (!item.instanceId.isEmpty() && item.instanceId != query.instanceId) ||
                item.id == query.id || accepted.contains(item.id) || shown.contains(item.id) ||
                community.view(item, music).hidden)
                continue;
            accepted.insert(item.id);
            page.rows.append(item);
            if (page.rows.size() == limit)
                break;
        }
        page.done = page.rows.isEmpty() || query.type == QueryType::Video || result.continuation.isEmpty() ||
                    result.continuation == query.continuation;
        if (!page.done) {
            query.continuation = result.continuation;
            ++query.page;
        }
    }

    void receive(quint64 id, const Result &result) {
        const auto request = pending.find(id);
        if (request == pending.end())
            return;
        auto &page = sources[request.value()];
        pending.erase(request);
        if (cacheable(page.query) && result.error.isEmpty() && result.instanceId == page.query.instanceId &&
            !result.items.isEmpty() && result.items.size() <= videoLimit &&
            std::all_of(result.items.cbegin(), result.items.cend(), publicItem)) {
            if (cache.size() == cachedSearches)
                cache.removeFirst();
            auto &entry = cache.emplaceBack();
            entry.query = page.query;
            entry.result.items = result.items;
            entry.result.instanceId = result.instanceId;
            entry.result.continuation = result.continuation;
            entry.age.start();
        }
        accept(page, result);
        schedule();
    }

    void finish() {
        const int limit = music ? musicLimit : videoLimit;
        Items pool;
        int failures = 0;
        qsizetype longest = 0;
        for (const auto &page : std::as_const(sources)) {
            longest = qMax(longest, page.rows.size());
            if (page.failed)
                ++failures;
        }
        for (qsizetype row = 0; row < longest && pool.size() < limit; ++row) {
            for (const auto &page : std::as_const(sources)) {
                if (row < page.rows.size() && !shown.contains(page.rows.at(row).id)) {
                    const auto &item = page.rows.at(row);
                    pool.append(item);
                    shown.insert(item.id);
                    if (pool.size() == limit)
                        break;
                }
            }
        }
        const auto ranked = pool.isEmpty() ? Items{} : catalogRecommendations(app, pool, music, limit);
        busy = false;
        const bool more = hasMore();
        if (!more) {
            sources.clear();
            shown.clear();
        }
        emit owner.pageReady(ranked, more, failures ? tr("Some discovery results could not be loaded.") : QString());
    }
};

HomeDiscovery::HomeDiscovery(App &app, QObject *parent) : QObject(parent), d(std::make_unique<Impl>(*this, app)) {
    connect(&app, &App::queryFinished, this, [this](quint64 id, const Result &result) { d->receive(id, result); });
    connect(&app, &App::accountSessionChanged, this, [this] { d->reset(); });
    connect(&app.store(), &Store::profileAboutToChange, this, [this] { d->reset(); });
    connect(&app.store(), &Store::instancesChanged, this, [this] { d->reset(); });
    connect(&app.store(), &Store::historyErased, this, [this] { d->reset(); });
    connect(&CommunityServices::forApp(app), &CommunityServices::changed, this, [this] { d->reset(); });
    connect(&app.store(), &Store::settingChanged, this, [this](const QString &key) {
        if (invalidatesDiscovery(key))
            d->reset();
    });
    connect(&app.store(), &Store::collectionChanged, this, [this](const QString &bucket) {
        if (bucket == "subscriptions" || bucket == "hidden" || bucket == "filters" ||
            bucket == "blockedChannels" || bucket == "favorites")
            d->reset();
        if (bucket != "history")
            return;
        for (const auto &source : std::as_const(d->sources)) {
            if (source.query.type != QueryType::Video)
                continue;
            MediaItem seed;
            seed.id = source.query.id;
            const auto current = d->store.itemsByKeys("history", {seed.key()});
            if (current.isEmpty() || relatedVideo(d->app, profileOptions(d->store, false), current) != seed.id)
                d->reset();
            return;
        }
    });
}

HomeDiscovery::~HomeDiscovery() {
    cancel();
}

void HomeDiscovery::start(bool music, const Items &shown, const QString &instanceId) {
    cancel();
    const auto queries = requests(d->app, instanceId, music);
    if (queries.isEmpty())
        return;
    d->music = music;
    d->remember = d->store.setting("discoveryCache", false).toBool();
    d->parallel = d->store.setting("network/proxyEnabled", false).toBool() ? 1 : 2;
    for (const auto &query : queries)
        d->sources.append(DiscoveryPage{query, {}});
    for (const auto &row : shown)
        d->shown.insert(row.id);
    d->more();
}

void HomeDiscovery::cancel() { d->cancel(); }
bool HomeDiscovery::hasMore() const { return d->hasMore(); }
void HomeDiscovery::more() { d->more(); }

}
