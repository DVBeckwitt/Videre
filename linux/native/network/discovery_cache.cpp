#include "network/discovery_cache.h"
#include "network/accounts.h"
#include "network/catalog.h"
#include "network/provider.h"

#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QJsonDocument>
#include <QRegularExpression>
#include <QSaveFile>
#include <algorithm>

namespace videre {
namespace {

constexpr int channelSlots = 32;
constexpr int maxRows = 48;
constexpr qint64 maxBytes = 64 * 1024;
constexpr qint64 maxAgeMs = 24 * 60 * 60 * 1000;
constexpr auto ownerOnly = QFileDevice::ReadOwner | QFileDevice::WriteOwner;

struct Slot {
    QString path;
    QString key;
};

QDir directory(const Store &store) {
    return QDir(store.profileDir() + "/discovery");
}

Slot slot(const Store &store, const Query &query, const Instance &instance, const QUrl &relative) {
    if (!query.options.value("discoveryCache").toBool() || query.page != 1 || !query.text.isEmpty() ||
        !query.continuation.isEmpty() || instance.id.isEmpty() ||
        (!query.instanceId.isEmpty() && query.instanceId != instance.id) || providerInstance(instance) ||
        !store.setting("discoveryCache", false).toBool() || store.setting("incognito", false).toBool())
        return {};

    QString name;
    switch (query.type) {
    case QueryType::Popular:
        name = "popular";
        break;
    case QueryType::Trending:
        name = "trending";
        break;
    case QueryType::MusicHome:
        name = "music";
        break;
    case QueryType::Channel:
        if (query.options.value("tab") != "videos" || query.options.value("sort") != "newest")
            return {};
        name = "channel";
        break;
    default:
        return {};
    }
    if (query.type != QueryType::Channel && !query.id.isEmpty())
        return {};
    for (auto it = query.options.begin(); it != query.options.end(); ++it) {
        const auto key = it.key();
        if (key != "discoveryCache" && key != "region" &&
            !(query.type == QueryType::Trending && key == "type") &&
            !(query.type == QueryType::MusicHome && key == "music" && it.value().toBool()) &&
            !(query.type == QueryType::Channel && (key == "tab" || key == "sort")))
            return {};
    }
    const auto region = store.setting("country", "US").toString().toUpper();
    const auto language = store.setting("network/language", "en").toString();
    const auto expected = catalog::request(query, region, language);
    if (expected.authenticated || !expected.error.isEmpty() || relative != expected.relative)
        return {};
    const auto proxy = profileProxy(store);
    if (!proxy || instance.url.isEmpty() ||
        (instance.url.host().endsWith(".onion") && proxy->type() != QNetworkProxy::Socks5Proxy))
        return {};
    bool found = false;
    for (const auto &configured : store.instances()) {
        if (configured.id != instance.id)
            continue;
        if (found || normalizedInstance(configured.url.toString(QUrl::FullyEncoded)) != instance.url)
            return {};
        found = true;
    }
    if (!found)
        return {};
    const QJsonArray binding{store.profileId(),
                             name,
                             instance.id,
                             instance.url.toString(QUrl::FullyEncoded),
                             relative.toString(QUrl::FullyEncoded),
                             region,
                             language,
                             int(proxy->type()),
                             proxy->hostName(),
                             proxy->port()};
    const auto digest = QCryptographicHash::hash(QJsonDocument(binding).toJson(QJsonDocument::Compact),
                                                 QCryptographicHash::Sha256)
                            .toHex();
    const auto key = QString::fromLatin1(digest);
    if (query.type == QueryType::Channel)
        name += "-" + key;
    return {directory(store).filePath(name + ".json"), key};
}

QJsonObject load(const Slot &slot) {
    const QFileInfo info(slot.path);
    if (!info.isFile() || info.isSymLink() || QFileInfo(info.absolutePath()).isSymLink() ||
        info.size() > maxBytes)
        return {};
    QFile file(slot.path);
    if (!file.open(QIODevice::ReadOnly))
        return {};
    const auto bytes = file.read(maxBytes + 1);
    if (bytes.size() > maxBytes)
        return {};
    const auto data = QJsonDocument::fromJson(bytes).object();
    if (data.value("key") != slot.key || data.value("version") != 1)
        return {};
    return data;
}

QJsonObject encode(const MediaItem &item, const Query &query, const Instance &instance) {
    static const QRegularExpression videoId(R"(\A[A-Za-z0-9_-]{11}\z)");
    static const QRegularExpression channelId(R"(\A[A-Za-z0-9_-]{1,128}\z)");
    if (!item.isPublic || item.live || item.instanceId != instance.id ||
        item.kind != (query.type == QueryType::MusicHome ? Kind::Song : Kind::Video) ||
        item.extra.value("authenticated").toBool() || item.extra.value("isUpcoming").toBool() ||
        !item.extra.value("isListed").toBool(true) || !videoId.match(item.id).hasMatch() ||
        item.title.size() > 512 || item.author.size() > 256 || item.title.trimmed().isEmpty() ||
        item.durationMs < 0 || (!item.authorId.isEmpty() && !channelId.match(item.authorId).hasMatch()) ||
        (query.type == QueryType::Channel && !item.authorId.isEmpty() && item.authorId != query.id))
        return {};

    QJsonObject row{
        {"id", item.id}, {"title", item.title}, {"author", item.author}, {"durationMs", item.durationMs}};
    if (query.type != QueryType::Channel)
        row.insert("authorId", item.authorId);
    for (const auto key : {"published", "viewCount"}) {
        const auto number = item.extra.value(key).toInteger(-1);
        if (number >= 0)
            row.insert(key, number);
    }
    if (item.extra.value("isShort").toBool())
        row.insert("isShort", true);
    return row;
}

bool clearFiles(const Store &store, bool channelsOnly) {
    auto dir = directory(store);
    if (QFileInfo(dir.path()).isSymLink())
        return false;
    if (!dir.exists())
        return true;
    QStringList patterns{"channel-*.json"};
    if (!channelsOnly)
        patterns << "popular.json" << "trending.json" << "music.json";
    bool removed = true;
    for (const auto &name : dir.entryList(patterns, QDir::Files | QDir::System))
        if (!dir.remove(name))
            removed = false;
    return removed;
}

}

DiscoveryCache::DiscoveryCache(Store &store) : store(store) {
}

Result DiscoveryCache::read(const Query &query, const Instance &instance, const QUrl &relative) const {
    const auto target = slot(store, query, instance, relative);
    if (target.path.isEmpty())
        return {};
    const auto data = load(target);
    if (data.isEmpty())
        return {};
    const auto now = QDateTime::currentMSecsSinceEpoch();
    const auto at = data.value("at").toInteger();
    const auto expiry = data.value("expires").toInteger();
    const auto rows = data.value("items").toArray();
    if (at <= 0 || at > now || expiry <= now || expiry - at > maxAgeMs || rows.isEmpty() ||
        rows.size() > maxRows) {
        QFile::remove(target.path);
        return {};
    }
    Result result;
    result.instanceId = instance.id;
    result.extra.insert("cachedAt", at);
    for (const auto &value : rows) {
        const auto row = value.toObject();
        MediaItem item;
        item.kind = query.type == QueryType::MusicHome ? Kind::Song : Kind::Video;
        item.id = row.value("id").toString();
        item.title = row.value("title").toString();
        item.author = row.value("author").toString();
        item.authorId = query.type == QueryType::Channel ? query.id : row.value("authorId").toString();
        item.durationMs = row.value("durationMs").toInteger(-1);
        item.instanceId = instance.id;
        item.isPublic = true;
        for (const auto key : {"published", "viewCount", "isShort"})
            if (row.contains(key))
                item.extra.insert(key, row.value(key));
        if (row.isEmpty() || encode(item, query, instance) != row) {
            QFile::remove(target.path);
            return {};
        }
        result.items.append(item);
    }
    return result;
}

void DiscoveryCache::save(const Query &query, const Instance &instance, const QUrl &relative,
                          const Result &result, qint64 expiresAtMs) {
    const auto target = slot(store, query, instance, relative);
    if (target.path.isEmpty() || !result.error.isEmpty() || result.instanceId != instance.id ||
        result.extra.contains("cachedAt"))
        return;
    const auto now = QDateTime::currentMSecsSinceEpoch();
    const auto expiry = qMin(expiresAtMs, now + maxAgeMs);
    QJsonObject data{
        {"version", 1}, {"key", target.key}, {"at", now}, {"expires", expiry}, {"items", QJsonArray{}}};
    auto remaining = maxBytes - QJsonDocument(data).toJson(QJsonDocument::Compact).size();
    QJsonArray rows;
    const bool publicPage =
        !result.extra.value("restricted").toBool() && !result.extra.value("authenticated").toBool() &&
        result.extra.value("receivedCount").toInteger(result.items.size()) == result.items.size() &&
        std::all_of(result.items.cbegin(), result.items.cend(), [&](const MediaItem &item) {
            return item.isPublic && item.instanceId == instance.id &&
                   !item.extra.value("authenticated").toBool() && item.extra.value("isListed").toBool(true);
        });
    if (expiry > now && publicPage) {
        for (const auto &item : result.items) {
            const auto row = encode(item, query, instance);
            if (row.isEmpty())
                continue;
            remaining -= QJsonDocument(row).toJson(QJsonDocument::Compact).size() + (rows.isEmpty() ? 0 : 1);
            if (remaining < 0)
                break;
            rows.append(row);
            if (rows.size() == maxRows)
                break;
        }
    }
    const auto old = load(target);
    if (rows.isEmpty()) {
        if (!old.isEmpty())
            QFile::remove(target.path);
        return;
    }
    const auto oldExpiry = old.value("expires").toInteger();
    const auto oldTime = old.value("at").toInteger();
    const auto refreshThreshold = now + (expiry - now) / 2;
    if (oldExpiry > now && oldExpiry >= refreshThreshold && oldExpiry <= expiry && oldTime > 0 &&
        oldTime <= now && oldExpiry - oldTime <= maxAgeMs && old.value("items") == rows)
        return;
    auto dir = directory(store);
    if (QFileInfo(dir.path()).isSymLink() || QFileInfo(target.path).isSymLink() ||
        (!dir.exists() && !QDir().mkdir(dir.path(), ownerOnly | QFileDevice::ExeOwner)))
        return;
    if (query.type == QueryType::Channel && !QFileInfo::exists(target.path)) {
        auto files = dir.entryList({"channel-*.json"}, QDir::Files, QDir::Time | QDir::Reversed);
        while (files.size() >= channelSlots)
            if (!dir.remove(files.takeFirst()))
                return;
    }
    data.insert("items", rows);
    QSaveFile file(target.path);
    if (!file.open(QIODevice::WriteOnly) || !file.setPermissions(ownerOnly))
        return;
    const auto bytes = QJsonDocument(data).toJson(QJsonDocument::Compact);
    if (bytes.size() <= maxBytes && file.write(bytes) == bytes.size())
        file.commit();
}

void DiscoveryCache::discard(const Query &query, const Instance &instance, const QUrl &relative) {
    const auto target = slot(store, query, instance, relative);
    if (!target.path.isEmpty() && !load(target).isEmpty())
        QFile::remove(target.path);
}

bool DiscoveryCache::clear() {
    return clearFiles(store, false);
}
bool DiscoveryCache::clearChannels() {
    return clearFiles(store, true);
}

}
