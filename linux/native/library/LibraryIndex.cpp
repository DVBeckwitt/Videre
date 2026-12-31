#include "LibraryIndex.h"
#include "MusicMetadata.h"

#include <QDataStream>
#include <QElapsedTimer>
#include <QFutureWatcher>
#include <QHash>
#include <QMap>
#include <QSet>
#include <QSocketNotifier>
#include <QTimer>
#include <QtConcurrentRun>
#include <algorithm>
#include <array>
#include <cerrno>
#include <dirent.h>
#include <limits>
#include <poll.h>
#include <sqlite3.h>
#include <stdexcept>
#include <sys/inotify.h>
#include <unistd.h>

namespace videre::library {
namespace {

class Database {
public:
    explicit Database(const QString &path)
    {
        sqlite3 *raw = nullptr;
        const int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW;
        const int status = sqlite3_open_v2(QFile::encodeName(path).constData(), &raw, flags, nullptr);
        handle.reset(raw);
        if (status != SQLITE_OK)
            fail();
        sqlite3_busy_timeout(raw, 1000);
        execute("PRAGMA foreign_keys = ON");
    }

    void initialize()
    {
        execute("PRAGMA auto_vacuum = FULL");
        execute("PRAGMA journal_mode = WAL");
        execute("CREATE TABLE IF NOT EXISTS folders(id INTEGER PRIMARY KEY, path TEXT UNIQUE NOT NULL);"
                "CREATE TABLE IF NOT EXISTS preferences(name TEXT PRIMARY KEY, value INTEGER NOT NULL);"
                "CREATE TABLE IF NOT EXISTS tracks("
                "path TEXT PRIMARY KEY, folder INTEGER NOT NULL REFERENCES folders(id) ON DELETE CASCADE,"
                "device INTEGER NOT NULL, inode INTEGER NOT NULL, bytes INTEGER NOT NULL,"
                "modified INTEGER NOT NULL, changed INTEGER NOT NULL, metadata BLOB NOT NULL) WITHOUT ROWID");
    }

    void execute(const char *sql)
    {
        if (sqlite3_exec(handle.get(), sql, nullptr, nullptr, nullptr) != SQLITE_OK)
            fail();
    }

    void truncateJournal()
    {
        if (sqlite3_wal_checkpoint_v2(handle.get(), "main", SQLITE_CHECKPOINT_TRUNCATE, nullptr, nullptr) != SQLITE_OK)
            fail();
    }

    [[noreturn]] void fail() const
    {
        throw std::runtime_error(sqlite3_errmsg(handle.get()));
    }

    std::unique_ptr<sqlite3, decltype(&sqlite3_close)> handle{nullptr, sqlite3_close};
};

class Statement {
public:
    Statement(Database &db, const char *sql) : database(db)
    {
        sqlite3_stmt *raw = nullptr;
        if (sqlite3_prepare_v2(db.handle.get(), sql, -1, &raw, nullptr) != SQLITE_OK)
            db.fail();
        statement.reset(raw);
    }

    void bind(int index, const QString &value)
    {
        const auto bytes = value.toUtf8();
        if (sqlite3_bind_text(statement.get(), index, bytes.constData(), bytes.size(), SQLITE_TRANSIENT) != SQLITE_OK)
            database.fail();
    }

    void bind(int index, qint64 value)
    {
        if (sqlite3_bind_int64(statement.get(), index, value) != SQLITE_OK)
            database.fail();
    }

    void bind(int index, const QByteArray &data)
    {
        if (sqlite3_bind_blob(statement.get(), index, data.constData(), data.size(), SQLITE_TRANSIENT) != SQLITE_OK)
            database.fail();
    }

    QString text(int column) const
    {
        return QString::fromUtf8(reinterpret_cast<const char *>(sqlite3_column_text(statement.get(), column)));
    }

    qint64 number(int column) const
    {
        return sqlite3_column_int64(statement.get(), column);
    }

    QByteArray blob(int column) const
    {
        const auto *data = static_cast<const char *>(sqlite3_column_blob(statement.get(), column));
        return QByteArray(data, sqlite3_column_bytes(statement.get(), column));
    }

    bool next()
    {
        const auto status = sqlite3_step(statement.get());
        if (status == SQLITE_ROW)
            return true;
        if (status != SQLITE_DONE)
            database.fail();
        sqlite3_reset(statement.get());
        return false;
    }

private:
    Database &database;
    std::unique_ptr<sqlite3_stmt, decltype(&sqlite3_finalize)> statement{nullptr, sqlite3_finalize};
};

QStringList readFolders(Database &database)
{
    QStringList folders;
    Statement query(database, "SELECT path FROM folders ORDER BY id");
    while (query.next())
        folders.append(query.text(0));
    return folders;
}

bool upgradeEmptyIndex(Database &database)
{
    {
        Statement mode(database, "PRAGMA auto_vacuum");
        if (!mode.next() || mode.number(0) != 0)
            return false;
    }
    database.execute("VACUUM");
    return true;
}

constexpr quint8 utf16MetadataVersion = 2;
constexpr quint8 legacyUtf8MetadataVersion = 3;
constexpr quint8 metadataVersion = 4;

auto textFields(auto &track)
{
    return std::array{&track.title, &track.artist, &track.album, &track.albumArtist, &track.genre, &track.date,
                      &track.titleSort, &track.artistSort, &track.albumSort, &track.albumArtistSort,
                      &track.releaseType, &track.codec};
}

QByteArray encodeMetadata(const Track &track)
{
    QByteArray data;
    QDataStream stream(&data, QIODevice::WriteOnly);
    stream.setVersion(QDataStream::Qt_6_0);
    stream << metadataVersion;
    for (const auto *value : textFields(track))
        stream << value->toUtf8();
    stream << quint16(track.trackNumber) << quint16(track.trackTotal) << quint16(track.discNumber)
           << quint16(track.discTotal) << track.sampleRateHz << track.bitrateBps << track.channels
           << track.durationMs << track.embeddedArt << track.isExplicit;
    for (const auto &level : {track.trackGainDb, track.albumGainDb, track.trackPeak, track.albumPeak}) {
        stream << level.has_value();
        if (level)
            stream << *level;
    }
    return data;
}

bool decodeMetadata(const QByteArray &data, const QString &path, Track &track)
{
    QDataStream stream(data);
    stream.setVersion(QDataStream::Qt_6_0);
    quint8 version = 0;
    stream >> version;
    if (version != metadataVersion && version != legacyUtf8MetadataVersion && version != utf16MetadataVersion)
        return false;
    if (version != metadataVersion && path.endsWith(".mp3", Qt::CaseInsensitive))
        return false;
    if (version == utf16MetadataVersion) {
        // Older MP4 metadata did not distinguish the iTunes advisory from a star rating.
        const auto suffix = QFileInfo(path).suffix().toLower();
        if (suffix == "m4a" || suffix == "m4b" || suffix == "alac")
            return false;
    }
    for (auto *value : textFields(track)) {
        if (version == utf16MetadataVersion) {
            stream >> *value;
        } else {
            QByteArray utf8;
            stream >> utf8;
            if (!utf8.isValidUtf8() || utf8.contains('\0'))
                return false;
            *value = QString::fromUtf8(utf8);
        }
    }
    if (version == metadataVersion) {
        quint16 trackNumber = 0, trackTotal = 0, discNumber = 0, discTotal = 0;
        stream >> trackNumber >> trackTotal >> discNumber >> discTotal;
        track.trackNumber = trackNumber;
        track.trackTotal = trackTotal;
        track.discNumber = discNumber;
        track.discTotal = discTotal;
    } else {
        stream >> track.trackNumber >> track.discNumber;
        if (track.trackNumber || track.discNumber)
            return false;
    }
    if (!validPosition(track.trackNumber, track.trackTotal) || !validPosition(track.discNumber, track.discTotal))
        return false;
    stream >> track.sampleRateHz >> track.bitrateBps >> track.channels >> track.durationMs >> track.embeddedArt
           >> track.isExplicit;
    for (auto *level : {&track.trackGainDb, &track.albumGainDb, &track.trackPeak, &track.albumPeak}) {
        bool present = false;
        stream >> present;
        if (present)
            stream >> level->emplace();
    }
    return stream.status() == QDataStream::Ok && stream.atEnd() && !track.title.isEmpty();
}

struct CachedFile {
    QString root;
    FileRevision revision;
    QByteArray metadata;
};

bool inDirectory(const QString &path, const QString &directory)
{
    return !directory.isEmpty() && path.startsWith(directory)
        && (path.size() == directory.size() || directory == "/" || path.at(directory.size()) == u'/');
}

QHash<QString, CachedFile> readCache(Database &database, const QString &privateDirectory, QStringList &deletions)
{
    QHash<QString, CachedFile> cache;
    Statement rows(database, "SELECT t.path,f.path,device,inode,bytes,modified,changed,metadata "
                             "FROM tracks t JOIN folders f ON f.id=t.folder");
    while (rows.next()) {
        const auto path = rows.text(0);
        if (inDirectory(path, privateDirectory)) {
            deletions.append(path);
            continue;
        }
        const FileRevision revision{quint64(rows.number(2)), quint64(rows.number(3)), rows.number(4),
                                    rows.number(5), rows.number(6)};
        cache.insert(path, CachedFile{rows.text(1), revision, rows.blob(7)});
    }
    return cache;
}

struct Scan {
    Tracks tracks;
    QStringList collections;
    QStringList directories;
    QList<MoveCandidate> moves;
    ScanReport report;
    QString error;
};

struct Changes {
    QList<qsizetype> updates;
    QStringList deletions;
};

void writeCache(Database &db, const QStringList &folders, const Scan &scan,
                Changes &changes, const QPromise<Scan> &promise)
{
    if (changes.updates.isEmpty() && changes.deletions.isEmpty())
        return;
    std::sort(changes.updates.begin(), changes.updates.end(), [&scan](qsizetype left, qsizetype right) {
        return scan.tracks.at(left).path < scan.tracks.at(right).path;
    });
    db.execute("BEGIN IMMEDIATE");
    if (readFolders(db) != folders)
        return;
    Statement erase(db, "DELETE FROM tracks WHERE path=?");
    for (const auto &path : changes.deletions) {
        if (promise.isCanceled())
            return;
        erase.bind(1, path);
        erase.next();
    }
    Statement upsert(db, "INSERT OR REPLACE INTO tracks(path,folder,device,inode,bytes,modified,changed,metadata) "
                         "VALUES(?,(SELECT id FROM folders WHERE path=?),?,?,?,?,?,?)");
    for (qsizetype index : changes.updates) {
        if (promise.isCanceled())
            return;
        const Track &track = scan.tracks.at(index);
        upsert.bind(1, track.path);
        upsert.bind(2, track.root);
        upsert.bind(3, qint64(track.revision.device));
        upsert.bind(4, qint64(track.revision.inode));
        upsert.bind(5, track.revision.bytes);
        upsert.bind(6, track.revision.modifiedNs);
        upsert.bind(7, track.revision.changedNs);
        upsert.bind(8, encodeMetadata(track));
        upsert.next();
    }
    if (!promise.isCanceled())
        db.execute("COMMIT");
}

bool isCollectionFile(const QString &name)
{
    static const QSet<QString> extensions{"cue", "m3u", "m3u8", "pls"};
    return extensions.contains(name.section(u'.', -1).toLower());
}

bool validDirectory(const QString &path)
{
    const QFileInfo info(path);
    return info.isAbsolute() && !path.contains(QChar::Null) && !path.contains(u'\r') && !path.contains(u'\n')
        && info.isDir() && info.canonicalFilePath() == path;
}

int coverPriority(const QString &name)
{
    static const QStringList stems{"cover", "folder", "album", "front"};
    static const QStringList extensions{"jpg", "jpeg", "png", "webp"};
    const auto stem = stems.indexOf(name.section(u'.', 0, -2).toLower());
    if (stem < 0)
        return -1;
    const auto extension = extensions.indexOf(name.section(u'.', -1).toLower());
    return extension < 0 ? -1 : int(stem * extensions.size() + extension);
}

void recordFailure(ScanReport &report, const QString &path, const QString &reason)
{
    ++report.invalid;
    constexpr qsizetype maxFailureDetails = 100;
    if (report.failures.size() < maxFailureDetails)
        report.failures.append(path + QStringLiteral(": ") + reason);
}

void detectMoves(Scan &scan, const QHash<QString, CachedFile> &missing)
{
    if (missing.isEmpty())
        return;
    using FileId = std::pair<quint64, quint64>;
    QHash<FileId, const Track *> available;
    for (const Track &track : std::as_const(scan.tracks)) {
        const FileId id{track.revision.device, track.revision.inode};
        available.insert(id, available.contains(id) ? nullptr : &track);
    }
    QSet<FileId> ambiguous;
    QHash<FileId, QString> previous;
    for (auto item = missing.cbegin(); item != missing.cend(); ++item) {
        const auto &revision = item->revision;
        const FileId id{revision.device, revision.inode};
        if (previous.contains(id))
            ambiguous.insert(id);
        previous.insert(id, item.key());
    }
    for (auto item = previous.cbegin(); item != previous.cend(); ++item) {
        const auto *track = available.value(item.key());
        if (!track || ambiguous.contains(item.key()))
            continue;
        const auto &old = *missing.constFind(item.value());
        if (track->root != old.root || track->revision.bytes != old.revision.bytes
            || track->revision.modifiedNs != old.revision.modifiedNs)
            continue;
        struct stat status {};
        if (::lstat(QFile::encodeName(item.value()).constData(), &status) != 0 && errno == ENOENT)
            scan.moves.append({item.value(), track->path});
    }
}

constexpr uint32_t directoryEvents = IN_ONLYDIR | IN_DONT_FOLLOW | IN_CREATE | IN_DELETE | IN_MOVED_FROM
    | IN_MOVED_TO | IN_MOVE_SELF | IN_DELETE_SELF | IN_CLOSE_WRITE | IN_ATTRIB;

class ScanWatches {
    Q_DISABLE_COPY(ScanWatches)
public:
    explicit ScanWatches(const QHash<QString, int> &existing) : existing(existing) {}
    ~ScanWatches() { release(); }

    bool release()
    {
        if (descriptor < 0)
            return false;
        ::close(descriptor);
        descriptor = -1;
        failed = true;
        return true;
    }

    void watch(const QString &path)
    {
        if (failed || existing.contains(path))
            return;
        if (descriptor < 0)
            descriptor = ::inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
        if (descriptor < 0 || ::inotify_add_watch(descriptor, QFile::encodeName(path).constData(), directoryEvents) < 0)
            failed = true;
    }

    bool changed(bool installed) const
    {
        if (failed && installed)
            return true;
        if (descriptor < 0)
            return false;
        pollfd pending{descriptor, POLLIN, 0};
        return ::poll(&pending, 1, 0) != 0;
    }

private:
    const QHash<QString, int> existing;
    int descriptor = -1;
    bool failed = false;
};

class Scanner {
public:
    Scanner(QPromise<Scan> &promise, const QString &privateDirectory, ScanWatches *watches)
        : promise(promise), privateDirectory(privateDirectory), watches(watches) {}

    void run(const QString &databasePath, const QStringList &folders, bool force)
    {
        QElapsedTimer timer;
        timer.start();
        promise.setProgressRange(0, std::numeric_limits<int>::max());
        try {
            Database db(databasePath);
            cache = readCache(db, privateDirectory, changes.deletions);
            scan.tracks.reserve(cache.size());
            for (const QString &root : folders) {
                if (inDirectory(root, privateDirectory))
                    continue;
                QStringList pending{root};
                while (!pending.isEmpty()) {
                    if (promise.isCanceled())
                        return;
                    const QString path = pending.takeLast();
                    if (visited.contains(path))
                        continue;
                    if (scanDirectory(root, path, pending, force)) {
                        visited.insert(path);
                        scan.directories.append(path);
                    } else {
                        failedRoots.insert(root);
                        scan.report.unavailableFolders.append(path);
                    }
                }
            }
            if (promise.isCanceled())
                return;
            detectMoves(scan, cache);
            for (auto item = cache.cbegin(); item != cache.cend(); ++item) {
                if (!failedRoots.contains(item->root))
                    changes.deletions.append(item.key());
            }
            writeCache(db, folders, scan, changes, promise);
            std::sort(scan.tracks.begin(), scan.tracks.end(), [](const Track &a, const Track &b) {
                return a.path < b.path;
            });
            scan.collections.sort();
        } catch (const std::exception &exception) {
            scan.error = QString::fromUtf8(exception.what());
        }
        scan.report.elapsedMs = timer.elapsed();
        if (!promise.isCanceled())
            promise.addResult(std::move(scan));
    }

private:
    struct CloseDirectory {
        void operator()(DIR *dir) const { ::closedir(dir); }
    };

    bool scanDirectory(const QString &root, const QString &path, QStringList &pending, bool force)
    {
        if (!validDirectory(path))
            return false;
        if (watches)
            watches->watch(path);
        std::unique_ptr<DIR, CloseDirectory> directory(::opendir(QFile::encodeName(path).constData()));
        if (!directory)
            return false;
        const QDir parent(path);
        const qsizetype firstTrack = scan.tracks.size();
        QMap<int, QString> covers;
        while (!promise.isCanceled()) {
            errno = 0;
            const auto *entry = ::readdir(directory.get());
            if (!entry) {
                if (errno != 0)
                    return false;
                break;
            }
            const QByteArray nameBytes(entry->d_name);
            if (nameBytes == "." || nameBytes == "..")
                continue;
            const QString name = QFile::decodeName(nameBytes);
            if (name.contains(u'\n') || name.contains(u'\r') || QFile::encodeName(name) != nameBytes) {
                ++scan.report.skipped;
                continue;
            }
            const QString absolute = parent.filePath(name);
            if (absolute == privateDirectory) {
                ++scan.report.skipped;
                continue;
            }
            auto type = entry->d_type;
            if (type == DT_UNKNOWN) {
                const QFileInfo info(absolute);
                if (!info.isSymLink())
                    type = info.isDir() ? DT_DIR : info.isFile() ? DT_REG : DT_UNKNOWN;
            }
            if (type == DT_DIR) {
                pending.append(absolute);
                continue;
            }
            if (type != DT_REG) {
                ++scan.report.skipped;
                continue;
            }
            if (isAudioFile(absolute)) {
                inspect(root, absolute, force);
            } else if (isCollectionFile(name) && fileRevision(absolute)) {
                scan.collections.append(absolute);
            } else if (const int rank = coverPriority(name); rank >= 0) {
                covers.insert(rank, covers.contains(rank) ? QString{} : absolute);
            } else {
                ++scan.report.skipped;
            }
        }
        if (scan.tracks.size() > firstTrack) {
            for (const auto &cover : std::as_const(covers)) {
                constexpr qint64 maxCoverBytes = 8 * 1024 * 1024;
                const auto revision = fileRevision(cover);
                if (!revision || revision->bytes > maxCoverBytes)
                    continue;
                for (qsizetype i = firstTrack; i < scan.tracks.size(); ++i)
                    scan.tracks[i].coverPath = cover;
                break;
            }
        }
        return true;
    }

    void inspect(const QString &root, const QString &path, bool force)
    {
        const auto cached = cache.take(path);
        Track track;
        if (!force && cached.root == root && fileRevision(path) == cached.revision
            && decodeMetadata(cached.metadata, path, track)) {
            track.path = path;
            track.revision = cached.revision;
            ++scan.report.reused;
        } else {
            ++scan.report.inspected;
            QString reason;
            auto fresh = readMetadata(path, &reason, [this] { return promise.isCanceled(); });
            if (!fresh) {
                if (!cached.root.isEmpty())
                    changes.deletions.append(path);
                recordFailure(scan.report, path, reason.isEmpty() ? QStringLiteral("Unreadable or changed audio") : reason);
                return;
            }
            track = std::move(*fresh);
            changes.updates.append(scan.tracks.size());
        }
        track.root = root;
        scan.tracks.append(std::move(track));
        promise.setProgressValue(scan.report.inspected + scan.report.reused);
    }

    QPromise<Scan> &promise;
    QString privateDirectory;
    ScanWatches *watches;
    Scan scan;
    QHash<QString, CachedFile> cache;
    QSet<QString> failedRoots;
    QSet<QString> visited;
    Changes changes;
};

void scanFolders(QPromise<Scan> &promise, const QString &databasePath, const QStringList &folders,
                 const QString &privateDirectory, bool force, ScanWatches *watches)
{
    Scanner(promise, privateDirectory, watches).run(databasePath, folders, force);
}

class DirectoryMonitor {
public:
    explicit DirectoryMonitor(LibraryIndex &index) : index(index) {}

    ~DirectoryMonitor() { clear(); }

    void clear()
    {
        notifier.reset();
        if (descriptor >= 0)
            ::close(descriptor);
        descriptor = -1;
        watches.clear();
        filters.clear();
    }

    std::unique_ptr<ScanWatches> prepare() const
    {
        auto covered = watches;
        if (!filters.isEmpty())
            covered.removeIf([&](auto item) { return filters.contains(item.value()); });
        return std::make_unique<ScanWatches>(covered);
    }

    bool update(const QStringList &directories, const QStringList &folders, ScanWatches *initial = nullptr)
    {
        if (folders.isEmpty()) {
            clear();
            return false;
        }
        if (descriptor < 0) {
            descriptor = ::inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
            if (descriptor < 0 && errno == EMFILE && initial && initial->release())
                descriptor = ::inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
            if (descriptor < 0) {
                emit index.error(QStringLiteral("Could not start music folder monitoring."));
                return false;
            }
            notifier = std::make_unique<QSocketNotifier>(descriptor, QSocketNotifier::Read);
            QObject::connect(notifier.get(), &QSocketNotifier::activated, &index, [this] { processEvents(); });
        }
        const QSet<QString> current(directories.begin(), directories.end());
        QHash<QString, QSet<QByteArray>> missing;
        for (const auto &folder : folders) {
            if (current.contains(folder))
                continue;
            QFileInfo child(folder);
            while (child.isAbsolute() && !child.isRoot()) {
                const auto parent = child.absolutePath();
                if (current.contains(parent))
                    break;
                if (validDirectory(parent)) {
                    missing[parent].insert(QFile::encodeName(child.fileName()));
                    break;
                }
                child.setFile(parent);
            }
        }
        for (auto it = watches.cbegin(); it != watches.cend();) {
            if (!current.contains(it.key()) && !missing.contains(it.key())) {
                ::inotify_rm_watch(descriptor, it.value());
                it = watches.erase(it);
            } else {
                ++it;
            }
        }
        int failed = 0;
        auto watch = [&](const QString &path) {
            if (const auto it = watches.constFind(path); it != watches.cend())
                return it.value();
            const auto name = QFile::encodeName(path);
            int id = ::inotify_add_watch(descriptor, name.constData(), directoryEvents);
            if (id < 0 && errno == ENOSPC && initial && initial->release())
                id = ::inotify_add_watch(descriptor, name.constData(), directoryEvents);
            if (id < 0)
                ++failed;
            else
                watches.insert(path, id);
            return id;
        };
        const auto prior = watches.size();
        for (const auto &path : directories)
            watch(path);
        const bool added = watches.size() > prior;
        QHash<int, QSet<QByteArray>> nextFilters;
        bool restored = false;
        for (auto it = missing.cbegin(); it != missing.cend(); ++it) {
            const auto id = watch(it.key());
            if (id < 0)
                continue;
            nextFilters.insert(id, it.value());
            const auto previous = filters.value(id);
            for (const auto &name : it.value()) {
                if (!initial || previous.contains(name))
                    continue;
                const auto path = QDir(it.key()).filePath(QFile::decodeName(name));
                if (validDirectory(path) && ::access(QFile::encodeName(path).constData(), R_OK | X_OK) == 0)
                    restored = true;
            }
        }
        filters = std::move(nextFilters);
        if (failed)
            emit index.error(QStringLiteral("Unable to monitor %1 music folders. Refresh manually.").arg(failed));
        return restored || (initial && initial->changed(added));
    }

private:
    void processEvents()
    {
        bool changed = false;
        bool rebind = false;
        alignas(inotify_event) std::array<char, 16 * 1024> buffer;
        for (;;) {
            const ssize_t count = ::read(descriptor, buffer.data(), buffer.size());
            if (count < 0 && errno == EINTR)
                continue;
            if (count <= 0) {
                if (count < 0 && errno != EAGAIN)
                    emit index.error(QStringLiteral("Could not read music folder changes."));
                break;
            }
            for (ssize_t offset = 0; offset < count;) {
                const auto *event = reinterpret_cast<const inotify_event *>(buffer.data() + offset);
                offset += sizeof(inotify_event) + event->len;
                if (event->mask & IN_IGNORED) {
                    filters.remove(event->wd);
                    watches.removeIf([&](auto item) { return item.value() == event->wd; });
                    continue;
                }
                if (const auto it = filters.constFind(event->wd); it != filters.cend() && event->len) {
                    if (it->contains(QByteArray(event->name)))
                        changed = true;
                    continue;
                }
                if (event->mask & (IN_MOVE_SELF | IN_Q_OVERFLOW))
                    rebind = true;
                if ((event->mask & (IN_ISDIR | IN_Q_OVERFLOW | IN_DELETE_SELF | IN_MOVE_SELF | IN_UNMOUNT)) != 0) {
                    changed = true;
                } else if (event->len) {
                    const auto name = QFile::decodeName(event->name);
                    if (isAudioFile(name) || isCollectionFile(name) || coverPriority(name) >= 0)
                        changed = true;
                }
            }
        }
        if (rebind) {
            for (int id : std::as_const(watches))
                ::inotify_rm_watch(descriptor, id);
            watches.clear();
            filters.clear();
        }
        if (changed)
            index.refresh();
    }

    LibraryIndex &index;
    int descriptor = -1;
    QHash<QString, int> watches;
    QHash<int, QSet<QByteArray>> filters;
    std::unique_ptr<QSocketNotifier> notifier;
};
}

class LibraryIndex::State {
public:
    explicit State(LibraryIndex &owner) : owner(owner), monitor(owner)
    {
        QObject::connect(&worker, &QFutureWatcher<Scan>::finished, &owner, [this] { finished(); });
        QObject::connect(&worker, &QFutureWatcher<Scan>::progressValueChanged, &owner, [this](int count) {
            if (!aborted)
                emit this->owner.progress(count);
        });
    }

    ~State()
    {
        worker.cancel();
        worker.waitForFinished();
    }

    void open(const QString &directory)
    {
        if (!QDir::isAbsolutePath(directory) || !QDir().mkpath(directory)) {
            startupError = QStringLiteral("The music library storage folder is unavailable.");
            return;
        }
        databasePath = QDir(directory).filePath("music-index.sqlite3");
        try {
            auto connection = std::make_unique<Database>(databasePath);
            connection->initialize();
            folders = readFolders(*connection);
            if (folders.isEmpty() && upgradeEmptyIndex(*connection))
                connection->truncateJournal();
            Statement preference(*connection, "SELECT value FROM preferences WHERE name='automaticScan'");
            automatic = preference.next() && preference.number(0) != 0;
            database = std::move(connection);
        } catch (const std::exception &exception) {
            startupError = QString::fromUtf8(exception.what());
        }
    }

    template<class Value>
    bool save(const char *sql, const Value &value)
    {
        if (!database) {
            emit owner.error(startupError);
            return false;
        }
        try {
            Statement request(*database, sql);
            request.bind(1, value);
            request.next();
            return true;
        } catch (const std::exception &exception) {
            emit owner.error(QString::fromUtf8(exception.what()));
            return false;
        }
    }

    void reclaimEmptyIndex()
    {
        if (!database || !folders.isEmpty() || active)
            return;
        try {
            upgradeEmptyIndex(*database);
            database->truncateJournal();
        } catch (const std::exception &exception) {
            emit owner.error(QString::fromUtf8(exception.what()));
        }
    }

    void begin(bool force)
    {
        aborted = false;
        pending = false;
        pendingForce = false;
        const bool starting = !active;
        active = true;
        initial = automatic ? monitor.prepare() : nullptr;
        worker.setFuture(QtConcurrent::run(scanFolders, databasePath, folders, privateDirectory, force, initial.get()));
        if (starting)
            emit owner.scanningChanged(true);
    }

    void finished()
    {
        if (!aborted && !worker.isCanceled()) {
            Scan result = worker.result();
            if (result.error.isEmpty()) {
                snapshot = std::move(result);
                if (automatic && monitor.update(snapshot.directories, folders, initial.get()))
                    pending = true;
                emit owner.changed();
            } else {
                emit owner.error(result.error);
            }
        }
        initial.reset();
        if (pending && !folders.isEmpty()) {
            begin(pendingForce);
            return;
        }
        if (aborted && automatic)
            monitor.update(snapshot.directories, folders);
        active = false;
        reclaimEmptyIndex();
        emit owner.scanningChanged(false);
    }

    LibraryIndex &owner;
    DirectoryMonitor monitor;
    std::unique_ptr<ScanWatches> initial;
    QFutureWatcher<Scan> worker;
    std::unique_ptr<Database> database;
    QString databasePath;
    QString privateDirectory;
    QString startupError;
    QStringList folders;
    Scan snapshot;
    bool automatic = false;
    bool active = false;
    bool pending = false;
    bool pendingForce = false;
    bool aborted = false;
};

LibraryIndex::LibraryIndex(const QString &dataDirectory, QObject *parent)
    : QObject(parent), state(std::make_unique<State>(*this))
{
    state->open(dataDirectory);
    if (!state->startupError.isEmpty()) {
        QTimer::singleShot(0, this, [this] { emit error(state->startupError); });
    } else if (!state->folders.isEmpty()) {
        QTimer::singleShot(0, this, [this] {
            if (!scanning() && !state->folders.isEmpty())
                refresh();
        });
    }
}

LibraryIndex::~LibraryIndex() = default;
const Tracks &LibraryIndex::tracks() const { return state->snapshot.tracks; }
QStringList LibraryIndex::folders() const { return state->folders; }
QStringList LibraryIndex::collectionFiles() const { return state->snapshot.collections; }
bool LibraryIndex::scanning() const { return state->active; }
bool LibraryIndex::automaticScan() const { return state->automatic; }
ScanReport LibraryIndex::report() const { return state->snapshot.report; }
QList<MoveCandidate> LibraryIndex::moves() const { return state->snapshot.moves; }

void LibraryIndex::setPrivateDirectory(const QString &directory)
{
    if (!directory.startsWith(u'/') || directory.contains(QChar::Null)) {
        emit error(QStringLiteral("The private storage folder must use an absolute path."));
        return;
    }
    const auto canonical = QFileInfo(directory).canonicalFilePath();
    const auto folder = canonical.isEmpty() ? QDir::cleanPath(directory) : canonical;
    if (state->privateDirectory == folder)
        return;
    state->privateDirectory = folder;
    const bool started = state->active || !state->snapshot.directories.isEmpty();
    cancel();
    const auto previous = state->folders;
    for (const auto &root : previous) {
        if (isPrivatePath(root)) {
            state->folders.removeAll(root);
            state->save("DELETE FROM folders WHERE path=?", root);
        }
    }
    if (previous != state->folders) {
        state->reclaimEmptyIndex();
        emit foldersChanged();
    }
    if (started) {
        state->monitor.clear();
        state->snapshot = {};
        emit changed();
        refresh();
    }
}

bool LibraryIndex::isPrivatePath(const QString &path) const
{
    return inDirectory(path, state->privateDirectory);
}

void LibraryIndex::addFolder(const QString &path)
{
    const QString folder = QDir::cleanPath(path);
    if (isPrivatePath(folder) || !validDirectory(folder)) {
        emit error(QStringLiteral("Choose an available local music folder."));
        return;
    }
    if (!state->folders.contains(folder)) {
        if (!state->save("INSERT INTO folders(path) VALUES(?)", folder))
            return;
        state->folders.append(folder);
        cancel();
        emit foldersChanged();
    }
    refresh();
}

void LibraryIndex::removeFolder(const QString &path)
{
    const QString folder = QDir::cleanPath(path);
    if (!state->folders.contains(folder) || !state->save("DELETE FROM folders WHERE path=?", folder))
        return;
    cancel();
    state->folders.removeAll(folder);
    state->reclaimEmptyIndex();
    state->snapshot.directories.removeIf([&](const QString &path) {
        return std::none_of(state->folders.cbegin(), state->folders.cend(),
                            [&](const QString &root) { return inDirectory(path, root); });
    });
    if (state->automatic)
        state->monitor.update(state->snapshot.directories, state->folders);
    state->snapshot.collections.clear();
    state->snapshot.moves.clear();
    state->snapshot.report = {};
    state->snapshot.tracks.removeIf([&](const Track &track) { return track.root == folder; });
    emit foldersChanged();
    emit changed();
    if (!state->folders.isEmpty())
        refresh();
}

void LibraryIndex::setAutomaticScan(bool enabled)
{
    if (enabled == state->automatic)
        return;
    if (!state->save("INSERT OR REPLACE INTO preferences(name,value) VALUES('automaticScan',?)", int(enabled)))
        return;
    state->automatic = enabled;
    if (enabled) {
        state->monitor.update(state->snapshot.directories, state->folders);
        refresh();
    } else {
        state->monitor.clear();
    }
    emit foldersChanged();
}

void LibraryIndex::refresh(bool force)
{
    if (state->folders.isEmpty())
        return;
    if (state->active) {
        state->pending = true;
        state->pendingForce |= force;
        return;
    }
    state->begin(force);
}

void LibraryIndex::cancel()
{
    if (!state->active)
        return;
    state->pending = false;
    state->pendingForce = false;
    state->aborted = true;
    state->worker.cancel();
}

}
