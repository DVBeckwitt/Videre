#include "profiles_p.h"
#include "portable.h"
#include "records.h"
#include "recommendations.h"
#include "recommendations/ratings.h"

#include <QJsonDocument>
#include <QRegularExpression>
#include <QSet>
#include <QUuid>
#include <algorithm>

namespace videre::transfer {
namespace {

constexpr int profileLimit = 1000;
constexpr int profileNameLimit = 80;
constexpr int rowLimit = 50000;
constexpr int accountLimit = 10000;
const auto starters = QStringLiteral("music-starter-artists-v1");
const auto paused = QStringLiteral("music-history-recording-paused");
const auto localLists = QStringLiteral("local-playlists");
const auto savedLists = QStringLiteral("saved-playlists-v1");
const auto nativeData = QStringLiteral("videreLinux");
const QRegularExpression idPattern(R"(\A[a-zA-Z0-9_-]{1,128}\z)");

struct Mapping {
    QString store;
    QString section;
    QString key;
};

const QList<Mapping> mappings{{"settings", "settings", "name"},
                              {"offline_subscriptions", "subscriptions", "channelId"},
                              {"videoFilters", "filters", "uuid"},
                              {"historyVideoCache", "history", "videoId"},
                              {"videoPlaybackHistory", "videoHistory", "videoId"},
                              {"musicPlaybackHistory", "musicHistory", "videoId"},
                              {"musicListeningEvents", "musicListeningEvents", "id"},
                              {"progress", "progress", "videoId"},
                              {"watchState", "watchState", "videoId"}};

void check(bool valid) {
    if (!valid)
        throw Invalid{QObject::tr("The encrypted backup contains invalid profile data.")};
}

void checkProfiles(const QJsonArray &profiles, const QString &active) {
    check(!profiles.isEmpty() && profiles.size() <= profileLimit);
    QSet<QString> known;
    for (const auto &entry : profiles) {
        const auto row = entry.toObject();
        const auto id = row.value("id").toString();
        const auto name = row.value("name").toString().trimmed();
        check(idPattern.match(id).hasMatch() && !known.contains(id) && !name.isEmpty());
        if (name.size() > profileNameLimit)
            throw Invalid{QObject::tr("Encrypted Videre backups support profile names up to 80 characters.")};
        known.insert(id);
    }
    check(known.contains(active));
}

QString json(const QJsonObject &value) {
    return QString::fromUtf8(QJsonDocument(value).toJson(QJsonDocument::Compact));
}

QJsonArray records(const QJsonArray &rows, const QString &keyName) {
    check(rows.size() <= rowLimit);
    QSet<QString> seen;
    QJsonArray result;
    for (const auto &value : rows) {
        const auto key = value.toObject().value(keyName).toString();
        check(!key.isEmpty() && !seen.contains(key));
        seen.insert(key);
        result.append(QJsonObject{{"key", key}, {"value", value}});
    }
    return result;
}

QJsonObject androidStores(const QJsonObject &profile, const QString &id, QStringList &notices) {
    auto android = androidProfile(profile, notices);
    auto settings = android.value("settings").toArray();
    auto add = [&](const QString &name, const QString &text) {
        settings.append(QJsonObject{{"name", name}, {"value", text}});
    };
    const auto preferences = profile.value("settings").toObject();
    if (preferences.contains(starters)) {
        const auto artists = portableStarterArtists(preferences.value(starters));
        add(starters, QString::fromUtf8(QJsonDocument(artists).toJson(QJsonDocument::Compact)));
    }
    if (preferences.contains(recordingRatingsKey))
        add(recordingRatingsKey, json(preferences.value(recordingRatingsKey).toObject()));
    if (preferences.contains("musicHistoryRecordingPaused"))
        add(paused, preferences.value("musicHistoryRecordingPaused").toBool() ? "true" : "false");
    const auto playlists = android.value("playlists").toArray();
    if (!playlists.isEmpty())
        add(localLists, QString::fromUtf8(QJsonDocument(playlists).toJson(QJsonDocument::Compact)));
    QJsonArray bookmarks;
    for (const auto &value : android.value("savedPlaylists").toArray()) {
        auto row = value.toObject();
        row.insert(
            "reference",
            QJsonObject{{"kind", "public"}, {"profileId", id}, {"playlistId", row.take("playlistId")}});
        bookmarks.append(row);
    }
    if (!bookmarks.isEmpty())
        add(savedLists, json({{"version", 1}, {"entries", bookmarks}}));
    android.insert("settings", settings);
    QJsonObject stores;
    for (const auto &mapping : mappings) {
        const auto entries = android.value(mapping.section).toArray();
        if (!entries.isEmpty())
            stores.insert(mapping.store, records(entries, mapping.key));
    }
    const auto collections = profile.value("collections").toObject();
    const auto recent = collections.value("searchHistory").toArray();
    QJsonArray terms;
    QSet<QString> seen;
    for (const auto &value : recent) {
        const auto term = value.toObject().value("title").toString().trimmed();
        if (term.isEmpty() || seen.contains(term))
            continue;
        seen.insert(term);
        terms.append(QJsonObject{{"search", term}, {"time", recent.size() - terms.size()}});
    }
    if (!terms.isEmpty())
        stores.insert("searchHistory", records(terms, "search"));
    QJsonArray groups;
    for (const auto &value : collections.value("subscriptionGroups").toArray()) {
        const auto item = value.toObject();
        const auto members = item.value("extra").toObject().value("channelIds");
        const QJsonObject group{{"name", item.value("title").toString().trimmed()}, {"channelIds", members}};
        groups.append(QJsonObject{{"key", item.value("id")}, {"value", group}});
    }
    if (!groups.isEmpty())
        stores.insert("subscriptionGroups", groups);
    return stores;
}

QJsonArray values(const QJsonObject &stores, const Mapping &mapping) {
    if (!stores.contains(mapping.store))
        return {};
    const auto rows = stores.value(mapping.store);
    check(rows.isArray() && rows.toArray().size() <= rowLimit);
    QSet<QString> seen;
    QJsonArray result;
    for (const auto &entry : rows.toArray()) {
        const auto row = entry.toObject();
        const auto key = row.value("key").toString();
        check(!key.isEmpty() && key.size() <= 16384 && !seen.contains(key) && row.value("value").isObject());
        seen.insert(key);
        auto record = row.value("value").toObject();
        if (mapping.section == "watchState" || mapping.store == "subscriptionGroups")
            record.insert(mapping.key, key);
        check(record.value(mapping.key) == key);
        result.append(record);
    }
    return result;
}

QJsonArray subscriptionGroups(const QJsonObject &stores, QStringList &notices) {
    const auto rows = values(stores, {"subscriptionGroups", {}, "id"});
    QSet<QString> groups;
    QJsonArray result;
    for (const auto &value : rows) {
        const auto row = value.toObject();
        MediaItem item;
        item.kind = Kind::Playlist;
        item.title = row.value("name").toString().trimmed();
        const auto members = row.value("channelIds");
        check(!item.title.isEmpty() && members.isArray() && members.toArray().size() <= rowLimit);
        item.id = row.value("id").toString();
        if (item.id == "ungrouped" || !idPattern.match(item.id).hasMatch()) {
            item.id = QUuid::createUuidV5(QUuid(), ("subscription-group:" + item.id).toUtf8())
                          .toString(QUuid::WithoutBraces);
            notices.append(QObject::tr("Some subscription groups received new local IDs."));
        }
        check(!groups.contains(item.id));
        groups.insert(item.id);
        QJsonArray channels;
        QSet<QString> seen;
        for (const auto &member : members.toArray()) {
            const auto id = member.toString();
            check(idPattern.match(id).hasMatch());
            if (!seen.contains(id)) {
                seen.insert(id);
                channels.append(id);
            }
        }
        item.extra.insert("channelIds", channels);
        result.append(item.toJson());
    }
    return result;
}

QJsonArray recentSearches(const QJsonObject &stores) {
    const auto rows = values(stores, {"searchHistory", {}, "search"});
    QList<QPair<qint64, QString>> ordered;
    for (const auto &row : rows) {
        const auto entry = row.toObject();
        const auto term = entry.value("search").toString().trimmed();
        const auto time = entry.value("time").toInteger(-1);
        check(time >= 0 && !term.isEmpty() && term.size() <= 1018);
        ordered.append({time, term});
    }
    std::stable_sort(ordered.begin(), ordered.end(),
                     [](const auto &a, const auto &b) { return a.first > b.first; });
    QJsonArray terms;
    for (const auto &entry : std::as_const(ordered)) {
        MediaItem item;
        item.title = entry.second;
        item.id = "watch:" + item.title;
        terms.append(item.toJson());
    }
    return terms;
}

QJsonArray publicPlaylists(const QString &encoded, const QString &id, QStringList &notices) {
    const auto root = QJsonDocument::fromJson(encoded.toUtf8()).object();
    const auto rows = root.value("entries").toArray();
    check(root.value("version") == 1 && root.value("entries").isArray() && rows.size() <= playlistLimit);
    QJsonArray result;
    for (auto value : rows) {
        const auto record = value.toObject();
        const auto reference = record.value("reference").toObject();
        if (reference.value("kind") != "public" || reference.value("profileId") != id ||
            !reference.value("accountId").toString().isEmpty() ||
            !reference.value("origin").toString().isEmpty()) {
            notices.append(QObject::tr("Account and private playlists will be skipped."));
            continue;
        }
        result.append(QJsonObject{{"playlistId", reference.value("playlistId")},
                                  {"title", record.value("title")},
                                  {"author", record.value("author")}});
    }
    return result;
}

QJsonObject restoreSettings(QJsonObject &android, const QString &id, QStringList &notices) {
    QJsonArray settings;
    QJsonObject extra;
    android.insert("playlists", QJsonArray{});
    for (const auto &value : android.value("settings").toArray()) {
        auto row = value.toObject();
        const auto key = row.value("name").toString();
        const auto text = row.value("value").toString();
        check(row.value("value").isString());
        if (key == paused) {
            check(text == "true" || text == "false");
            extra.insert("musicHistoryRecordingPaused", text == "true");
        } else if (key == starters) {
            constexpr qsizetype starterLength = 64 * 1024;
            check(text.size() <= starterLength);
            const auto artists = QJsonDocument::fromJson(text.toUtf8());
            check(artists.isArray());
            extra.insert(starters, portableStarterArtists(artists.array()));
        } else if (key == recordingRatingsKey) {
            const auto data = QJsonDocument::fromJson(text.toUtf8()).object();
            const auto stars = data.value("ratings").toObject();
            check(data.value("version") == 1 && data.value("ratings").isObject() &&
                  stars.size() <= recordingRatingsLimit);
            for (auto it = stars.constBegin(); it != stars.constEnd(); ++it)
                check(validRecordingId(it.key()) && it.value().toInt() >= 1 && it.value().toInt() <= 5);
            extra.insert(recordingRatingsKey, QJsonObject{{"version", 1}, {"ratings", stars}});
        } else if (key == localLists) {
            const auto lists = QJsonDocument::fromJson(text.toUtf8());
            check(lists.isArray());
            android.insert("playlists", lists.array());
        } else if (key == savedLists) {
            android.insert("savedPlaylists", publicPlaylists(text, id, notices));
        } else {
            settings.append(row);
        }
    }
    android.insert("settings", settings);
    return extra;
}

QJsonObject readStores(const QJsonObject &stores, const QString &id, QStringList &notices) {
    QJsonObject android;
    QSet<QString> unsupported;
    for (auto it = stores.constBegin(); it != stores.constEnd(); ++it)
        if (it.key() != "searchHistory" && it.key() != "subscriptionGroups" && it.key() != "serviers" &&
            !it.value().toArray().isEmpty())
            unsupported.insert(it.key());
    for (const auto &mapping : mappings) {
        unsupported.remove(mapping.store);
        android.insert(mapping.section, values(stores, mapping));
    }
    if (!unsupported.isEmpty())
        notices.append(QObject::tr("Android home layouts and authored lyrics cannot be restored here."));
    const auto extra = restoreSettings(android, id, notices);
    auto profile = linuxProfile(android, notices);
    auto settings = profile.value("settings").toObject();
    for (auto it = extra.constBegin(); it != extra.constEnd(); ++it)
        settings.insert(it.key(), it.value());
    profile.insert("settings", settings);
    auto collections = profile.value("collections").toObject();
    const auto groups = subscriptionGroups(stores, notices);
    if (!groups.isEmpty())
        collections.insert("subscriptionGroups", groups);
    const auto searches = recentSearches(stores);
    if (!searches.isEmpty()) {
        collections.insert("searchHistory", searches);
        notices.append(
            QObject::tr("Imported search history follows the Linux profile’s retention settings."));
    }
    profile.insert("collections", collections);
    return profile;
}

QJsonObject cleanProfile(const QJsonObject &profile) {
    check(profile.value("version") == 1 && profile.value("settings").isObject() &&
          profile.value("collections").isObject() && profile.value("progress").isObject());
    auto collections = profile.value("collections").toObject();
    for (const auto &key : {"musicListeningEvents", "watchState", "filters"}) {
        if (!collections.contains(key))
            continue;
        const auto entries = collections.value(key).toArray();
        const auto records = convertRecords(key, entries, false);
        check(records.size() == entries.size());
        collections.insert(key, convertRecords(key, records, true));
    }
    return {{"version", 1},
            {"settings", profile.value("settings")},
            {"progress", profile.value("progress")},
            {"collections", collections}};
}

}

BackupFile saveProfiles(const QJsonArray &profiles, const QString &active, const QString &password) {
    BackupFile result;
    try {
        checkProfiles(profiles, active);
        QJsonArray output;
        for (const auto &entry : profiles) {
            const auto row = entry.toObject();
            const auto id = row.value("id").toString();
            const auto profile = row.value("profile").toObject();
            auto stores = androidStores(profile, id, result.notices);
            output.append(QJsonObject{{"id", id},
                                      {"name", row.value("name").toString().trimmed()},
                                      {"stores", stores},
                                      {nativeData, cleanProfile(profile)}});
        }
        result.notices.removeDuplicates();
        result.bytes = sealProfiles({{"activeProfileId", active}, {"profiles", output}}, password);
    } catch (const Invalid &error) {
        result.error = error.message;
    }
    return result;
}

ProfileArchive openProfiles(const QByteArray &data, const QString &password) {
    ProfileArchive result;
    try {
        const auto payload = unsealProfiles(data, password);
        const auto profiles = payload.value("profiles").toArray();
        checkProfiles(profiles, payload.value("activeProfileId").toString());
        const auto sessions = payload.value("gatewaySessions");
        check(sessions.isUndefined() || (sessions.isArray() && sessions.toArray().size() <= accountLimit));
        result.sessions = sessions.toArray().size();
        if (!payload.value("deviceSettings").toArray().isEmpty())
            result.notices.append(QObject::tr("Device preferences will be skipped."));
        for (const auto &entry : profiles) {
            const auto row = entry.toObject();
            const auto id = row.value("id").toString();
            check(row.value("stores").isObject());
            const auto stores = row.value("stores").toObject();
            const auto accounts = stores.value("serviers");
            check(accounts.isUndefined() || accounts.isArray());
            result.accounts += accounts.toArray().size();
            check(result.accounts <= accountLimit);
            QJsonObject profile;
            if (row.contains(nativeData)) {
                check(accounts.toArray().isEmpty() && !result.sessions);
                profile = cleanProfile(row.value(nativeData).toObject());
            } else {
                profile = readStores(stores, id, result.notices);
            }
            const auto settings = profile.value("settings").toObject();
            if (settings.value("sponsorBlock").toBool())
                result.notices.append(
                    QObject::tr("Some restored profiles enable SponsorBlock requests during playback."));
            if (settings.value("feedNotifications").toBool() ||
                settings.value("podcastNotifications").toBool())
                result.notices.append(
                    QObject::tr("Some restored profiles enable feed or podcast notifications."));
            result.profiles.append(QJsonObject{
                {"id", id}, {"name", row.value("name").toString().trimmed()}, {"profile", profile}});
        }
        result.notices.removeDuplicates();
    } catch (const Invalid &error) {
        result.profiles = {};
        result.error = error.message;
    }
    return result;
}

}
