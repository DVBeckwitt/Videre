#include "Collections.h"

#include "FileRevision.h"
#include "LocalDocuments.h"

#include <QDir>
#include <QFileInfo>
#include <QHash>
#include <QMap>
#include <QRegularExpression>
#include <QSet>
#include <QUrl>
#include <algorithm>
#include <limits>
#include <utility>

namespace videre::library {
namespace {

constexpr int maxEntries = 10000;
constexpr int maxLine = 4096;
constexpr int maxPlaylistBytes = 10 * 1024 * 1024;
constexpr int maxCueBytes = 256 * 1024;

bool hasControls(QStringView text) {
    return std::any_of(text.cbegin(), text.cend(), [](QChar c) { return c.unicode() < 32 || c == u'\x7f'; });
}

bool windowsPath(QStringView path) {
    static const QRegularExpression reserved(R"(^(?:CON|PRN|AUX|NUL|(?:COM|LPT)[1-9¹²³]) *(?:\.|$))",
                                             QRegularExpression::CaseInsensitiveOption);
    static const QRegularExpression invalid(R"([<>:"\\|?*])");
    for (const auto part : path.tokenize(u'/')) {
        if (part == u"..")
            continue;
        if (part.isEmpty() || part.startsWith(u' ') || part.endsWith(u' ') || part.endsWith(u'.') ||
            part.contains(invalid) || part.contains(reserved))
            return false;
    }
    return true;
}

class PortablePaths {
    struct Candidate {
        const Track *track;
        qsizetype end;
    };

  public:
    void add(const Track &track, qsizetype end) {
        if (end <= 0)
            return;
        const auto slash = track.path.lastIndexOf('/', end - 1);
        const auto part = track.path.mid(slash + 1, end - slash - 1).toCaseFolded();
        parents[part].candidates.append({&track, slash});
    }

    const Track *match(const QStringList &parts) {
        auto *node = this;
        for (auto part = parts.crbegin(); part != parts.crend(); ++part) {
            if (node->candidates.size() == 1)
                break;
            for (const auto &candidate : std::as_const(node->candidates))
                node->add(*candidate.track, candidate.end);
            node->candidates = {};
            auto next = node->parents.find(*part);
            if (next == node->parents.end())
                return nullptr;
            node = &next.value();
        }
        return node->candidates.size() == 1 ? node->candidates.first().track : nullptr;
    }

  private:
    QList<Candidate> candidates;
    QHash<QString, PortablePaths> parents;
};

class Catalog {
  public:
    struct Match {
        const Track *track = nullptr;
        PlaylistEntry::Match type = PlaylistEntry::Match::Unsupported;
    };

    Catalog(const Tracks &tracks, bool allowPortable) {
        byPath.reserve(tracks.size());
        if (allowPortable)
            portable.emplace();
        for (const auto &track : tracks) {
            if (track.isCue())
                continue;
            byPath.insert(track.path, &track);
            if (portable)
                portable->add(track, track.path.size());
        }
    }

    Match resolve(const QDir &folder, QString line, bool cue = false) {
        if (line.isEmpty() || line.size() > maxLine || line.startsWith("//") || line.startsWith("\\\\"))
            return {};
        line.replace('\\', '/');
        static const QRegularExpression drive("^[A-Za-z]:/");
        const bool windows = drive.match(line).hasMatch();
        const bool url = !windows && line.section('/', 0, 0).contains(':');
        if (cue && (line.startsWith('/') || line.contains(':') || line.split('/').contains("..")))
            return {};
        if (url) {
            const QUrl file = QUrl::fromEncoded(line.toUtf8(), QUrl::StrictMode);
            if (!file.isValid() || !file.isLocalFile() || !file.authority().isEmpty() || file.hasFragment() ||
                file.hasQuery() || !QDir::isAbsolutePath(file.toLocalFile()))
                return {};
            line = file.toLocalFile();
        }
        if (line.endsWith('/') || line == "." || line == ".." || line.endsWith("/.") ||
            line.endsWith("/..") || hasControls(line))
            return {};
        const bool hasParent = line.startsWith("../") || line.contains("/../");
        if (hasParent) {
            auto depth = windows || line.startsWith('/')
                             ? 0
                             : folder.absolutePath().split('/', Qt::SkipEmptyParts).size();
            const auto parts = line.split('/', Qt::SkipEmptyParts);
            for (qsizetype i = windows ? 1 : 0; i < parts.size(); ++i) {
                if (parts.at(i) == "..") {
                    if (!depth)
                        return {};
                    --depth;
                } else if (parts.at(i) != ".") {
                    ++depth;
                }
            }
        }
        if (!windows) {
            const auto exact = QDir::cleanPath(folder.absoluteFilePath(line));
            if (const Track *match = byPath.value(exact))
                return {match, PlaylistEntry::Match::Exact};
        }
        if (cue || !portable)
            return {};
        if (!url && !hasParent) {
            const auto parts = line.toCaseFolded().split('/', Qt::SkipEmptyParts);
            if (const auto *suggestion = portable->match(parts))
                return {suggestion, PlaylistEntry::Match::Suggested};
        }
        return {nullptr, PlaylistEntry::Match::Missing};
    }

  private:
    QHash<QString, const Track *> byPath;
    std::optional<PortablePaths> portable;
};

std::optional<QStringList> playlistLines(const QString &text, bool pls) {
    QStringList entries;
    QMap<int, QString> numbered;
    bool inPlaylist = !pls;
    static const QRegularExpression fileKey("^File([0-9]{1,5})$", QRegularExpression::CaseInsensitiveOption);
    for (const auto line : QStringView(text).tokenize(u'\n')) {
        const auto value = line.trimmed();
        if (!pls && value.startsWith(u"#EXT-X-", Qt::CaseInsensitive))
            return {};
        if (value.isEmpty() || value.startsWith('#'))
            continue;
        if (line.size() > maxLine)
            return {};
        if (!pls) {
            if (entries.size() == maxEntries)
                return {};
            entries.append(line.toString());
        } else if (value.startsWith('[')) {
            inPlaylist = value.compare(u"[playlist]", Qt::CaseInsensitive) == 0;
        } else if (inPlaylist) {
            const auto delimiter = value.indexOf('=');
            if (delimiter < 0)
                continue;
            const auto match = fileKey.match(value.first(delimiter).trimmed().toString());
            if (!match.hasMatch())
                continue;
            const int index = match.capturedView(1).toInt();
            if (index < 1 || index > maxEntries || numbered.contains(index))
                return {};
            numbered.insert(index, value.mid(delimiter + 1).trimmed().toString());
        }
    }
    return pls ? numbered.values() : entries;
}

struct CueTrack {
    int number;
    bool audio;
    QString title;
    QString performer;
    qint64 startUs = -1;
    qint64 pregapUs = -1;
};

struct CueFile {
    const Track *backing;
    QList<CueTrack> tracks;
    bool valid = true;
};

QString tagValue(const QString &argument) {
    if (!argument.startsWith('"'))
        return argument;
    if (argument.size() < 2 || !argument.endsWith('"'))
        return {};
    return argument.mid(1, argument.size() - 2).trimmed();
}

Tracks parseCue(const QFileInfo &sheet, const QString &text, Catalog &catalog) {
    static const QRegularExpression fileRx(
        R"re(^(?:"([^"]+)"|([^"\s]+))\s+(WAVE|AIFF|MP3|FLAC|OGG|OPUS|AAC|M4A)$)re",
        QRegularExpression::CaseInsensitiveOption);
    static const QRegularExpression trackRx(R"(^([0-9]{1,2})\s+([A-Za-z0-9/]+)$)");
    static const QRegularExpression indexRx(R"(^([0-9]{1,2})\s+([0-9]{1,6}):([0-5][0-9]):([0-9]{2})$)");
    static const QRegularExpression space("\\s");
    QString album = sheet.completeBaseName();
    QString performer;
    QList<CueFile> files;
    QHash<const Track *, int> uses;
    CueFile *file = nullptr;
    CueTrack *track = nullptr;
    int lastNumber = 0;
    for (const auto line : QStringView(text).tokenize(u'\n')) {
        if (line.size() > maxLine)
            return {};
        const auto trimmed = line.trimmed();
        const auto split = trimmed.indexOf(space);
        if (split <= 0)
            continue;
        const auto command = trimmed.first(split).toString().toUpper();
        const auto argument = trimmed.mid(split).trimmed().toString();
        if (command == "FILE") {
            file = nullptr;
            track = nullptr;
            const auto match = fileRx.match(argument);
            if (match.hasMatch()) {
                const auto name = match.captured(1).isEmpty() ? match.captured(2) : match.captured(1);
                if (const Track *backing = catalog.resolve(sheet.absoluteDir(), name, true).track) {
                    files.append(CueFile{backing, {}});
                    file = &files.last();
                    ++uses[backing];
                }
            }
        } else if (command == "TRACK" && file) {
            track = nullptr;
            const auto match = trackRx.match(argument);
            const auto number = match.capturedView(1).toInt();
            if (!match.hasMatch() || number <= lastNumber) {
                file->valid = false;
                continue;
            }
            lastNumber = number;
            file->tracks.append(
                CueTrack{number, match.captured(2).compare("AUDIO", Qt::CaseInsensitive) == 0, {}, {}});
            track = &file->tracks.last();
        } else if (command == "INDEX" && track) {
            const auto match = indexRx.match(argument);
            const auto frames = match.capturedView(4).toInt();
            if (!match.hasMatch() || frames >= 75) {
                file->valid = false;
                continue;
            }
            const auto seconds = match.capturedView(2).toLongLong() * 60 + match.capturedView(3).toInt();
            const qint64 time = seconds * 1000000 + frames * 1000000LL / 75;
            switch (match.capturedView(1).toInt()) {
            case 0:
                if (track->pregapUs >= 0 || track->startUs >= 0)
                    file->valid = false;
                track->pregapUs = time;
                break;
            case 1:
                if (track->startUs >= 0)
                    file->valid = false;
                track->startUs = time;
                break;
            }
        } else if (command == "TITLE" || command == "PERFORMER") {
            const auto value = tagValue(argument);
            if (value.isEmpty())
                continue;
            if (track)
                (command == "TITLE" ? track->title : track->performer) = value;
            else if (!lastNumber)
                (command == "TITLE" ? album : performer) = value;
        }
    }

    Tracks result;
    for (const auto &source : std::as_const(files)) {
        const auto &base = *source.backing;
        if (!source.valid || uses.value(source.backing) > 1 || base.durationMs <= 0 ||
            base.durationMs > std::numeric_limits<qint64>::max() / 1000)
            continue;
        const qint64 duration = base.durationMs * 1000;
        Tracks parts;
        qint64 previous = -1;
        for (qsizetype i = 0; i < source.tracks.size(); ++i) {
            const auto &entry = source.tracks.at(i);
            if (entry.startUs <= previous ||
                (entry.pregapUs >= 0 && (entry.pregapUs < previous || entry.pregapUs > entry.startUs))) {
                parts.clear();
                break;
            }
            previous = entry.startUs;
            if (!entry.audio)
                continue;
            qint64 end = -1;
            if (i + 1 < source.tracks.size()) {
                const auto &next = source.tracks.at(i + 1);
                end = !next.audio && next.pregapUs >= 0 ? next.pregapUs : next.startUs;
            }
            const auto limit = end < 0 ? duration : end;
            if (limit <= entry.startUs || limit > duration)
                continue;
            auto clip = base;
            clip.title =
                entry.title.isEmpty() ? QString("%1 (%2)").arg(album).arg(entry.number) : entry.title;
            clip.album = album;
            clip.titleSort.clear();
            clip.albumSort.clear();
            if (!performer.isEmpty()) {
                clip.albumArtist = performer;
                clip.albumArtistSort.clear();
            }
            if (!entry.performer.isEmpty() || !performer.isEmpty()) {
                clip.artist = entry.performer.isEmpty() ? performer : entry.performer;
                clip.artistSort.clear();
            }
            clip.trackNumber = entry.number;
            clip.trackTotal = 0;
            clip.cueStartUs = entry.startUs;
            clip.cueEndUs = end;
            clip.cuePath = sheet.absoluteFilePath();
            clip.durationMs = (limit - entry.startUs) / 1000;
            parts.append(clip);
        }
        result.append(parts);
    }
    return result;
}

}

CollectionResult readCollections(const QStringList &paths, const Tracks &library, bool portable) {
    CollectionResult result;
    if (paths.isEmpty() || library.isEmpty())
        return result;
    Catalog catalog(library, portable);
    for (const auto &path : paths) {
        const QFileInfo sheet(path);
        const auto extension = sheet.suffix().toLower();
        const bool cue = extension == "cue";
        if (!cue && extension != "m3u" && extension != "m3u8" && extension != "pls")
            continue;
        const auto revision = cue ? fileRevision(path) : std::nullopt;
        const auto bytes = readDocument(path, cue ? maxCueBytes : maxPlaylistBytes);
        const auto text = bytes ? decodeDocument(*bytes, cue || extension == "m3u") : std::nullopt;
        if (!text) {
            ++result.unreadable;
            continue;
        }
        if (cue) {
            auto clips = parseCue(sheet, *text, catalog);
            if (clips.isEmpty() || !revision || fileRevision(path) != revision) {
                ++result.unreadable;
                continue;
            }
            for (auto &clip : clips)
                clip.cueRevision = revision;
            result.cues.append(std::move(clips));
            continue;
        }
        const auto lines = playlistLines(*text, extension == "pls");
        if (!lines) {
            ++result.unreadable;
            continue;
        }
        Playlist playlist{sheet.completeBaseName(), path, {}};
        const auto folder = sheet.absoluteDir();
        for (const auto &entry : *lines) {
            const auto match = catalog.resolve(folder, entry);
            if (portable)
                result.preview.append({entry, match.track ? match.track->path : QString{}, match.type});
            if (match.track)
                playlist.members.append(match.track->path);
            else
                ++result.unmatched;
        }
        if (!playlist.members.isEmpty())
            result.playlists.append(playlist);
    }
    return result;
}

std::optional<QByteArray> exportPlaylist(const Tracks &tracks, const QString &path, bool portable) {
    return exportPlaylist(tracks, path,
                          portable ? PlaylistPathStyle::MusicFolder : PlaylistPathStyle::Relative);
}

std::optional<QByteArray> exportPlaylist(const Tracks &tracks, const QString &path, PlaylistPathStyle style) {
    if (tracks.isEmpty() || tracks.size() > maxEntries)
        return {};
    const auto folder = QFileInfo(path).absoluteDir();
    QByteArray output("#EXTM3U\n");
    QHash<QString, QString> exported;
    for (const auto &track : tracks) {
        if (track.isCue() || !QDir::isAbsolutePath(track.path) || hasControls(track.path))
            return {};
        QString entry;
        switch (style) {
        case PlaylistPathStyle::Absolute:
            entry = track.path;
            break;
        case PlaylistPathStyle::MusicFolder:
            entry = QDir(track.root).relativeFilePath(track.path);
            if (!QDir::isAbsolutePath(track.root) || entry.startsWith("../") || QDir::isAbsolutePath(entry))
                return {};
            break;
        case PlaylistPathStyle::Relative:
        case PlaylistPathStyle::Windows:
            entry = folder.relativeFilePath(track.path);
            break;
        }
        if (entry.contains('\\') || hasControls(entry) ||
            (style == PlaylistPathStyle::Windows && !windowsPath(entry)))
            return {};
        if (style == PlaylistPathStyle::MusicFolder || style == PlaylistPathStyle::Windows) {
            const auto key = entry.toCaseFolded();
            const auto found = exported.constFind(key);
            if (found != exported.cend() && found.value() != track.path)
                return {};
            exported.insert(key, track.path);
        }
        if (entry.trimmed().startsWith('#') || entry.section('/', 0, 0).contains(':'))
            entry.prepend("./");
        if (style == PlaylistPathStyle::Windows)
            entry.replace('/', '\\');
        if (entry.length() > maxLine)
            return {};
        output.append(entry.toUtf8()).append('\n');
        if (output.size() > maxPlaylistBytes)
            return {};
    }
    return output;
}

}
