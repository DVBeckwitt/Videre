#include "podcast_store.h"

#include "core/store.h"
#include "podcasts.h"

#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QSqlQuery>
#include <QUuid>

namespace videre::podcasts {
namespace {

QString address(const QUrl &url) { return url.toString(QUrl::FullyEncoded); }

const Episode *latestPublished(const Feed &feed) {
    const Episode *latest = nullptr;
    for (const auto &entry : feed.episodes)
        if (entry.published.isValid() && entry.published <= feed.show.updated &&
            (!latest || latest->published < entry.published))
            latest = &entry;
    return latest;
}

QByteArray serialize(const QList<Transcript> &transcripts) {
    QJsonArray list;
    for (const auto &source : transcripts)
        list.append(
            QJsonObject{{"url", address(source.url)}, {"type", source.mime}, {"language", source.language}});
    return QJsonDocument(list).toJson(QJsonDocument::Compact);
}

Episode readEpisode(const QSqlQuery &query) {
    Episode episode;
    episode.id = query.value("id").toString();
    episode.title = query.value("title").toString();
    episode.description = query.value("description").toString();
    episode.media = publisherUrl(QUrl(query.value("media").toString(), QUrl::StrictMode));
    episode.mime = query.value("mime").toString();
    episode.seconds = query.value("seconds").toInt();
    episode.published = QDateTime::fromString(query.value("published").toString(), Qt::ISODate);
    const auto list = QJsonDocument::fromJson(query.value("transcripts").toByteArray()).array();
    for (const auto &entry : list) {
        const auto value = entry.toObject();
        const auto url = publisherUrl(QUrl(value.value("url").toString(), QUrl::StrictMode));
        if (!url.isEmpty())
            episode.transcripts.append({url, value.value("type").toString(), value.value("language").toString()});
    }
    return episode;
}

}

MediaItem toItem(const Episode &episode, const QString &show) {
    MediaItem item;
    item.id = episode.id;
    item.title = episode.title;
    item.author = show;
    item.album = show;
    item.kind = Kind::Episode;
    item.url = episode.media;
    item.durationMs = episode.seconds * 1000LL;
    item.description = episode.description;
    const auto timeline = QCryptographicHash::hash(episode.id.toUtf8() + '\n' + episode.media.toEncoded(),
                                                   QCryptographicHash::Sha256);
    item.extra.insert("syncTimelineId", QString::fromLatin1(timeline.toHex()));
    item.extra.insert("mime", episode.mime);
    item.extra.insert("published", episode.published.toString(Qt::ISODate));
    return item;
}

PodcastStore::PodcastStore(const QString &directory, Access access) {
    const QString path = QDir(directory).filePath("podcasts.sqlite3");
    if (directory.isEmpty() || !QFileInfo(directory).isDir() || QFileInfo(directory).isSymLink() ||
        QFileInfo(path).isSymLink())
        return;
    db_ = QSqlDatabase::addDatabase("QSQLITE", QUuid::createUuid().toString());
    db_.setDatabaseName(path);
    if (access == Access::ReadOnly) {
        db_.setConnectOptions("QSQLITE_OPEN_READONLY");
        ready_ = db_.open();
        return;
    }
    if (!db_.open() || !QFile::setPermissions(path, QFileDevice::ReadOwner | QFileDevice::WriteOwner))
        return;
    QSqlQuery query(db_);
    ready_ = query.exec("PRAGMA foreign_keys=ON") &&
             query.exec("CREATE TABLE IF NOT EXISTS shows ("
                        "showId INTEGER PRIMARY KEY, url TEXT UNIQUE NOT NULL, title TEXT NOT NULL, author TEXT,"
                        "description TEXT, updated INTEGER NOT NULL, refresh INTEGER NOT NULL)") &&
             query.exec("CREATE TABLE IF NOT EXISTS automatic_downloads ("
                        "showId INTEGER PRIMARY KEY REFERENCES shows ON DELETE CASCADE,"
                        "latestPublished TEXT NOT NULL)") &&
             query.exec("CREATE TABLE IF NOT EXISTS refresh_retries ("
                        "showId INTEGER PRIMARY KEY REFERENCES shows ON DELETE CASCADE,"
                        "retryAfter INTEGER NOT NULL, failures INTEGER NOT NULL)") &&
             query.exec("CREATE TRIGGER IF NOT EXISTS clear_refresh_retry "
                        "AFTER UPDATE OF updated,refresh ON shows BEGIN "
                        "DELETE FROM refresh_retries WHERE showId=NEW.showId; END") &&
             query.exec("CREATE TABLE IF NOT EXISTS episodes ("
                        "id TEXT PRIMARY KEY, showId INTEGER NOT NULL REFERENCES shows ON DELETE CASCADE,"
                        "title TEXT NOT NULL, description TEXT, media TEXT NOT NULL, mime TEXT NOT NULL,"
                        "published TEXT, seconds INTEGER, transcripts BLOB)") &&
             query.exec("CREATE INDEX IF NOT EXISTS episodes_by_show ON episodes(showId)");
}

PodcastStore::~PodcastStore() {
    const QString name = db_.connectionName();
    db_ = {};
    if (!name.isEmpty())
        QSqlDatabase::removeDatabase(name);
}

bool PodcastStore::ready() const { return ready_; }

QList<Subscription> PodcastStore::subscriptions() const {
    QList<Subscription> shows;
    if (!ready_)
        return shows;
    QSqlQuery query(db_);
    if (!query.exec("SELECT url,title,author,description,updated,refresh,retryAfter,failures,"
                    "automatic_downloads.showId IS NOT NULL FROM shows "
                    "LEFT JOIN refresh_retries USING(showId) LEFT JOIN automatic_downloads USING(showId) "
                    "ORDER BY title COLLATE NOCASE"))
        return shows;
    while (query.next()) {
        const auto url = publisherUrl(QUrl(query.value(0).toString(), QUrl::StrictMode));
        if (url.isEmpty())
            continue;
        const auto retry = query.value(6);
        shows.append({url, query.value(1).toString(), query.value(2).toString(), query.value(3).toString(),
                      QDateTime::fromSecsSinceEpoch(query.value(4).toLongLong()).toUTC(), query.value(5).toInt(),
                      retry.isNull() ? QDateTime() : QDateTime::fromSecsSinceEpoch(retry.toLongLong()).toUTC(),
                      query.value(7).toInt(), query.value(8).toBool()});
    }
    return shows;
}

QList<Episode> PodcastStore::episodes(const QUrl &show) const {
    QList<Episode> episodes;
    if (!ready_)
        return episodes;
    QSqlQuery query(db_);
    query.prepare("SELECT * FROM episodes WHERE showId=(SELECT showId FROM shows WHERE url=?) ORDER BY rowid");
    query.addBindValue(address(show));
    if (!query.exec())
        return episodes;
    while (query.next()) {
        auto episode = readEpisode(query);
        if (!episode.media.isEmpty())
            episodes.append(std::move(episode));
    }
    return episodes;
}

std::optional<MediaItem> PodcastStore::find(const QString &episodeId) const {
    if (!ready_)
        return {};
    QSqlQuery query(db_);
    query.prepare("SELECT episodes.*,shows.title AS showTitle FROM episodes JOIN shows USING(showId) WHERE id=?");
    query.addBindValue(episodeId);
    if (!query.exec() || !query.next())
        return {};
    const auto episode = readEpisode(query);
    if (episode.media.isEmpty())
        return {};
    return toItem(episode, query.value("showTitle").toString());
}

bool PodcastStore::replace(const Feed &feed) {
    const auto &show = feed.show;
    QSqlQuery query(db_);
    query.prepare("INSERT INTO shows(url,title,author,description,updated,refresh) VALUES(?,?,?,?,?,?) "
                  "ON CONFLICT(url) DO UPDATE SET title=excluded.title,author=excluded.author,"
                  "description=excluded.description,updated=excluded.updated");
    query.addBindValue(address(show.url));
    query.addBindValue(show.title);
    query.addBindValue(show.author);
    query.addBindValue(show.description);
    query.addBindValue(show.updated.toSecsSinceEpoch());
    query.addBindValue(show.refreshMinutes);
    if (!query.exec())
        return false;
    query.prepare("SELECT showId FROM shows WHERE url=?");
    query.addBindValue(address(show.url));
    if (!query.exec() || !query.next())
        return false;
    const auto id = query.value(0);
    query.prepare("DELETE FROM episodes WHERE showId=?");
    query.addBindValue(id);
    if (!query.exec())
        return false;
    query.prepare("INSERT INTO episodes(id,showId,title,description,media,mime,published,seconds,transcripts) "
                  "VALUES(?,?,?,?,?,?,?,?,?)");
    for (const auto &episode : feed.episodes) {
        if (episode.id.isEmpty() || publisherUrl(episode.media).isEmpty())
            return false;
        query.bindValue(0, episode.id);
        query.bindValue(1, id);
        query.bindValue(2, episode.title);
        query.bindValue(3, episode.description);
        query.bindValue(4, address(episode.media));
        query.bindValue(5, episode.mime);
        query.bindValue(6, episode.published.toString(Qt::ISODate));
        query.bindValue(7, episode.seconds);
        query.bindValue(8, serialize(episode.transcripts));
        if (!query.exec())
            return false;
    }
    if (const auto *latest = latestPublished(feed)) {
        const auto date = latest->published.toUTC().toString(Qt::ISODate);
        query.prepare("UPDATE automatic_downloads SET latestPublished=? WHERE showId=? AND latestPublished<?");
        query.addBindValue(date);
        query.addBindValue(id);
        query.addBindValue(date);
        if (!query.exec())
            return false;
    }
    return true;
}

bool PodcastStore::save(const Feed &feed) {
    if (!ready_ || !feed.error.isEmpty() || feed.show.title.isEmpty() || publisherUrl(feed.show.url).isEmpty() ||
        feed.episodes.size() > maxEpisodes || !db_.transaction())
        return false;
    if (replace(feed) && db_.commit())
        return true;
    db_.rollback();
    return false;
}

bool PodcastStore::unsubscribe(const QUrl &url) {
    if (!ready_)
        return false;
    QSqlQuery query(db_);
    query.prepare("DELETE FROM shows WHERE url=?");
    query.addBindValue(address(url));
    return query.exec() && query.numRowsAffected() == 1;
}

bool PodcastStore::setRefresh(const QUrl &url, int minutes) {
    if (!ready_ || (minutes != 0 && !scheduled(minutes)))
        return false;
    QSqlQuery query(db_);
    query.prepare("UPDATE shows SET refresh=? WHERE url=?");
    query.addBindValue(minutes);
    query.addBindValue(address(url));
    return query.exec() && query.numRowsAffected() == 1;
}

bool PodcastStore::setDownloadLatest(const QUrl &url, bool enabled) {
    if (!ready_)
        return false;
    QSqlQuery query(db_);
    if (enabled) {
        query.prepare("INSERT INTO automatic_downloads(showId,latestPublished) "
                      "SELECT showId,COALESCE(MAX(CASE WHEN published<=? THEN published END),'') "
                      "FROM shows LEFT JOIN episodes USING(showId) WHERE url=? GROUP BY showId");
        query.addBindValue(QDateTime::currentDateTimeUtc().toString(Qt::ISODate));
        query.addBindValue(address(url));
    } else {
        query.prepare("DELETE FROM automatic_downloads WHERE showId=(SELECT showId FROM shows WHERE url=?)");
        query.addBindValue(address(url));
    }
    return query.exec() && query.numRowsAffected() == 1;
}

std::optional<MediaItem> PodcastStore::latestDownload(const Feed &feed) const {
    if (!ready_ || !feed.error.isEmpty())
        return {};
    const auto *latest = latestPublished(feed);
    if (!latest)
        return {};
    QSqlQuery query(db_);
    const auto date = latest->published.toUTC().toString(Qt::ISODate);
    query.prepare("SELECT 1 FROM shows JOIN automatic_downloads USING(showId) "
                  "WHERE url=? AND latestPublished<? AND NOT EXISTS("
                  "SELECT 1 FROM episodes WHERE id=? AND (published IS NULL OR published<>?))");
    query.addBindValue(address(feed.show.url));
    query.addBindValue(date);
    query.addBindValue(latest->id);
    query.addBindValue(date);
    if (!query.exec() || !query.next())
        return {};
    return toItem(*latest, feed.show.title);
}

bool PodcastStore::deferRefresh(const Subscription &show, QDateTime now, RefreshResult result) {
    if (!ready_ || !now.isValid() || !show.nextRefreshAt().isValid())
        return false;
    constexpr int maximumFailures = 8;
    int failures = std::clamp(show.refreshFailures, 0, maximumFailures);
    int delay = show.refreshMinutes;
    if (result == RefreshResult::Failed) {
        failures = std::min(maximumFailures, failures + 1);
        delay = std::min(delay, refreshIntervals.front() << (failures - 1));
    }
    QSqlQuery query(db_);
    query.prepare("INSERT INTO refresh_retries(showId,retryAfter,failures) "
                  "SELECT showId,?,? FROM shows WHERE url=? AND refresh=? "
                  "ON CONFLICT(showId) DO UPDATE SET retryAfter=excluded.retryAfter,failures=excluded.failures");
    query.addBindValue(now.addSecs(delay * 60).toSecsSinceEpoch());
    query.addBindValue(failures);
    query.addBindValue(address(show.url));
    query.addBindValue(show.refreshMinutes);
    return query.exec() && query.numRowsAffected() == 1;
}

}

namespace videre {

std::optional<MediaItem> podcastEpisode(const Store &store, const QString &id) {
    const auto directory = store.profileDir();
    if (!QDir(directory).exists("podcasts.sqlite3"))
        return {};
    return podcasts::PodcastStore(directory, podcasts::PodcastStore::Access::ReadOnly).find(id);
}

}
