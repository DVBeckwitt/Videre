#include "core/store.h"
#include "core/durable.h"
#include "core/portable.h"
#include "recommendations/preferences.h"
#include "recommendations/profile_signals.h"

#include <QDir>
#include <QDateTime>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QRegularExpression>
#include <QSet>
#include <QSqlError>
#include <QSqlQuery>
#include <QSqlRecord>
#include <QUuid>
#include <algorithm>
#include <limits>
#include <stdexcept>
#include <utility>

namespace videre {
namespace {

const QString discoveryKind = QStringLiteral("CASE substr(media_key,1,2) "
    "WHEN '%1:' THEN 0 WHEN '%2:' THEN 0 WHEN '%3:' THEN 1 WHEN '%4:' THEN 1 END")
    .arg(int(Kind::Video)).arg(int(Kind::LocalVideo)).arg(int(Kind::Song)).arg(int(Kind::LocalAudio));
const QString discoveryBuckets = QStringLiteral("bucket IN ('history','favorites')");

QString uuid() {
    return QUuid::createUuid().toString(QUuid::WithoutBraces);
}

[[noreturn]] void fail(const QSqlError &error) {
    throw std::runtime_error(QString("Videre storage: %1").arg(error.databaseText()).toStdString());
}

QSqlQuery run(const QSqlDatabase &db, const QString &sql, const QVariantList &values = {}) {
    QSqlQuery query(db);
    if (!query.prepare(sql))
        fail(query.lastError());
    for (const QVariant &v : values)
        query.addBindValue(v);
    if (!query.exec())
        fail(query.lastError());
    return query;
}

template<typename HandleRow>
void forMediaKeys(const QSqlDatabase &db, const QString &sql, const QVariantList &prefix,
                  QStringList keys, HandleRow handle) {
    constexpr qsizetype batchSize = 500;
    keys.removeDuplicates();
    for (qsizetype i = 0; i < keys.size(); i += batchSize) {
        const qsizetype length = qMin(batchSize, keys.size() - i);
        const auto placeholders = QString("?,").repeated(length).chopped(1);
        auto values = prefix;
        values.reserve(prefix.size() + length);
        for (qsizetype k = i; k < i + length; ++k)
            values.append(keys.at(k));
        auto query = run(db, sql + " AND media_key IN (" + placeholders + ")", values);
        while (query.next())
            handle(query);
    }
}

QVariant scalar(const QSqlDatabase &db, const QString &sql, const QVariantList &values = {}) {
    auto query = run(db, sql, values);
    return query.next() ? query.value(0) : QVariant();
}

class Transaction {
    QSqlDatabase db;
    bool committed = false;
public:
    explicit Transaction(QSqlDatabase db) : db(db) {
        if (!this->db.transaction())
            fail(this->db.lastError());
    }
    ~Transaction() {
        if (!committed)
            db.rollback();
    }
    void commit() {
        if (!db.commit())
            fail(db.lastError());
        committed = true;
    }
};

void privateDirectory(const QString &path) {
    if (!QDir().mkpath(path) || !QFileInfo(path).isDir() || QFileInfo(path).isSymLink() ||
        !QFile::setPermissions(path, QFileDevice::ReadOwner | QFileDevice::WriteOwner |
                                      QFileDevice::ExeOwner))
        throw std::runtime_error("Cannot create a private Videre data directory");
}

bool validProfileId(const QString &id) {
    return id == "default" || (!QUuid(id).isNull() && QUuid(id).toString(QUuid::WithoutBraces) == id);
}

QString progressKey(const MediaItem &item) {
    if (!profile::editedTimeline(item.extra))
        return item.key();
    const auto id = item.extra.value("sponsorEditId").toString();
    if (item.kind != Kind::Song || item.id.isEmpty() || QUuid(id).isNull())
        return {};
    return item.key() + "/edit/" + id;
}

void clearEditedProgress(Store &store, const MediaItem &item, const QString &keep = {}) {
    if (item.kind != Kind::Song)
        return;
    const auto saved = store.itemsByKeys("downloads", {item.key()});
    if (!saved.isEmpty() && profile::editedTimeline(saved.first().extra) && progressKey(saved.first()) != keep)
        store.setProgress(saved.first(), 0);
}

QJsonArray recentPlays(const QJsonObject &previous, const MediaItem &current) {
    const auto extra = previous.value("extra").toObject();
    const auto watchedAt = extra.value("watchedAt").toString();
    const auto timestamp = QDateTime::fromString(watchedAt, Qt::ISODateWithMs);
    auto plays = extra.value("musicPlays").toArray();
    if (timestamp.isValid() && watchedAt != current.extra.value("watchedAt").toString() &&
        extra.value("playedMs").toInteger() > 0) {
        QJsonObject play{{"timeMs", timestamp.toMSecsSinceEpoch()},
                         {"playedMs", extra.value("playedMs")},
                         {"durationMs", previous.value("durationMs").toInteger()},
                         {"source", extra.value("source").toString()},
                         {"skipped", extra.value("skipped").toBool()}};
        profile::copyPlaylistContext(extra, play);
        if (authenticatedOrigin(extra))
            play["authenticated"] = true;
        if (unlistedOrigin(extra))
            play["isListed"] = false;
        if (profile::editedTimeline(extra))
            play["sponsorSegmentsRemoved"] = true;
        plays.append(play);
    }
    const bool changedOrigin = (restrictedPlaybackOrigin(extra) || restrictedPlaybackOrigin(current)) &&
        (restrictedPlaybackOrigin(extra) != restrictedPlaybackOrigin(current) ||
         previous.value("instanceId").toString() != current.instanceId);
    const bool changedEdit = extra.value("sponsorEditId") != current.extra.value("sponsorEditId");
    if (!plays.isEmpty() && (changedOrigin || changedEdit)) {
        auto last = plays.last().toObject();
        if (!last.contains("context")) {
            auto context = previous;
            auto fields = extra;
            fields.remove("musicPlays");
            context["extra"] = fields;
            last["context"] = context;
            plays.replace(plays.size() - 1, last);
        }
    }
    constexpr int recentPlayLimit = 8;
    while (plays.size() > recentPlayLimit)
        plays.removeFirst();
    return plays;
}

QByteArray encode(const QJsonValue &value) {
    return QJsonDocument(QJsonArray{value}).toJson(QJsonDocument::Compact);
}

QJsonValue decode(const QVariant &value) {
    auto array = QJsonDocument::fromJson(value.toByteArray()).array();
    return array.isEmpty() ? QJsonValue(QJsonValue::Undefined) : array.first();
}

void writeSetting(const QSqlDatabase &db, const QString &profile, const QString &key,
                  const QJsonValue &value, bool overwrite = true) {
    const QString command = overwrite ? "INSERT OR REPLACE" : "INSERT OR IGNORE";
    run(db, command + " INTO settings(profile,name,value) VALUES(?,?,?)",
        {profile, key, encode(value)});
}

QJsonObject storedItem(const MediaItem &item) {
    auto json = profile::archiveItem(item);
    if (!item.thumbnail.isEmpty())
        json["thumbnail"] = item.thumbnail.toString(QUrl::FullyEncoded);
    if (!item.url.isEmpty())
        json["url"] = item.url.toString(QUrl::FullyEncoded);
    if (!item.instanceId.isEmpty())
        json["instanceId"] = item.instanceId;
    auto extra = item.extra;
    for (const auto key : {"recommendationReason", "recommendationSignal", "recommendationScore"})
        extra.remove(key);
    if (extra.size() != item.extra.size())
        json["extra"] = extra;
    return json;
}

void erasePlaybackSession(const QSqlDatabase &db, const QString &profile) {
    run(db, "DELETE FROM media WHERE profile=? AND bucket='playbackQueue'", {profile});
    run(db, "DELETE FROM settings WHERE profile=? AND name='queueIndex'", {profile});
}

QJsonObject watchData(const MediaItem &item) {
    return QJsonDocument::fromJson(item.extra.value("text").toString().toUtf8()).object();
}

bool updateWatchState(const QSqlDatabase &db, const QString &profile, const MediaItem &item) {
    const auto stamp = item.extra.value("watchedAt").toString();
    if (item.kind != Kind::Video || item.id.isEmpty() || stamp.isEmpty() || item.live)
        return false;
    const auto existing = scalar(db, "SELECT data FROM media WHERE profile=? AND bucket='watchState' AND media_key=?",
                                 {profile, item.key()});
    auto record = MediaItem::fromJson(QJsonDocument::fromJson(existing.toByteArray()).object());
    const auto old = watchData(record);
    const auto previousOrigin = record.extra;
    preserveOrigin(record, item);
    auto current = old;
    if (current.value("manualWatched") == false) {
        const auto previous = scalar(db, "SELECT data FROM media WHERE profile=? AND bucket='history' AND media_key=?",
                                     {profile, item.key()});
        const auto extra = QJsonDocument::fromJson(previous.toByteArray()).object().value("extra").toObject();
        if (extra.value("watchedAt").toString() != stamp)
            current.remove("manualWatched");
    }
    if (current.value("manualWatched") != false) {
        current["videoId"] = item.id;
        current["localPlayback"] = true;
        const auto position = item.extra.value("positionMs").toInteger();
        const bool finished = item.durationMs > 0 && position >= item.durationMs - item.durationMs / 10;
        current["completed"] = current.value("completed").toBool() || finished;
    }
    if (current == old && previousOrigin == record.extra)
        return false;
    record.id = item.id;
    record.extra["text"] = QString::fromUtf8(QJsonDocument(current).toJson(QJsonDocument::Compact));
    if (existing.isValid())
        run(db, "DELETE FROM media WHERE profile=? AND bucket='watchState' AND media_key=?", {profile, item.key()});
    run(db, "INSERT INTO media(profile,bucket,media_key,data) VALUES(?,'watchState',?,?)",
        {profile, item.key(), QJsonDocument(record.toJson()).toJson(QJsonDocument::Compact)});
    return true;
}

void prepareProgress(const QSqlDatabase &db) {
    run(db, "CREATE TABLE IF NOT EXISTS progress(profile TEXT REFERENCES profiles(id) ON DELETE CASCADE,"
            "media_key TEXT NOT NULL,position INTEGER NOT NULL,portable INTEGER NOT NULL DEFAULT 1,"
            "PRIMARY KEY(profile,media_key)) WITHOUT ROWID");
    if (db.record("progress").contains("portable"))
        return;
    run(db, "ALTER TABLE progress ADD COLUMN portable INTEGER NOT NULL DEFAULT 1");
    QList<QPair<QString, MediaItem>> restricted;
    auto history = run(db, "SELECT profile,data FROM media WHERE bucket='history'");
    while (history.next()) {
        auto entry = MediaItem::fromJson(QJsonDocument::fromJson(history.value(1).toByteArray()).object());
        if (restrictedPlaybackOrigin(entry))
            restricted.append({history.value(0).toString(), std::move(entry)});
    }
    for (const auto &[owner, entry] : std::as_const(restricted)) {
        run(db, "UPDATE progress SET portable=0 WHERE profile=? AND media_key=?", {owner, entry.key()});
        updateWatchState(db, owner, entry);
    }
}

constexpr int searchDefault = 12;

bool trimSearchHistory(const QSqlDatabase &db, const QString &profile, int limit) {
    return run(db, "DELETE FROM media WHERE seq IN (SELECT seq FROM media "
                   "WHERE profile=? AND bucket='searchHistory' ORDER BY seq DESC LIMIT -1 OFFSET ?)",
               {profile, limit}).numRowsAffected() > 0;
}

enum class WriteMode { Replace, Merge, Append };

void writeItems(const QSqlDatabase &db, const QString &profile, const QString &bucket,
                const Items &items, WriteMode mode = WriteMode::Replace) {
    if (mode == WriteMode::Replace)
        run(db, "DELETE FROM media WHERE profile=? AND bucket=?", {profile, bucket});
    if (items.isEmpty())
        return;
    QSqlQuery insert(db);
    const bool append = mode == WriteMode::Append;
    const auto sql = append
        ? "INSERT INTO media(profile,bucket,media_key,data,seq) VALUES(?,?,?,?,?)"
        : "INSERT INTO media(profile,bucket,media_key,data) VALUES(?,?,?,?)";
    if (!insert.prepare(sql))
        fail(insert.lastError());
    QSet<QString> existing;
    if (mode == WriteMode::Merge) {
        auto query = run(db, "SELECT media_key FROM media WHERE profile=? AND bucket=?",
                         {profile, bucket});
        while (query.next())
            existing.insert(query.value(0).toString());
    }
    const auto firstSequence = append ? scalar(db, "SELECT min(seq)-? FROM media", {items.size()}).toLongLong() : 0;
    for (qsizetype i = 0; i < items.size(); ++i) {
        const auto &item = items.at(items.size() - 1 - i);
        const QString key = item.key();
        if (existing.contains(key))
            continue;
        insert.bindValue(0, profile);
        insert.bindValue(1, bucket);
        insert.bindValue(2, key);
        insert.bindValue(3, QJsonDocument(storedItem(item)).toJson(QJsonDocument::Compact));
        if (append)
            insert.bindValue(4, firstSequence + i);
        if (!insert.exec())
            fail(insert.lastError());
    }
}

bool updateQueueRange(const QSqlDatabase &db, const QString &profile, const Items &items,
                      qsizetype first, qsizetype end) {
    auto query = run(db, "SELECT seq FROM media WHERE profile=? AND bucket='playbackQueue' "
                         "ORDER BY seq DESC LIMIT ? OFFSET ?", {profile, end - first, first});
    QList<qint64> rows;
    rows.reserve(end - first);
    while (query.next()) {
        if (items.at(first + rows.size()).extra.value("openedFile").toBool())
            return false;
        rows.append(query.value(0).toLongLong());
    }
    if (rows.size() != end - first)
        return false;
    QSqlQuery update(db);
    if (!update.prepare("UPDATE media SET media_key=?,data=? WHERE seq=?"))
        fail(update.lastError());
    for (qsizetype i = 0; i < rows.size(); ++i) {
        const auto item = storedPlaybackItem(items.at(first + i));
        update.bindValue(0, item.key());
        update.bindValue(1, QJsonDocument(storedItem(item)).toJson(QJsonDocument::Compact));
        update.bindValue(2, rows.at(i));
        if (!update.exec())
            fail(update.lastError());
    }
    return true;
}

}

Store::Store(const QString &root, QObject *parent)
    : QObject(parent), root_(QDir(root).absolutePath()) {
    if (root.isEmpty() || root_ == QDir::rootPath() || root_ == QDir::homePath())
        throw std::invalid_argument("Use a dedicated Videre data directory");
    privateDirectory(root_);
    privateDirectory(QDir(root_).filePath("profiles"));
    const QString path = QDir(root_).filePath("videre.sqlite");
    if (QFileInfo(path).isSymLink())
        throw std::runtime_error("Invalid Videre database path");
    db_ = QSqlDatabase::addDatabase("QSQLITE", uuid());
    db_.setDatabaseName(path);
    db_.setConnectOptions("QSQLITE_BUSY_TIMEOUT=5000");
    if (!db_.open())
        fail(db_.lastError());
    if (!QFile::setPermissions(path, QFileDevice::ReadOwner | QFileDevice::WriteOwner))
        throw std::runtime_error("Cannot protect Videre database");
    run(db_, "PRAGMA foreign_keys=ON");
    run(db_, "PRAGMA auto_vacuum=FULL");
    run(db_, "PRAGMA journal_mode=WAL");
    run(db_, "PRAGMA synchronous=NORMAL");
    run(db_, "PRAGMA cache_size=-2048");
    Transaction transaction(db_);
    run(db_, "CREATE TABLE IF NOT EXISTS profiles(id TEXT PRIMARY KEY,name TEXT NOT NULL)");
    run(db_, "CREATE TABLE IF NOT EXISTS active(id INTEGER PRIMARY KEY CHECK(id=1),profile TEXT NOT NULL)");
    run(db_, "CREATE TABLE IF NOT EXISTS settings(profile TEXT REFERENCES profiles(id) ON DELETE CASCADE,"
             "name TEXT NOT NULL,value BLOB NOT NULL,PRIMARY KEY(profile,name)) WITHOUT ROWID");
    run(db_, "CREATE TABLE IF NOT EXISTS media(seq INTEGER PRIMARY KEY,"
             "profile TEXT REFERENCES profiles(id) ON DELETE CASCADE,bucket TEXT NOT NULL,"
             "media_key TEXT NOT NULL,data BLOB NOT NULL)");
    run(db_, "CREATE INDEX IF NOT EXISTS by_position ON media(profile,bucket,seq DESC)");
    run(db_, "CREATE INDEX IF NOT EXISTS by_key ON media(profile,bucket,media_key)");
    run(db_, "CREATE INDEX IF NOT EXISTS by_discovery ON media(profile,bucket," +
             discoveryKind + ",seq DESC) WHERE " + discoveryBuckets);
    prepareProgress(db_);
    run(db_, "INSERT INTO profiles(id,name) SELECT 'default','Default' WHERE NOT EXISTS (SELECT 1 FROM profiles)");
    profile_ = scalar(db_, "SELECT id FROM profiles WHERE id=(SELECT profile FROM active WHERE id=1)").toString();
    if (profile_.isEmpty()) {
        profile_ = scalar(db_, "SELECT id FROM profiles ORDER BY rowid LIMIT 1").toString();
        run(db_, "INSERT OR REPLACE INTO active VALUES(1,?)", {profile_});
    }
    if (!validProfileId(profile_))
        throw std::runtime_error("Invalid active profile");
    privateDirectory(profileDir());
    transaction.commit();
}

Store::~Store() {
    auto name = db_.connectionName();
    db_.close();
    db_ = QSqlDatabase();
    QSqlDatabase::removeDatabase(name);
}

QString Store::root() const { return root_; }
QString Store::profileId() const { return profile_; }
QString Store::profileDir() const { return QDir(root_).filePath("profiles/" + profile_); }

QMap<QString, QString> Store::profiles() const {
    QMap<QString, QString> result;
    auto query = run(db_, "SELECT id,name FROM profiles");
    while (query.next())
        result.insert(query.value(0).toString(), query.value(1).toString());
    return result;
}

QString Store::addProfile(const QString &name) {
    if (name.trimmed().isEmpty() || name.size() > 128)
        return {};
    const auto id = uuid();
    run(db_, "INSERT INTO profiles VALUES(?,?)", {id, name.trimmed()});
    return id;
}

bool Store::renameProfile(const QString &id, const QString &name) {
    if (name.trimmed().isEmpty() || name.size() > 128)
        return false;
    return run(db_, "UPDATE profiles SET name=? WHERE id=?", {name.trimmed(), id}).numRowsAffected() > 0;
}

bool Store::removeProfile(const QString &id) {
    if (id == profile_ || !validProfileId(id) || !profiles().contains(id))
        return false;
    QDir profilesDirectory(QDir(root_).filePath("profiles"));
    const auto folder = profilesDirectory.filePath(id);
    if (QFileInfo(profilesDirectory.path()).isSymLink() || QFileInfo(folder).isSymLink())
        return false;
    Transaction transaction(db_);
    QStringList enabled;
    auto settings = run(db_, "SELECT name,value FROM settings WHERE profile=?", {id});
    while (settings.next())
        if (decode(settings.value(1)).toBool())
            enabled.append(settings.value(0).toString());
    if (run(db_, "DELETE FROM profiles WHERE id=?", {id}).numRowsAffected() != 1)
        return false;
    if (QFileInfo::exists(folder) && !QDir(folder).removeRecursively())
        return false;
    transaction.commit();
    emit profileRemoved(id, enabled);
    return true;
}

bool Store::switchProfile(const QString &id) {
    if (id == profile_)
        return true;
    if (!validProfileId(id) || !profiles().contains(id))
        return false;
    privateDirectory(QDir(root_).filePath("profiles/" + id));
    emit profileAboutToChange();
    run(db_, "UPDATE active SET profile=? WHERE id=1", {id});
    profile_ = id;
    emit profileChanged();
    emit instancesChanged();
    return true;
}

QVariant Store::setting(const QString &key, const QVariant &fallback) const {
    const auto stored = scalar(db_, "SELECT value FROM settings WHERE profile=? AND name=?", {profile_, key});
    if (!stored.isValid())
        return fallback;
    const auto value = decode(stored);
    if (key == "incognito" && !value.isBool())
        return true;
    if (value.isUndefined())
        return fallback;
    if (fallback.metaType() == QMetaType::fromType<QByteArray>())
        return QByteArray::fromBase64(value.toString().toLatin1());
    return value.toVariant();
}

void Store::setSetting(const QString &key, const QVariant &value) {
    if (key == "searchHistoryLimit" && value.isValid() &&
        !profile::portableSetting(key, QJsonValue::fromVariant(value)))
        throw std::invalid_argument("Invalid search history limit");
    if (!value.isValid()) {
        if (run(db_, "DELETE FROM settings WHERE profile=? AND name=?", {profile_, key}).numRowsAffected() == 0)
            return;
    } else {
        const auto stored = value.metaType() == QMetaType::fromType<QByteArray>()
                                ? QJsonValue(QString::fromLatin1(value.toByteArray().toBase64()))
                                : QJsonValue::fromVariant(value);
        const auto previous = scalar(db_, "SELECT value FROM settings WHERE profile=? AND name=?", {profile_, key});
        if (previous.isValid() && decode(previous) == stored)
            return;
        writeSetting(db_, profile_, key, stored);
    }
    if (key == "rememberSearch" && !setting(key, true).toBool())
        clear("searchHistory");
    if (key == "searchHistoryLimit" &&
        trimSearchHistory(db_, profile_, setting(key, searchDefault).toInt()))
        emit collectionChanged("searchHistory");
    emit settingChanged(key);
}

QList<Instance> Store::instances() const {
    QList<Instance> sites;
    const auto values = setting("instances").toList();
    for (const auto &v : values) {
        const auto site = v.toMap();
        sites.append({site.value("id").toString(), site.value("name").toString(),
                      QUrl(site.value("url").toString(), QUrl::StrictMode),
                      QJsonObject::fromVariantMap(site.value("options").toMap())});
    }
    return sites;
}

void Store::setInstances(const QList<Instance> &instances) {
    QVariantList data;
    QSet<QString> ids;
    for (const auto &site : instances) {
        if (site.id.isEmpty() || ids.contains(site.id) || !site.url.isValid() ||
            site.url.host().isEmpty() || !(site.url.scheme() == "https" || site.url.scheme() == "http") ||
            !site.url.userInfo().isEmpty() || site.url.hasQuery() || site.url.hasFragment())
            throw std::invalid_argument("Invalid instance address or duplicate account ID");
        ids.insert(site.id);
        data.append(QVariantMap{{"id", site.id}, {"name", site.name},
                               {"url", site.url.toString(QUrl::FullyEncoded)},
                               {"options", site.options.toVariantMap()}});
    }
    setSetting("instances", data);
    emit instancesChanged();
}

Items Store::items(const QString &bucket, int limit, int offset) const {
    Items result;
    auto query = run(db_, "SELECT data FROM media WHERE profile=? AND bucket=? ORDER BY seq DESC LIMIT ? OFFSET ?",
                     {profile_, bucket, limit, qMax(0, offset)});
    while (query.next())
        result.append(MediaItem::fromJson(QJsonDocument::fromJson(query.value(0).toByteArray()).object()));
    return result;
}

Items Store::discoveryItems(const QString &bucket, bool music, int limit) const {
    if ((bucket != "history" && bucket != "favorites") || limit <= 0)
        return {};
    auto query = run(db_, "SELECT data FROM media WHERE profile=? AND bucket=? AND " +
                     discoveryBuckets + " AND " + discoveryKind + "=? ORDER BY seq DESC LIMIT ?",
                     {profile_, bucket, int(music), limit});
    Items rows;
    while (query.next())
        rows.append(MediaItem::fromJson(QJsonDocument::fromJson(query.value(0).toByteArray()).object()));
    return rows;
}

Items Store::itemsByKeys(const QString &bucket, const QStringList &keys) const {
    QMap<qint64, MediaItem> ordered;
    forMediaKeys(db_, "SELECT seq,data FROM media WHERE profile=? AND bucket=?", {profile_, bucket},
                 keys, [&](const QSqlQuery &row) {
        const auto data = QJsonDocument::fromJson(row.value(1).toByteArray());
        ordered.insert(-row.value(0).toLongLong(), MediaItem::fromJson(data.object()));
    });
    return ordered.values();
}

QHash<QString, qint64> Store::progress(const Items &items) const {
    QStringList keys;
    keys.reserve(items.size());
    QHash<QString, QString> edits;
    for (const auto &item : items) {
        const auto key = progressKey(item);
        if (key.isEmpty())
            continue;
        keys.append(key);
        if (profile::editedTimeline(item.extra))
            edits.insert(key, item.key());
    }
    QHash<QString, qint64> positions;
    forMediaKeys(db_, "SELECT media_key,position FROM progress WHERE profile=?", {profile_},
                 std::move(keys), [&](const QSqlQuery &row) {
        const auto key = row.value(0).toString();
        const auto original = edits.value(key);
        if (original.isEmpty() || !positions.contains(original))
            positions.insert(original.isEmpty() ? key : original, row.value(1).toLongLong());
    });
    return positions;
}

QStringList Store::collections() const {
    QStringList result;
    auto query = run(db_, "SELECT DISTINCT bucket FROM media WHERE profile=? ORDER BY bucket", {profile_});
    while (query.next())
        result.append(query.value(0).toString());
    return result;
}

int Store::count(const QString &bucket) const {
    return scalar(db_, "SELECT count(*) FROM media WHERE profile=? AND bucket=?", {profile_, bucket}).toInt();
}

bool Store::contains(const QString &bucket, const MediaItem &item) const {
    return scalar(db_, "SELECT 1 FROM media WHERE profile=? AND bucket=? AND media_key=? LIMIT 1",
                  {profile_, bucket, item.key()}).isValid();
}

void Store::save(const QString &bucket, const MediaItem &item) {
    if (bucket == "searchHistory" && (!setting("rememberSearch", true).toBool() ||
                                      setting("incognito", false).toBool()))
        return;
    Transaction transaction(db_);
    QJsonObject data = storedItem(item);
    if (bucket == "favorites") {
        auto extra = data.value("extra").toObject();
        extra.insert("savedAt", QDateTime::currentMSecsSinceEpoch());
        data.insert("extra", extra);
    }
    const bool watchUpdated = bucket == "history" && updateWatchState(db_, profile_, item);
    if (bucket == "downloads")
        clearEditedProgress(*this, item, progressKey(item));
    const bool unwatch = bucket == "watchState" && watchData(item).value("manualWatched") == false;
    if (unwatch)
        setProgress(item, 0);
    if (bucket == "history" && (item.kind == Kind::Song || item.kind == Kind::LocalAudio) &&
        item.extra.contains("watchedAt")) {
        auto old = scalar(db_, "SELECT data FROM media WHERE profile=? AND bucket=? AND media_key=? LIMIT 1",
                          {profile_, bucket, item.key()});
        if (old.isValid()) {
            const auto plays = recentPlays(QJsonDocument::fromJson(old.toByteArray()).object(), item);
            if (!plays.isEmpty()) {
                auto extra = data.value("extra").toObject();
                extra.insert("musicPlays", plays);
                data.insert("extra", extra);
            }
        }
    }
    run(db_, "DELETE FROM media WHERE profile=? AND bucket=? AND media_key=?", {profile_, bucket, item.key()});
    run(db_, "INSERT INTO media(profile,bucket,media_key,data) VALUES(?,?,?,?)",
        {profile_, bucket, item.key(), QJsonDocument(data).toJson(QJsonDocument::Compact)});
    if (bucket == "searchHistory")
        trimSearchHistory(db_, profile_, setting("searchHistoryLimit", searchDefault).toInt());
    transaction.commit();
    if (watchUpdated)
        emit collectionChanged("watchState");
    if (unwatch && !item.id.isEmpty())
        emit historyErased(item.id, profile::portableOrigin(item));
    emit collectionChanged(bucket);
}

void Store::remove(const QString &bucket, const MediaItem &item) {
    if (bucket == "history" && !item.id.isEmpty() &&
        (item.kind == Kind::Song || item.kind == Kind::LocalAudio))
        return removeMusicHistory(item.id);
    Transaction transaction(db_);
    bool portable = profile::portableOrigin(item);
    if (bucket == "downloads")
        clearEditedProgress(*this, item);
    if (bucket == "history" && portable && item.kind == Kind::Video) {
        const auto previous = itemsByKeys(bucket, {item.key()});
        if (!previous.isEmpty())
            portable = profile::portableOrigin(previous.first());
    }
    const auto removed = run(db_, "DELETE FROM media WHERE profile=? AND bucket=? AND media_key=?",
                             {profile_, bucket, item.key()}).numRowsAffected();
    const bool erasedHistory = removed && bucket == "history";
    bool watchRemoved = false;
    if (erasedHistory) {
        setProgress(item, 0);
        erasePlaybackSession(db_, profile_);
        watchRemoved = run(db_, "DELETE FROM media WHERE profile=? AND bucket='watchState' AND media_key=?",
                           {profile_, item.key()}).numRowsAffected() > 0;
    }
    transaction.commit();
    if (erasedHistory)
        emit collectionChanged("playbackQueue");
    if (watchRemoved)
        emit collectionChanged("watchState");
    if (erasedHistory && item.kind == Kind::Video && !item.id.isEmpty())
        emit historyErased(item.id, portable);
    if (removed)
        emit collectionChanged(bucket);
}

void Store::removeMusicHistory(const QString &trackId, qint64 playedAt, const QString &eventId) {
    if (playedAt < -1 || (playedAt >= 0 && trackId.isEmpty()) || (!eventId.isEmpty() && playedAt < 0))
        throw std::invalid_argument("A single play requires a track ID and a valid time");
    Transaction transaction(db_);
    bool clearSession = false;
    if (trackId.isEmpty()) {
        const auto song = QString::number(int(Kind::Song)) + ":%";
        const auto local = QString::number(int(Kind::LocalAudio)) + ":%";
        clearSession = scalar(db_, "SELECT 1 FROM media WHERE profile=? AND bucket='playbackQueue' "
                                   "AND (media_key LIKE ? OR media_key LIKE ?) LIMIT 1",
                              {profile_, song, local}).isValid();
        run(db_, "DELETE FROM media WHERE profile=? AND bucket='musicListeningEvents'", {profile_});
        run(db_, "DELETE FROM media WHERE profile=? AND bucket='history' AND (media_key LIKE ? OR media_key LIKE ?)",
            {profile_, song, local});
        run(db_, "DELETE FROM progress WHERE profile=? AND (media_key LIKE ? OR media_key LIKE ?)",
            {profile_, song, local});
    } else {
        QList<qint64> keys;
        bool sameTimeRemaining = false;
        auto events = run(db_, "SELECT seq,data FROM media WHERE profile=? AND bucket='musicListeningEvents'",
                          {profile_});
        while (events.next()) {
            const auto row = QJsonDocument::fromJson(events.value(1).toByteArray()).object();
            const auto text = row.value("extra").toObject().value("text").toString();
            const auto event = QJsonDocument::fromJson(text.toUtf8()).object();
            if (event.value("trackId").toString() != trackId)
                continue;
            const auto at = QDateTime::fromString(event.value("playedAt").toString(), Qt::ISODateWithMs);
            if (playedAt >= 0 && (!at.isValid() || at.toMSecsSinceEpoch() != playedAt))
                continue;
            if (eventId.isEmpty() || row.value("id") == eventId)
                keys.append(events.value(0).toLongLong());
            else
                sameTimeRemaining = true;
        }
        if (keys.isEmpty() && !eventId.isEmpty())
            return;
        for (const auto key : std::as_const(keys))
            run(db_, "DELETE FROM media WHERE profile=? AND seq=?", {profile_, key});
        if (sameTimeRemaining) {
            transaction.commit();
            emit musicHistoryErased(trackId, playedAt);
            emit collectionChanged("musicListeningEvents");
            return;
        }
        for (auto kind : {Kind::Song, Kind::LocalAudio}) {
            MediaItem item;
            item.kind = kind;
            item.id = trackId;
            const auto old = scalar(db_, "SELECT data FROM media WHERE profile=? AND bucket='history' AND media_key=?",
                                    {profile_, item.key()});
            auto data = QJsonDocument::fromJson(old.toByteArray()).object();
            auto extra = data.value("extra").toObject();
            const auto current = QDateTime::fromString(extra.value("watchedAt").toString(), Qt::ISODateWithMs);
            const bool eraseLatest = playedAt < 0 || (current.isValid() && current.toMSecsSinceEpoch() == playedAt);
            if (eraseLatest) {
                if (playedAt < 0) {
                    setProgress(item, 0);
                    clearEditedProgress(*this, item);
                } else {
                    setProgress(MediaItem::fromJson(data), 0);
                }
                clearSession = clearSession || contains("playbackQueue", item);
            }
            if (!old.isValid())
                continue;
            QJsonArray plays;
            const auto previous = extra.value("musicPlays").toArray();
            if (playedAt >= 0) {
                for (const auto &play : previous) {
                    const auto record = play.toObject();
                    if (record.value("timeMs").toInteger(-1) != playedAt) {
                        plays.append(play);
                    } else if (!plays.isEmpty() && record.contains("context")) {
                        auto last = plays.last().toObject();
                        if (!last.contains("context")) {
                            last["context"] = record.value("context");
                            plays.replace(plays.size() - 1, last);
                        }
                    }
                }
            }
            if (!eraseLatest && plays.size() == previous.size())
                continue;
            if (eraseLatest && plays.isEmpty()) {
                run(db_, "DELETE FROM media WHERE profile=? AND bucket='history' AND media_key=?", {profile_, item.key()});
                continue;
            }
            if (eraseLatest) {
                const auto prior = plays.takeAt(plays.size() - 1).toObject();
                if (prior.contains("context")) {
                    data = prior.value("context").toObject();
                    extra = data.value("extra").toObject();
                }
                const auto at = QDateTime::fromMSecsSinceEpoch(prior.value("timeMs").toInteger()).toUTC();
                extra["watchedAt"] = at.toString(Qt::ISODateWithMs);
                extra["positionMs"] = 0;
                extra.remove("playlistTitle");
                profile::copyPlaylistContext(prior, extra);
                for (auto key : {"playedMs", "source", "skipped", "authenticated", "isListed"})
                    extra.insert(key, prior.value(key));
                if (restrictedPlaybackOrigin(extra))
                    data["isPublic"] = false;
                data["durationMs"] = prior.value("durationMs");
            }
            extra["musicPlays"] = plays;
            data["extra"] = extra;
            run(db_, "UPDATE media SET data=? WHERE profile=? AND bucket='history' AND media_key=?",
                {QJsonDocument(data).toJson(QJsonDocument::Compact), profile_, item.key()});
        }
    }
    if (clearSession)
        erasePlaybackSession(db_, profile_);
    transaction.commit();
    emit musicHistoryErased(trackId, playedAt);
    if (clearSession)
        emit collectionChanged("playbackQueue");
    emit collectionChanged("musicListeningEvents");
    emit collectionChanged("history");
}

qsizetype Store::savePlaybackQueue(const Items &items, int selected, qsizetype unchangedPrefix,
                                   qsizetype changedEnd) {
    if (selected < -1 || selected >= items.size() || (selected < 0 && !items.isEmpty()) ||
        unchangedPrefix < 0 || unchangedPrefix > items.size() ||
        (changedEnd != -1 && (changedEnd <= unchangedPrefix || changedEnd > items.size())))
        throw std::invalid_argument("Invalid playback queue boundaries");

    Transaction transaction(db_);
    const bool patched = changedEnd >= 0 && updateQueueRange(db_, profile_, items, unchangedPrefix, changedEnd);
    if (patched)
        unchangedPrefix = items.size();
    else if (unchangedPrefix > 0) {
        const auto boundary = scalar(db_, "SELECT seq FROM media WHERE profile=? AND bucket='playbackQueue' "
                                         "ORDER BY seq DESC LIMIT 1 OFFSET ?", {profile_, unchangedPrefix - 1});
        if (boundary.isValid())
            run(db_, "DELETE FROM media WHERE profile=? AND bucket='playbackQueue' AND seq<?",
                {profile_, boundary});
        else
            unchangedPrefix = 0;
    }
    Items tail;
    tail.reserve(items.size() - unchangedPrefix);
    int position = selected < unchangedPrefix ? selected : 0;
    qsizetype reusable = items.size();
    for (qsizetype i = unchangedPrefix; i < items.size(); ++i) {
        if (items.at(i).extra.value("openedFile").toBool()) {
            reusable = qMin(reusable, i);
            continue;
        }
        if (i == selected)
            position = int(unchangedPrefix + tail.size());
        tail.append(storedPlaybackItem(items.at(i)));
    }
    writeItems(db_, profile_, "playbackQueue", tail, unchangedPrefix ? WriteMode::Append : WriteMode::Replace);
    const auto old = setting("queueIndex");
    const bool empty = unchangedPrefix == 0 && tail.isEmpty();
    const bool changed = empty ? old.isValid() : !old.isValid() || old.toInt() != position;
    if (changed) {
        if (empty)
            run(db_, "DELETE FROM settings WHERE profile=? AND name='queueIndex'", {profile_});
        else
            writeSetting(db_, profile_, "queueIndex", position);
    }
    transaction.commit();
    const auto profile = profile_;
    emit collectionChanged("playbackQueue");
    if (changed && profile == profile_)
        emit settingChanged("queueIndex");
    return reusable;
}

void Store::replace(const QString &bucket, const Items &items) {
    Transaction transaction(db_);
    writeItems(db_, profile_, bucket, items);
    if (bucket == "searchHistory")
        trimSearchHistory(db_, profile_, setting("rememberSearch", true).toBool()
                              ? setting("searchHistoryLimit", searchDefault).toInt() : 0);
    transaction.commit();
    emit collectionChanged(bucket);
}

void Store::movePlaylistItem(const QString &bucket, const MediaItem &item, PlaylistMove direction) {
    if (!bucket.startsWith("playlist:"))
        return;
    Transaction transaction(db_);
    auto query = run(db_, "SELECT seq,media_key,data FROM media WHERE profile=? AND bucket=? "
                          "AND media_key=? ORDER BY seq DESC LIMIT 1", {profile_, bucket, item.key()});
    if (!query.next())
        return;
    const auto current = query.record();
    const QString adjacent = direction == PlaylistMove::Up
        ? "seq>? ORDER BY seq ASC LIMIT 1" : "seq<? ORDER BY seq DESC LIMIT 1";
    query = run(db_, "SELECT seq,media_key,data FROM media WHERE profile=? AND bucket=? AND " + adjacent,
                {profile_, bucket, current.value("seq")});
    if (!query.next())
        return;
    const auto neighbor = query.record();
    query.finish();
    const QString update = "UPDATE media SET media_key=?,data=? WHERE seq=?";
    run(db_, update, {neighbor.value("media_key"), neighbor.value("data"), current.value("seq")});
    run(db_, update, {current.value("media_key"), current.value("data"), neighbor.value("seq")});
    transaction.commit();
    emit collectionChanged(bucket);
}

bool Store::replaceCollections(const QString &expectedProfile, const QMap<QString, Items> &collections,
                               QString *error, const QString &moveFrom, const QString &moveTo) {
    if (error)
        error->clear();
    auto reject = [error](const QString &message) {
        if (error)
            *error = message;
        return false;
    };
    if (expectedProfile != profile_)
        return reject(tr("The active profile changed."));
    auto playlistBucket = [](const QString &name) {
        return (name.startsWith("playlist:") && name.size() > 9) ||
               (name.startsWith("deletedPlaylist:") && name.size() > 16);
    };
    const bool moving = !moveFrom.isEmpty() || !moveTo.isEmpty();
    if (moving && (!playlistBucket(moveFrom) || !playlistBucket(moveTo) ||
                   moveFrom == moveTo || collections.contains(moveFrom) || collections.contains(moveTo)))
        return reject(tr("Invalid playlist move."));
    auto names = collections.keys();
    for (const auto &name : std::as_const(names))
        if (name != "playlists" && name != "deletedPlaylists" && !playlistBucket(name))
            return reject(tr("Invalid playlist collection."));
    try {
        Transaction transaction(db_);
        if (moving) {
            if (count(moveTo))
                return reject(tr("A playlist already exists at the destination."));
            run(db_, "UPDATE media SET bucket=? WHERE profile=? AND bucket=?", {moveTo, profile_, moveFrom});
            names << moveFrom << moveTo;
        }
        for (auto it = collections.cbegin(); it != collections.cend(); ++it)
            writeItems(db_, profile_, it.key(), it.value());
        transaction.commit();
    } catch (const std::exception &failure) {
        return reject(tr("Could not save playlist changes. %1").arg(QString::fromUtf8(failure.what())));
    }
    for (const auto &name : std::as_const(names)) {
        if (expectedProfile != profile_)
            break;
        emit collectionChanged(name);
    }
    return true;
}

void Store::clear(const QString &bucket) {
    if (bucket == "playbackQueue") {
        savePlaybackQueue({}, -1, 0);
        return;
    }
    Transaction transaction(db_);
    const auto removed = run(db_, "DELETE FROM media WHERE profile=? AND bucket=?", {profile_, bucket})
                             .numRowsAffected();
    QStringList cleared;
    if (bucket == "downloads")
        run(db_, "DELETE FROM progress WHERE profile=? AND portable=0 AND media_key GLOB '1:*/edit/*'", {profile_});
    if (bucket == "history") {
        run(db_, "DELETE FROM progress WHERE profile=?", {profile_});
        erasePlaybackSession(db_, profile_);
        cleared.append("playbackQueue");
        for (const auto name : {"musicListeningEvents", "musicHistory", "watchHistory", "watchState"})
            if (run(db_, "DELETE FROM media WHERE profile=? AND bucket=?", {profile_, name})
                    .numRowsAffected() > 0)
                cleared.append(name);
    }
    transaction.commit();
    for (const auto &name : std::as_const(cleared))
        emit collectionChanged(name);
    if (bucket == "history")
        emit historyErased({});
    if (removed || bucket == "history" || bucket == "searchHistory")
        emit collectionChanged(bucket);
}

qint64 Store::progress(const MediaItem &item) const {
    return scalar(db_, "SELECT position FROM progress WHERE profile=? AND media_key=?",
                  {profile_, progressKey(item)}).toLongLong();
}

void Store::setProgress(const MediaItem &item, qint64 ms) {
    const auto key = progressKey(item);
    if (key.isEmpty())
        return;
    if (ms > 0 && profile::editedTimeline(item.extra)) {
        const auto copies = itemsByKeys("downloads", {item.key()});
        if (copies.isEmpty() || progressKey(copies.first()) != key)
            return;
    }
    if (ms <= 0)
        run(db_, "DELETE FROM progress WHERE profile=? AND media_key=?", {profile_, key});
    else
        run(db_, "INSERT INTO progress(profile,media_key,position,portable) VALUES(?,?,?,?) "
                 "ON CONFLICT(profile,media_key) DO UPDATE SET position=excluded.position,"
                 "portable=min(progress.portable,excluded.portable)",
            {profile_, key, ms, profile::portableOrigin(item) ? 1 : 0});
}

namespace {

enum class ExportFormat { Profile, Archive };

QJsonObject exportData(const QSqlDatabase &db, const QString &profile, ExportFormat format) {
    QJsonObject buckets, settings, positions;
    auto collections = run(db, "SELECT DISTINCT bucket FROM media WHERE profile=?", {profile});
    while (collections.next()) {
        const auto name = collections.value(0).toString();
        if (!profile::portableBucket(name))
            continue;
        auto rows = run(db, "SELECT data FROM media WHERE profile=? AND bucket=? ORDER BY seq DESC", {profile, name});
        QJsonArray entries;
        while (rows.next()) {
            auto item = MediaItem::fromJson(QJsonDocument::fromJson(rows.value(0).toByteArray()).object());
            if (profile::portableMedia(item, name))
                entries.append(format == ExportFormat::Archive ? profile::archiveItem(item) : item.toJson());
        }
        if (!entries.isEmpty())
            buckets.insert(name, entries);
    }
    auto preferences = run(db, "SELECT name,value FROM settings WHERE profile=?", {profile});
    while (preferences.next()) {
        const auto key = preferences.value(0).toString();
        const auto value = decode(preferences.value(1));
        if (profile::portableSetting(key, value))
            settings.insert(key, value);
    }
    auto bookmarks = run(db, "SELECT media_key,position FROM progress WHERE profile=? AND portable=1", {profile});
    while (bookmarks.next()) {
        const auto key = bookmarks.value(0).toString();
        if ((key.startsWith("0:") || key.startsWith("1:")) && !key.contains('/') && !key.contains('?'))
            positions.insert(key, bookmarks.value(1).toLongLong());
    }
    return {{"version", 1}, {"settings", settings}, {"collections", buckets}, {"progress", positions}};
}

bool prepareProfile(const QJsonObject &data, QMap<QString, Items> &incoming, QString *error) {
    auto reject = [error](const QString &text) {
        if (error)
            *error = text;
        return false;
    };
    if (data.value("version").toInt() != 1 || !data.value("collections").isObject() ||
        !data.value("progress").isObject() || !data.value("settings").isObject())
        return reject(Store::tr("Unsupported profile backup."));
    const auto buckets = data.value("collections").toObject();
    const auto positions = data.value("progress").toObject();
    const auto settings = data.value("settings").toObject();
    constexpr int maxEntries = 50000;
    if (positions.size() > maxEntries || buckets.size() > maxEntries)
        return reject(Store::tr("Backup contains too many records."));
    qsizetype count = 0;
    for (auto it = buckets.begin(); it != buckets.end(); ++it) {
        if (!profile::portableBucket(it.key()) || !it.value().isArray())
            return reject(Store::tr("Invalid backup collection."));
        count += it.value().toArray().size();
        if (count > maxEntries)
            return reject(Store::tr("Backup contains too many records."));
        auto &items = incoming[it.key()];
        for (const auto &v : it.value().toArray()) {
            auto item = MediaItem::fromJson(v.toObject());
            if (!profile::portableMedia(item, it.key()))
                return reject(Store::tr("Invalid item in the backup."));
            item.isPublic = false;
            items.append(std::move(item));
        }
    }
    for (auto it = settings.begin(); it != settings.end(); ++it)
        if (!profile::portableSetting(it.key(), it.value()))
            return reject(Store::tr("Unsupported backup setting."));
    for (auto it = positions.begin(); it != positions.end(); ++it)
        if (!(it.key().startsWith("0:") || it.key().startsWith("1:")) || it.key().size() <= 2 ||
            it.key().contains('/') || it.key().contains('?') || it.value().toInteger(-1) < 0)
            return reject(Store::tr("Invalid playback progress."));
    return true;
}

QJsonObject importedSettings(const QJsonObject &data, bool replace) {
    auto settings = data.value("settings").toObject();
    if (!replace)
        return settings;
    const bool learning = settings.value("recommendations").toBool(true) &&
                          settings.value("rememberHistory").toBool(true);
    for (const bool music : {false, true}) {
        const auto timeline = preferences::timelineKey(music);
        if (!settings.contains(timeline) && (!learning || !settings.value(preferences::enabledKey(music)).toBool(true))) {
            settings.insert(timeline, QJsonObject{{"pause", preferences::earliestEventMs},
                                                  {"reset", preferences::earliestEventMs}});
        }
    }
    return settings;
}

bool writeProfile(const QSqlDatabase &db, const QString &id, const QJsonObject &data,
                  const QMap<QString, Items> &incoming, const QJsonObject &settings, bool replace) {
    for (auto it = incoming.cbegin(); it != incoming.cend(); ++it)
        writeItems(db, id, it.key(), it.value(), replace ? WriteMode::Replace : WriteMode::Merge);
    for (auto it = settings.begin(); it != settings.end(); ++it)
        writeSetting(db, id, it.key(), it.value(), replace);
    const auto positions = data.value("progress").toObject();
    for (auto it = positions.begin(); it != positions.end(); ++it)
        run(db, "INSERT OR IGNORE INTO progress(profile,media_key,position) VALUES(?,?,?)", {id, it.key(), it.value().toInteger()});
    auto preference = [&](const QString &key) {
        return decode(scalar(db, "SELECT value FROM settings WHERE profile=? AND name=?", {id, key}));
    };
    return trimSearchHistory(db, id, preference("rememberSearch").toBool(true)
                               ? preference("searchHistoryLimit").toInt(searchDefault) : 0);
}

}

QJsonObject Store::exportProfile() const {
    return exportData(db_, profile_, ExportFormat::Profile);
}

QJsonArray Store::exportProfiles() const {
    Transaction transaction(db_);
    QJsonArray records;
    const auto all = profiles();
    for (auto it = all.cbegin(); it != all.cend(); ++it) {
        records.append(QJsonObject{{"id", it.key()}, {"name", it.value()},
                                   {"profile", exportData(db_, it.key(), ExportFormat::Archive)}});
    }
    transaction.commit();
    return records;
}

bool Store::restoreProfiles(const QJsonArray &records, QString *error) {
    if (error)
        error->clear();
    auto reject = [error](const QString &reason) {
        if (error)
            *error = reason;
        return false;
    };
    constexpr int maxProfiles = 1000;
    if (records.isEmpty() || records.size() > maxProfiles)
        return reject(tr("The number of profiles in the backup is invalid."));
    static const QRegularExpression identifier(R"(\A[A-Za-z0-9_-]{1,128}\z)");
    QSet<QString> seen;
    try {
        Transaction transaction(db_);
        for (const auto &value : records) {
            const auto record = value.toObject();
            const auto id = record.value("id").toString();
            if (!identifier.match(id).hasMatch() || seen.contains(id))
                return reject(tr("Missing or duplicate profile ID in the backup."));
            seen.insert(id);
            const auto data = record.value("profile").toObject();
            QMap<QString, Items> incoming;
            if (!prepareProfile(data, incoming, error))
                return false;
            const auto fresh = addProfile(record.value("name").toString());
            if (fresh.isEmpty())
                return reject(tr("Invalid profile name in the backup."));
            writeProfile(db_, fresh, data, incoming, importedSettings(data, true), true);
        }
        transaction.commit();
        return true;
    } catch (const std::exception &) {
        return reject(tr("The profiles could not be restored. Existing profiles were kept."));
    }
}

bool Store::importProfile(const QJsonObject &data, bool replace, QString *error) {
    if (error)
        error->clear();
    QMap<QString, Items> incoming;
    if (!prepareProfile(data, incoming, error))
        return false;
    auto settings = importedSettings(data, replace);
    if (replace && setting("downloadWifiOnly", false).toBool())
        settings.insert("downloadWifiOnly", true);
    auto changed = incoming.keys();
    auto preferences = settings.keys();
    try {
        Transaction transaction(db_);
        if (replace) {
            for (const auto &bucket : collections()) {
                if (!profile::portableBucket(bucket))
                    continue;
                auto &merged = incoming[bucket];
                const auto previous = items(bucket);
                for (auto entry : previous)
                    if (!profile::portableMedia(entry, bucket))
                        merged.append(entry);
                if (!changed.contains(bucket))
                    changed.append(bucket);
            }
            auto old = run(db_, "SELECT name,value FROM settings WHERE profile=?", {profile_});
            QStringList oldKeys;
            while (old.next()) {
                const auto name = old.value(0).toString();
                const bool signal = std::any_of(profile_signals::ledgers.begin(), profile_signals::ledgers.end(),
                    [&](const auto *ledger) { return name == QLatin1String(ledger->name); });
                if (signal || profile::portableSetting(name, decode(old.value(1))))
                    oldKeys.append(name);
            }
            for (const auto &key : oldKeys) {
                run(db_, "DELETE FROM settings WHERE profile=? AND name=?", {profile_, key});
                if (!preferences.contains(key))
                    preferences.append(key);
            }
            run(db_, "DELETE FROM progress WHERE profile=? AND portable=1 AND (media_key LIKE '0:%' OR media_key LIKE '1:%')", {profile_});
        }
        if (writeProfile(db_, profile_, data, incoming, settings, replace) && !changed.contains("searchHistory"))
            changed.append("searchHistory");
        transaction.commit();
    } catch (const std::exception &) {
        if (error)
            *error = tr("Couldn't store the backup. Existing profile data was kept.");
        return false;
    }
    for (const auto &key : preferences)
        emit settingChanged(key);
    for (const auto &bucket : changed)
        emit collectionChanged(bucket);
    return true;
}

}
