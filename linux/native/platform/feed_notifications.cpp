#include "feed_notifications.h"
#include "notification_target.h"

#include <chrono>
#include <stdexcept>
#include <utility>

namespace videre {
namespace {

constexpr auto feedSnapshot = "feedNotificationSnapshot";
constexpr auto targetSnapshots = "targetNotificationSnapshots";
constexpr auto bindings = "accountSessionBindings";
constexpr int maxFeedItems = 100;

std::chrono::hours interval(const Store &store) {
    return std::chrono::hours(qBound(1, store.setting("feedNotificationHours", 1).toInt(), 24));
}

QString binding(const Store &store, const QString &instance) {
    return store.setting(bindings).toMap().value(instance).toString();
}

void persistSnapshot(App &app, const QString &name, const QVariant &value) {
    try {
        app.store().setSetting(name, value);
    } catch (const std::runtime_error &) {
        app.notice(QObject::tr("Could not save notification progress. Check available storage."));
    }
}

struct UploadWindow {
    QSet<QString> ids;
    int added;
};

UploadWindow compareUploads(const Items &items, const QSet<QString> &previous) {
    QSet<QString> current;
    int unseen = 0;
    int beforeLastKnown = -1;
    for (const auto &item : items) {
        if (item.kind != Kind::Video || item.id.isEmpty() || current.contains(item.id))
            continue;
        if (current.size() == maxFeedItems)
            break;
        current.insert(item.id);
        if (previous.contains(item.id))
            beforeLastKnown = unseen;
        else
            ++unseen;
    }
    // Pinned notices precede uploads. Ignore older rows appended after the last overlap.
    return {std::move(current), beforeLastKnown < 0 ? unseen : beforeLastKnown};
}

QStringList sortedIds(const QSet<QString> &uploads) {
    auto ids = uploads.values();
    ids.sort();
    return ids;
}

}

FeedNotifications::FeedNotifications(App &app) : QObject(&app), app_(app), timer_(this) {
    timer_.setSingleShot(true);
    timer_.setTimerType(Qt::VeryCoarseTimer);
    connect(&timer_, &QTimer::timeout, this, &FeedNotifications::check);
    connect(&app_, &App::queryFinished, this, &FeedNotifications::finished);
    connect(&app_, &App::accountSessionChanged, this, [this](const QString &id, bool signedIn) {
        sessions_.remove(id);
        if (signedIn) {
            const auto sites = app_.store().instances();
            for (const auto &site : sites)
                if (site.id == id)
                    sessions_.insert(id, site.url);
        }
        if (instance_.isEmpty() || instance_ == id)
            reset();
    });
    connect(&app_.store(), &Store::profileAboutToChange, this, [this] {
        sessions_.clear();
        reset();
    });
    connect(&app_.store(), &Store::instancesChanged, this, &FeedNotifications::reset);
    connect(&app_.store(), &Store::settingChanged, this, [this](const QString &key) {
        auto &store = app_.store();
        if (key == "feedNotifications" || key == "incognito") {
            const auto generation = generation_;
            persistSnapshot(app_, feedSnapshot, {});
            if (generation == generation_)
                reset();
        } else if (key == "feedNotificationHours" && timer_.isActive()) {
            schedule();
        } else if (key == bindings) {
            const auto saved = store.setting(feedSnapshot).toMap();
            const auto account = saved.value("instance").toString();
            if (!account.isEmpty() && binding(store, account) != saved.value("binding").toString()) {
                const auto generation = generation_;
                persistSnapshot(app_, feedSnapshot, {});
                if (generation == generation_ && instance_ == account) {
                    sessions_.remove(account);
                    reset();
                }
            } else if (previous_ && !instance_.isEmpty()) {
                saveSnapshot();
            }
        }
    });
}

void FeedNotifications::schedule() { timer_.start(interval(app_.store())); }

void FeedNotifications::saveSnapshot() {
    auto &store = app_.store();
    const auto account = binding(store, instance_);
    if (account.isEmpty())
        return;
    persistSnapshot(app_, feedSnapshot,
                    QVariantMap{{"instance", instance_}, {"endpoint", endpoint_},
                                {"binding", account}, {"uploads", sortedIds(*previous_)}});
}

void FeedNotifications::reset() {
    ++generation_;
    timer_.stop();
    if (pending_)
        app_.cancel(std::exchange(pending_, 0));
    previous_.reset();
    instance_.clear();
    const auto &store = app_.store();
    if (sessions_.isEmpty() || !store.setting("feedNotifications", false).toBool() ||
        store.setting("incognito", false).toBool())
        return;
    const auto instances = store.instances();
    if (instances.isEmpty())
        return;
    const auto &selected = instances.first();
    if (sessions_.value(selected.id) != selected.url) {
        sessions_.remove(selected.id);
        return;
    }
    instance_ = selected.id;
    endpoint_ = selected.url.toString(QUrl::FullyEncoded);
    const auto saved = store.setting(feedSnapshot).toMap();
    const auto account = binding(store, instance_);
    if (!account.isEmpty() && saved.value("instance") == instance_ && saved.value("endpoint") == endpoint_ &&
        saved.value("binding") == account && saved.contains("uploads")) {
        const auto ids = saved.value("uploads").toStringList();
        if (ids.size() <= maxFeedItems)
            previous_.emplace(ids.cbegin(), ids.cend());
    }
    check();
}

void FeedNotifications::check() {
    if (instance_.isEmpty() || pending_)
        return;
    Query query;
    query.type = QueryType::Feed;
    query.instanceId = instance_;
    pending_ = app_.query(query);
}

void FeedNotifications::finished(quint64 id, const Result &result) {
    if (!pending_ || id != pending_)
        return;
    pending_ = 0;
    schedule();
    if (!result.error.isEmpty() || result.instanceId != instance_)
        return;
    auto [current, added] = compareUploads(result.items, previous_.value_or(QSet<QString>{}));
    if (current.isEmpty()) {
        if (!previous_ && result.items.isEmpty()) {
            previous_.emplace();
            saveSnapshot();
        }
        return;
    }

    const bool notify = previous_.has_value() && added > 0;
    if (previous_ && current == *previous_)
        return;
    previous_ = std::move(current);
    const auto generation = generation_;
    saveSnapshot();
    if (notify && generation == generation_)
        emit newUploads(added);
}

TargetNotifications::TargetNotifications(App &app) : QObject(&app), app_(app), timer_(this) {
    timer_.setSingleShot(true);
    timer_.setTimerType(Qt::VeryCoarseTimer);
    connect(&timer_, &QTimer::timeout, this, &TargetNotifications::check);
    connect(&app_, &App::queryFinished, this, &TargetNotifications::finished);
    connect(&app_.store(), &Store::profileAboutToChange, this, &TargetNotifications::stop);
    connect(&app_.store(), &Store::instancesChanged, this, &TargetNotifications::reload);
    connect(&app_.store(), &Store::collectionChanged, this, [this](const QString &collection) {
        if (collection == "notificationTargets")
            reload();
    });
    connect(&app_.store(), &Store::settingChanged, this, [this](const QString &key) {
        if (key == "incognito")
            reload();
        else if (key == "feedNotificationHours" && timer_.isActive())
            timer_.start(interval(app_.store()));
    });
    reload();
}

void TargetNotifications::stop() {
    ++generation_;
    timer_.stop();
    if (pending_)
        app_.cancel(std::exchange(pending_, 0));
    queue_.clear();
    targets_.clear();
    checkpoints_.clear();
}

void TargetNotifications::reload() {
    const auto generation = ++generation_;
    auto &store = app_.store();
    const auto saved = store.items("notificationTargets");
    const auto sites = store.instances();
    const auto previous = store.setting(targetSnapshots).toMap();
    checkpoints_.clear();
    QHash<QString, MediaItem> active;
    const bool enabled = !sites.isEmpty() && !store.setting("incognito", false).toBool();
    for (const auto &row : saved) {
        const auto snapshot = previous.value(row.key()).toMap();
        if (!row.extra.contains("notificationEndpoint"))
            continue;
        if (snapshot.value("instance") == row.instanceId &&
            snapshot.value("endpoint") == row.extra.value("notificationEndpoint").toString())
            checkpoints_.insert(row.key(), snapshot);
        if (enabled) {
            if (auto target = notificationTarget(sites.first(), row))
                active.insert(row.key(), *target);
        }
    }
    if (previous != checkpoints_) {
        persistSnapshot(app_, targetSnapshots, checkpoints_);
        if (generation != generation_)
            return;
    }

    auto replaced = [&](const QString &key) {
        const auto old = targets_.constFind(key);
        const auto fresh = active.constFind(key);
        return old == targets_.cend() || fresh == active.cend() || old->instanceId != fresh->instanceId ||
               old->extra != fresh->extra;
    };
    if (pending_ && replaced(queue_.first()))
        app_.cancel(std::exchange(pending_, 0));
    queue_.removeIf(replaced);
    for (const auto &key : active.keys())
        if (replaced(key))
            queue_.append(key);
    targets_ = std::move(active);
    if (targets_.isEmpty())
        timer_.stop();
    else if (!pending_ && (!queue_.isEmpty() || !timer_.isActive()))
        next();
}

void TargetNotifications::check() {
    if (pending_ || targets_.isEmpty())
        return;
    queue_ = targets_.keys();
    next();
}

void TargetNotifications::next() {
    if (pending_ || targets_.isEmpty())
        return;
    if (queue_.isEmpty()) {
        timer_.start(interval(app_.store()));
        return;
    }
    timer_.stop();
    const auto target = targets_.value(queue_.first());
    Query query;
    query.id = target.id;
    query.instanceId = target.instanceId;
    query.type = target.kind == Kind::Playlist ? QueryType::Playlist : QueryType::Channel;
    if (target.kind == Kind::Channel)
        query.options.insert("tab", "videos");
    pending_ = app_.query(query);
}

void TargetNotifications::finished(quint64 id, const Result &result) {
    if (!pending_ || id != pending_)
        return;
    pending_ = 0;
    const auto target = targets_.value(queue_.takeFirst());
    if (result.error.isEmpty() && result.instanceId == target.instanceId)
        inspect(target, result);
    next();
}

void TargetNotifications::inspect(const MediaItem &target, const Result &result) {
    const auto previous = checkpoints_.value(target.key()).toMap();
    QVariantMap snapshot{{"instance", target.instanceId},
                         {"endpoint", target.extra.value("notificationEndpoint").toString()}};
    qint64 added = 0;
    if (target.kind == Kind::Playlist) {
        const auto detail = MediaItem::fromJson(result.extra.value("playlist").toObject());
        const auto count = detail.extra.value("videoCount").toInteger(-1);
        if (detail.kind != Kind::Playlist || detail.id != target.id || !detail.isPublic || count < 0 ||
            (count > 0 && result.items.isEmpty()))
            return;
        if (previous.contains("count"))
            added = count - previous.value("count").toLongLong();
        snapshot.insert("count", count);
    } else {
        const auto ids = previous.value("uploads").toStringList();
        QSet<QString> known(ids.cbegin(), ids.cend());
        const auto latest = previous.value("latest").toString();
        if (!latest.isEmpty())
            known.insert(latest);
        const auto [current, count] = compareUploads(result.items, known);
        if (current.isEmpty() && (!result.items.isEmpty() || !previous.isEmpty()))
            return;
        if (previous.contains("uploads")) {
            if (current == known)
                return;
            added = count;
        } else if (previous.contains("latest") && (latest.isEmpty() || current.contains(latest))) {
            added = count;
        }
        snapshot.insert("uploads", sortedIds(current));
    }
    if (snapshot == previous)
        return;
    checkpoints_.insert(target.key(), snapshot);
    const auto generation = generation_;
    persistSnapshot(app_, targetSnapshots, checkpoints_);
    if (added > 0 && generation == generation_)
        emit newUploads(target, added);
}

}
