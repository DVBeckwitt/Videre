#include "VideoPairings.h"

#include "FileRevision.h"
#include <QRegularExpression>
#include <limits.h>
#include <memory>
#include <sqlite3.h>
#include <stdexcept>

namespace videre::library {
namespace {

using Connection = std::unique_ptr<sqlite3, decltype(&sqlite3_close)>;
using Statement = std::unique_ptr<sqlite3_stmt, decltype(&sqlite3_finalize)>;

enum class Access { Read, Update, Create };

void validateId(const QString &id)
{
    static const QRegularExpression pattern(R"(\Adevice:[a-f0-9]{64}\z)");
    if (!pattern.match(id).hasMatch())
        throw std::runtime_error("Invalid local track identifier.");
}

void validate(const VideoPairing &pair)
{
    const auto &path = pair.path;
    if (!path.startsWith(u'/') || !path.isValidUtf16() || path.contains(QChar::Null)
        || path.contains(u'\r') || path.contains(u'\n') || QDir::cleanPath(path) != path
        || QFile::encodeName(path).size() >= PATH_MAX || pair.revision.bytes <= 0 || pair.durationMs < 0
        || pair.offsetMs < -maxVideoOffsetMs || pair.offsetMs > maxVideoOffsetMs)
        throw std::runtime_error("Invalid paired video metadata.");
}

void check(sqlite3 *db, int result)
{
    if (result != SQLITE_OK)
        throw std::runtime_error(sqlite3_errmsg(db));
}

void execute(sqlite3 *db, const char *sql)
{
    check(db, sqlite3_exec(db, sql, nullptr, nullptr, nullptr));
}

Connection openDatabase(const QString &directory, Access access)
{
    struct stat status {};
    if (!directory.startsWith(u'/') || QFileInfo(directory).canonicalFilePath() != directory
        || ::lstat(QFile::encodeName(directory).constData(), &status) || !S_ISDIR(status.st_mode)
        || status.st_uid != ::geteuid() || (status.st_mode & 0077))
        throw std::runtime_error("The private video pairing folder is unavailable.");

    const auto path = QFile::encodeName(QDir(directory).filePath("video-pairings.sqlite3"));
    bool initialize = false;
    if (::lstat(path.constData(), &status)) {
        if (errno != ENOENT)
            throw std::runtime_error("Cannot check saved video pairings.");
        if (access != Access::Create)
            return {nullptr, sqlite3_close};
        const int fd = ::open(path.constData(), O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_CREAT | O_EXCL, 0600);
        if (fd < 0)
            throw std::runtime_error("Cannot create a private video pairing database.");
        ::close(fd);
        initialize = true;
    } else if (!S_ISREG(status.st_mode) || status.st_uid != ::geteuid() || status.st_nlink != 1
               || (status.st_mode & 0077)) {
        throw std::runtime_error("The video pairing database is not a private file.");
    } else if (!status.st_size) {
        if (access != Access::Create)
            return {nullptr, sqlite3_close};
        initialize = true;
    }

    sqlite3 *raw = nullptr;
    const int flags = access == Access::Read ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE;
    const int result = sqlite3_open_v2(path.constData(), &raw, flags | SQLITE_OPEN_NOFOLLOW, nullptr);
    Connection db(raw, sqlite3_close);
    check(raw, result);
    if (access != Access::Read)
        execute(raw, "BEGIN IMMEDIATE");
    if (initialize)
        execute(raw, "CREATE TABLE IF NOT EXISTS pairings("
                     "id TEXT PRIMARY KEY, path TEXT NOT NULL, device INTEGER NOT NULL, inode INTEGER NOT NULL,"
                     "bytes INTEGER NOT NULL, modified INTEGER NOT NULL, changed INTEGER NOT NULL,"
                     "offsetMs INTEGER NOT NULL, durationMs INTEGER NOT NULL) WITHOUT ROWID");
    return db;
}

void bindText(sqlite3_stmt *statement, int index, const QString &value)
{
    const auto bytes = value.toUtf8();
    check(sqlite3_db_handle(statement),
          sqlite3_bind_text(statement, index, bytes.constData(), bytes.size(), SQLITE_TRANSIENT));
}

Statement prepare(sqlite3 *db, const char *sql, const QString &id)
{
    sqlite3_stmt *raw = nullptr;
    check(db, sqlite3_prepare_v2(db, sql, -1, &raw, nullptr));
    Statement result(raw, sqlite3_finalize);
    bindText(raw, 1, id);
    return result;
}

bool next(sqlite3_stmt *statement)
{
    const int result = sqlite3_step(statement);
    if (result == SQLITE_ROW)
        return true;
    if (result != SQLITE_DONE)
        throw std::runtime_error(sqlite3_errmsg(sqlite3_db_handle(statement)));
    return false;
}

std::optional<VideoPairing> readPairing(sqlite3 *db, const QString &id)
{
    if (!db)
        return {};
    auto query = prepare(db, "SELECT path,device,inode,bytes,modified,changed,offsetMs,durationMs "
                             "FROM pairings WHERE id=?", id);
    auto *row = query.get();
    if (!next(row))
        return {};
    if (sqlite3_column_type(row, 0) != SQLITE_TEXT || sqlite3_column_bytes(row, 0) >= PATH_MAX)
        throw std::runtime_error("Invalid saved video path.");
    const auto path = QByteArrayView(reinterpret_cast<const char *>(sqlite3_column_text(row, 0)),
                                     sqlite3_column_bytes(row, 0));
    if (!path.isValidUtf8())
        throw std::runtime_error("Invalid saved video path.");
    auto number = [row](int column) {
        if (sqlite3_column_type(row, column) != SQLITE_INTEGER)
            throw std::runtime_error("Invalid saved video details.");
        return sqlite3_column_int64(row, column);
    };
    VideoPairing pair{QString::fromUtf8(path),
                      {quint64(number(1)), quint64(number(2)), number(3), number(4), number(5)},
                      number(6), number(7)};
    validate(pair);
    return pair;
}

template<typename Job>
auto attempt(QString *error, Job job) -> decltype(job())
{
    if (error)
        error->clear();
    try {
        return job();
    } catch (const std::exception &exception) {
        if (error)
            *error = QString::fromUtf8(exception.what());
        return {};
    }
}

}

VideoPairings::VideoPairings(const QString &directory) : profileDirectory(directory) {}

std::optional<VideoPairing> VideoPairings::get(const QString &trackId, QString *error) const
{
    return attempt(error, [&] {
        validateId(trackId);
        const auto db = openDatabase(profileDirectory, Access::Read);
        return readPairing(db.get(), trackId);
    });
}

bool VideoPairings::replace(const QString &trackId, const std::optional<VideoPairing> &expected,
                            const std::optional<VideoPairing> &updated, QString *error) const
{
    return attempt(error, [&] {
        validateId(trackId);
        if (updated) {
            validate(*updated);
            if (fileRevision(updated->path) != updated->revision)
                throw std::runtime_error("The selected video changed or is unavailable.");
        }
        const auto db = openDatabase(profileDirectory, updated && !expected ? Access::Create : Access::Update);
        if (readPairing(db.get(), trackId) != expected)
            throw std::runtime_error("The video pairing changed. Reopen the song and try again.");
        if (updated == expected)
            return true;
        if (updated) {
            auto statement = prepare(db.get(), "INSERT OR REPLACE INTO pairings"
                "(id,path,device,inode,bytes,modified,changed,offsetMs,durationMs) VALUES(?,?,?,?,?,?,?,?,?)", trackId);
            bindText(statement.get(), 2, updated->path);
            const auto &revision = updated->revision;
            int column = 3;
            for (qint64 value : {qint64(revision.device), qint64(revision.inode), revision.bytes,
                                 revision.modifiedNs, revision.changedNs, updated->offsetMs, updated->durationMs})
                check(db.get(), sqlite3_bind_int64(statement.get(), column++, value));
            next(statement.get());
        } else {
            next(prepare(db.get(), "DELETE FROM pairings WHERE id=?", trackId).get());
        }
        execute(db.get(), "COMMIT");
        return true;
    });
}

bool VideoPairings::move(const QString &previousId, const QString &newId, QString *error) const
{
    return attempt(error, [&] {
        validateId(previousId);
        validateId(newId);
        if (previousId == newId)
            return true;
        const auto db = openDatabase(profileDirectory, Access::Update);
        if (!readPairing(db.get(), previousId))
            return true;
        if (readPairing(db.get(), newId))
            throw std::runtime_error("The new song already has a paired video. Both pairings were kept.");
        auto statement = prepare(db.get(), "UPDATE pairings SET id=?2 WHERE id=?1", previousId);
        bindText(statement.get(), 2, newId);
        next(statement.get());
        execute(db.get(), "COMMIT");
        return true;
    });
}

}
