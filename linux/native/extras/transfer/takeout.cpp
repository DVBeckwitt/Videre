#include "takeout.h"
#include "takeoutfiles.h"
#include "portable.h"
#include "core/models.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QRegularExpression>
#include <QSet>
#include <QUrlQuery>
#include <algorithm>
#include <optional>

namespace videre::transfer {
namespace {
constexpr int rowLimit = 100000;
constexpr int columnLimit = 128;
constexpr int fieldLimit = 65536;
constexpr int titleLimit = 1024;
constexpr int collectionNameLimit = 120;
constexpr int playlistHeaderRows = 8;

class Csv {
public:
    Csv(QByteArrayView data, int &rows) : text(data), rows(rows) {
        if (!text.isValidUtf8())
            throw TakeoutError{QObject::tr("Save the playlist as UTF-8 and try again.")};
        if (text.startsWith("\xef\xbb\xbf"))
            text = text.sliced(3);
        bool lineEmpty = true;
        bool quoted = false;
        for (const auto c : text) {
            if (c == '"')
                quoted = !quoted;
            if (!quoted && (c == ',' || c == ';' || c == '\t')) {
                separator = c;
                break;
            }
            if (!quoted && (c == '\r' || c == '\n') && !lineEmpty)
                break;
            if (c != ' ' && c != '\r' && c != '\n')
                lineEmpty = false;
        }
    }

    bool next(QStringList &row) {
        row.clear();
        if (text.isEmpty())
            return false;
        if (++rows > rowLimit)
            throw TakeoutError{QObject::tr("The export exceeds 100,000 CSV rows.")};
        while (true) {
            if (row.size() == columnLimit)
                throw TakeoutError{QObject::tr("A CSV row exceeds 128 columns.")};
            const bool quoted = text.startsWith('"');
            if (quoted)
                text = text.sliced(1);
            qsizetype n = 0;
            if (quoted) {
                while (true) {
                    n = text.indexOf('"', n);
                    if (n < 0)
                        invalidQuote();
                    if (n + 1 == text.size() || text[n + 1] != '"')
                        break;
                    n += 2;
                }
            } else {
                while (n < text.size() && text[n] != separator && text[n] != '\r' && text[n] != '\n') {
                    if (text[n] == '"')
                        invalidQuote();
                    ++n;
                }
            }
            if (n > 4 * fieldLimit)
                tooLong();
            auto value = QString::fromUtf8(text.first(n));
            if (quoted)
                value.replace("\"\"", "\"");
            if (value.size() > fieldLimit)
                tooLong();
            row.append(std::move(value));
            text = text.sliced(n + (quoted ? 1 : 0));
            if (text.isEmpty())
                return true;
            if (text.startsWith('\r') || text.startsWith('\n')) {
                text = text.sliced(text.startsWith("\r\n") ? 2 : 1);
                return true;
            }
            if (!text.startsWith(separator))
                invalidQuote();
            text = text.sliced(1);
        }
    }

private:
    [[noreturn]] static void invalidQuote() {
        throw TakeoutError{QObject::tr("The playlist CSV contains malformed quoted fields.")};
    }
    [[noreturn]] static void tooLong() {
        throw TakeoutError{QObject::tr("A CSV field exceeds 65,536 characters.")};
    }
    QByteArrayView text;
    int &rows;
    char separator = ',';
};

bool blank(const QStringList &row) {
    return std::all_of(row.constBegin(), row.constEnd(),
                       [](const QString &v) { return v.trimmed().isEmpty(); });
}

QStringList columnNames(QStringList row) {
    static const QRegularExpression separators("[\\s_-]");
    for (auto &field : row)
        field = field.toLower().remove(separators);
    return row;
}

struct Header {
    int id;
    int url;
    int title;
    int artist;
    int album;
};

std::optional<Header> header(const QStringList &columns, bool bareIds) {
    const bool song = columns.contains("songurl") || columns.contains("songtitle");
    const bool playlist = columns.contains("timeadded") || columns.contains("playlistvideocreationtimestamp");
    if ((!columns.contains("videoid") && !columns.contains("songurl")) || (!song && !playlist && !bareIds))
        return std::nullopt;
    auto index = [&](const QStringList &names) {
        int position = -1;
        for (int i = 0; i < columns.size(); ++i) {
            if (names.contains(columns.at(i))) {
                if (position != -1)
                    throw TakeoutError{QObject::tr("The CSV contains duplicate song columns.")};
                position = i;
            }
        }
        return position;
    };
    return Header{index({"videoid"}), index({"songurl"}), index({"songtitle", "title"}),
                  index({"artistname", "artistnames"}), index({"albumtitle"})};
}

CollectionKind category(QString name) {
    static const QRegularExpression punctuation("[^a-z]");
    const auto key = name.toLower().remove(punctuation);
    if (key == "likedmusic" || key == "likedmusicvideos" || key == "likedsongs" || key == "likedsongsvideos")
        return CollectionKind::LikedMusic;
    if (key == "likedvideos" || key == "likedvideosvideos")
        return CollectionKind::LikedVideos;
    if (key == "musiclibrarysongs")
        return CollectionKind::MusicLibrary;
    return CollectionKind::Playlist;
}

QString label(QString value, int limit = titleLimit) {
    static const QRegularExpression control(R"([\x00-\x1f\x7f])");
    value = value.replace(control, " ").trimmed();
    if (value.size() <= limit)
        return value;
    qsizetype length = 0;
    for (int i = 0; i < limit && length < value.size(); ++i)
        length += value.at(length).isHighSurrogate() ? 2 : 1;
    return value.left(length);
}

QString songId(const QString &value) {
    static const QRegularExpression id(R"(\A[A-Za-z0-9_-]{11}\z)");
    static const QRegularExpression watch(R"(\Ahttps://(?:(?:www|music|m)\.)?youtube\.com/watch\?)",
                                          QRegularExpression::CaseInsensitiveOption);
    if (value.size() == 11 && id.match(value).hasMatch())
        return value;
    if (value.size() > 2048 || !watch.match(value).hasMatch())
        return {};
    const QUrl url(value, QUrl::StrictMode);
    if (!url.isValid() || url.hasFragment() || url.path() != "/watch")
        return {};
    const auto ids = QUrlQuery(url).allQueryItemValues("v", QUrl::FullyDecoded);
    return ids.size() == 1 && id.match(ids.first()).hasMatch() ? ids.first() : QString{};
}

std::optional<TakeoutCollection> parse(const QString &path, const QByteArray &data, int &rows) {
    Csv csv(data, rows);
    QStringList row;
    while (csv.next(row) && blank(row)) {
    }
    if (row.isEmpty())
        return std::nullopt;
    TakeoutCollection collection;
    auto name = path.section('/', -1).chopped(4);
    collection.kind = category(name);
    if (name.endsWith("-videos", Qt::CaseInsensitive))
        name.chop(7);
    collection.name = label(name, collectionNameLimit);
    if (collection.name.isEmpty())
        collection.name = QObject::tr("Imported songs");
    const bool bareIds = collection.kind != CollectionKind::Playlist ||
                         path.contains("/playlists/", Qt::CaseInsensitive) ||
                         path.startsWith("playlists/", Qt::CaseInsensitive);
    const auto columns = columnNames(row);
    auto fields = header(columns, bareIds);
    if (!fields && columns.contains("playlistid")) {
        const auto title = columns.indexOf("title");
        bool metadata = false;
        for (int i = 0; i < playlistHeaderRows && csv.next(row); ++i) {
            if (blank(row))
                continue;
            fields = header(columnNames(row), true);
            if (fields)
                break;
            if (!metadata && title >= 0) {
                const auto titleValue = label(row.value(title), collectionNameLimit);
                if (!titleValue.isEmpty())
                    collection.name = titleValue;
            }
            metadata = true;
        }
    }
    if (!fields)
        return std::nullopt;
    QHash<QString, qsizetype> positions;
    while (csv.next(row)) {
        if (blank(row))
            continue;
        const auto rawId = row.value(fields->id).trimmed();
        const auto url = row.value(fields->url).trimmed();
        const auto id = songId(rawId.isEmpty() ? url : rawId);
        if (id.isEmpty() || (!rawId.isEmpty() && !url.isEmpty() && id != songId(url))) {
            ++collection.skipped;
            continue;
        }
        auto at = positions.value(id, -1);
        if (at < 0) {
            at = collection.songs.size();
            if (at == playlistLimit)
                throw TakeoutError{QObject::tr("A collection exceeds 10,000 unique songs.")};
            positions.insert(id, at);
            collection.songs.append({id, {}, {}, {}});
        } else {
            ++collection.duplicates;
        }
        auto &song = collection.songs[at];
        if (song.title.isEmpty())
            song.title = label(row.value(fields->title));
        if (song.artist.isEmpty())
            song.artist = label(row.value(fields->artist));
        if (song.album.isEmpty())
            song.album = label(row.value(fields->album));
    }
    return collection;
}

qsizetype bookmarkBytes(const TakeoutSong &song) {
    QJsonObject record{{"kind", "song"},
                       {"id", song.id},
                       {"title", song.title},
                       {"subtitle", song.artist},
                       {"thumbnails", QJsonArray{}}};
    if (!song.album.isEmpty())
        record.insert("album", song.album);
    return QJsonDocument(record).toJson(QJsonDocument::Compact).size();
}

void finish(QList<TakeoutCollection> &collections) {
    QHash<QString, TakeoutSong> labels;
    QHash<QString, int> names;
    for (const auto &collection : std::as_const(collections)) {
        ++names[collection.name.toCaseFolded()];
        if (collection.kind == CollectionKind::MusicLibrary)
            for (const auto &song : collection.songs)
                if (!labels.contains(song.id))
                    labels.insert(song.id, song);
    }
    QHash<QString, int> occurrence;
    for (auto &collection : collections) {
        const auto key = collection.name.toCaseFolded();
        if (names.value(key) > 1) {
            QString next;
            do {
                next = collection.name + QStringLiteral(" (%1)").arg(++occurrence[key]);
            } while (names.contains(next.toCaseFolded()));
            collection.name = next;
        }
        qsizetype bytes = QByteArrayView(R"({"version":1,"entries":[],"playlists":[]})").size();
        bool first = true;
        for (auto &song : collection.songs) {
            const auto match = labels.constFind(song.id);
            if (match != labels.constEnd() && collection.kind != CollectionKind::MusicLibrary) {
                if (song.title.isEmpty() || song.title == song.id)
                    song.title = match->title;
                if (song.artist.isEmpty())
                    song.artist = match->artist;
                if (song.album.isEmpty())
                    song.album = match->album;
            }
            if (song.title.isEmpty())
                song.title = song.id;
            collection.missingLabels |= song.title == song.id || song.artist.isEmpty();
            bytes += bookmarkBytes(song) + (first ? 0 : 1);
            first = false;
            if (bytes > musicLimit)
                throw TakeoutError{QObject::tr("A collection exceeds the 5 MiB Music library limit.")};
        }
    }
}
}

Takeout readTakeout(const QString &path) {
    Takeout result;
    try {
        int rows = 0;
        readTakeoutFiles(path, [&](const QString &name, const QByteArray &data) {
            if (auto collection = parse(name, data, rows))
                result.collections.append(std::move(*collection));
        });
        if (result.collections.isEmpty())
            throw TakeoutError{QObject::tr("No supported Music library or playlist CSV was found.")};
        finish(result.collections);
    } catch (const TakeoutError &error) {
        result.collections.clear();
        result.error = error.message;
    }
    return result;
}

QJsonObject takeoutProfile(const TakeoutCollection &collection, const QString &playlist) {
    QJsonArray songs;
    for (const auto &song : collection.songs) {
        songs.append(QJsonObject{{"id", song.id},
                                 {"title", song.title},
                                 {"author", song.artist},
                                 {"album", song.album},
                                 {"kind", static_cast<int>(Kind::Song)}});
    }
    QJsonObject groups;
    if (playlist.isEmpty()) {
        groups.insert("favorites", songs);
    } else {
        const auto id = "playlist:" + playlist;
        const QJsonObject list{{"id", id}, {"title", playlist}, {"kind", static_cast<int>(Kind::Playlist)}};
        groups.insert("playlists", QJsonArray{list});
        groups.insert(id, songs);
    }
    return {
        {"version", 1}, {"collections", groups}, {"settings", QJsonObject{}}, {"progress", QJsonObject{}}};
}

}
