#include "LocalLyrics.h"

#include "FileRevision.h"
#include "LocalDocuments.h"
#include "MusicMetadata.h"

#include <QDir>
#include <QDirIterator>
#include <QMap>
#include <QRegularExpression>
#include <QXmlStreamReader>
#include <algorithm>
#include <cmath>

namespace videre::library {
namespace {

constexpr int maxCues = 3000;

qint64 fraction(QStringView value) {
    return value.left(3).toString().leftJustified(3, '0').toInt();
}

qint64 lrcTime(const QRegularExpressionMatch &match) {
    return (match.capturedView(1).toLongLong() * 60 + match.capturedView(2).toInt()) * 1000 +
           fraction(match.capturedView(3));
}

std::optional<qint64> lrcOffset(const QString &input) {
    if (!input.contains("offset", Qt::CaseInsensitive))
        return 0;
    static const QRegularExpression offsetRx(R"(^\[offset\s*:\s*([+-]?\d{1,8})\s*\]$)",
                                             QRegularExpression::CaseInsensitiveOption);
    std::optional<qint64> offset;
    for (auto raw : QStringView(input).tokenize(u'\n')) {
        const auto line = raw.trimmed();
        if (!line.startsWith(u"[offset", Qt::CaseInsensitive))
            continue;
        const auto shift = offsetRx.match(line.toString());
        if (!shift.hasMatch())
            continue;
        const auto milliseconds = shift.capturedView(1).toLongLong();
        if (offset && milliseconds != *offset)
            return {};
        offset = milliseconds;
    }
    return offset.value_or(0);
}

QList<LyricLine> lrc(const QString &input) {
    static const QRegularExpression time(R"(\[(\d{1,5}):([0-5]\d)(?:[.:](\d{1,3}))?\]\s*)");
    static const QRegularExpression word(R"(<(\d{1,5}):([0-5]\d)(?:[.:](\d{1,3}))?>)");
    const auto offset = lrcOffset(input);
    if (!offset)
        return {};
    QList<LyricLine> lines;
    qsizetype expanded = 0;
    for (auto raw : QStringView(input).tokenize(u'\n')) {
        const auto line = raw.trimmed().toString();
        QList<qint64> starts;
        qsizetype position = 0;
        while (position < line.size() && line.at(position) == '[') {
            const auto stamp = time.match(line, position, QRegularExpression::NormalMatch,
                                          QRegularExpression::AnchorAtOffsetMatchOption);
            if (!stamp.hasMatch())
                break;
            starts.append(lrcTime(stamp));
            if (starts.size() + lines.size() > maxCues)
                return {};
            position = stamp.capturedEnd();
        }
        if (starts.isEmpty() || position >= line.size())
            continue;
        expanded += starts.size() * (line.size() - position);
        if (expanded > maxLyricLength)
            return {};
        LyricLine result;
        auto words = word.globalMatch(line, position);
        qsizetype cursor = position;
        while (words.hasNext()) {
            const auto match = words.next();
            result.text += line.sliced(cursor, match.capturedStart() - cursor);
            result.words.append({lrcTime(match), int(result.text.size()), 0});
            cursor = match.capturedEnd();
        }
        result.text += line.mid(cursor);
        if (result.text.trimmed().isEmpty())
            continue;
        for (int i = 0; i < result.words.size(); ++i) {
            auto &current = result.words[i];
            const auto next = i + 1 < result.words.size() ? result.words[i + 1].offset : result.text.size();
            current.length = int(next) - current.offset;
            while (current.length && result.text[current.offset + current.length - 1].isSpace())
                --current.length;
            if (current.startMs < (i ? result.words[i - 1].startMs : starts.first())) {
                result.words.clear();
                break;
            }
        }
        result.words.removeIf([](const auto &w) { return w.length == 0; });
        for (auto start : starts) {
            auto cue = result;
            cue.startMs = start;
            for (auto &item : cue.words)
                item.startMs += start - starts.first();
            lines.append(std::move(cue));
        }
    }
    for (auto &line : lines) {
        line.startMs = std::max<qint64>(0, line.startMs - *offset);
        if (line.startMs > maxLyricTimeMs)
            return {};
        for (auto &item : line.words) {
            item.startMs = std::max<qint64>(0, item.startMs - *offset);
            if (item.startMs > maxLyricTimeMs)
                return {};
        }
    }
    return lines;
}

QList<LyricLine> srt(const QString &input) {
    const QString clock = R"(([0-9]{2,6}):([0-5][0-9]):([0-5][0-9])[,.]([0-9]{3}))";
    static const QRegularExpression interval("^" + clock + R"([ \t]+-->[ \t]+)" + clock +
                                             R"((?:[ \t]+X1:\d+[ \t]+X2:\d+[ \t]+Y1:\d+[ \t]+Y2:\d+)?$)");
    static const QRegularExpression style(R"(</?(?:b|i|u|s|font(?:[ \t]+[^<>]*)?)>)",
                                          QRegularExpression::CaseInsensitiveOption);
    static const QRegularExpression br(R"(<br\s*/?>)", QRegularExpression::CaseInsensitiveOption);
    const auto lines = input.split('\n');
    QList<LyricLine> cues;
    for (int i = 0; i < lines.size(); ++i) {
        auto line = lines[i].trimmed();
        if (line.isEmpty())
            continue;
        if (std::all_of(line.cbegin(), line.cend(), [](QChar c) { return c.isDigit(); }) &&
            i + 1 < lines.size())
            line = lines[++i].trimmed();
        const auto match = interval.match(line);
        if (!match.hasMatch() || cues.size() >= 4096)
            return {};
        auto milliseconds = [&match](int j) {
            return ((match.capturedView(j).toLongLong() * 60 + match.capturedView(j + 1).toInt()) * 60 +
                    match.capturedView(j + 2).toInt()) *
                       1000 +
                   match.capturedView(j + 3).toInt();
        };
        LyricLine cue;
        cue.startMs = milliseconds(1);
        cue.endMs = milliseconds(5);
        while (i + 1 < lines.size() && !lines[i + 1].trimmed().isEmpty()) {
            if (!cue.text.isEmpty())
                cue.text += '\n';
            cue.text += lines[++i];
        }
        cue.text = cue.text.replace(br, "\n").remove(style).trimmed();
        if (cue.text.isEmpty() || cue.endMs <= cue.startMs || cue.endMs > maxLyricTimeMs)
            return {};
        cues.append(std::move(cue));
    }
    return cues;
}

qint64 ttmlTime(QStringView raw, bool apple, qint64 origin) {
    static const QRegularExpression clock(R"(^(?:(\d{2,3}):)?(\d{1,2}):([0-5]\d)(?:\.(\d{1,9}))?$)");
    static const QRegularExpression offset(R"(^(\d{1,9}(?:\.\d{1,9})?)(h|m|s|ms)?$)");
    const auto text = raw.trimmed().toString();
    const auto match = clock.match(text);
    if (match.hasMatch()) {
        const auto minutes = match.capturedView(2).toInt();
        if (minutes >= 60)
            return -1;
        return (apple ? 0 : origin) +
               ((match.capturedView(1).toLongLong() * 60 + minutes) * 60 + match.capturedView(3).toInt()) *
                   1000 +
               fraction(match.capturedView(4));
    }
    const auto value = offset.match(text);
    if (!value.hasMatch())
        return -1;
    const auto unit = value.capturedView(2);
    if (!apple && unit.isEmpty())
        return -1;
    const qint64 factor = unit == u"h" ? 3600000 : unit == u"m" ? 60000 : unit == u"ms" ? 1 : 1000;
    const auto decimal = value.captured(1);
    const auto whole = decimal.section('.', 0, 0).toLongLong();
    const auto part = decimal.section('.', 1, 1).leftJustified(9, '0').toLongLong();
    return (apple && unit.isEmpty() ? 0 : origin) + whole * factor + part * factor / 1000000000;
}

struct Span {
    qint64 start = 0;
    qint64 end = -1;
    QString language;
    QString role;
    QString voice;
    int wordAt = -1;
    int wordsBefore = 0;
    bool timed = false;
    bool translation = false;
    bool preserve = false;
    bool ignored = false;
};

QList<LyricLine> ttml(const QString &input) {
    if (input.contains("<!DOCTYPE"))
        return {};
    QXmlStreamReader xml(input);
    QList<Span> stack;
    QList<LyricLine> cues;
    QList<LyricLine> translations;
    QHash<QString, QString> agents;
    QString agent;
    QString name;
    QString translated;
    QString ns;
    LyricLine line;
    bool apple = false, body = false, inLine = false, inName = false;
    int elements = 0;
    const auto append = [](QString &target, QStringView text, bool preserve) {
        if (preserve) {
            target += text;
            return;
        }
        for (QChar c : text) {
            if (!c.isSpace())
                target += c;
            else if (!target.isEmpty() && !target.back().isSpace())
                target += ' ';
        }
    };
    while (!xml.atEnd()) {
        const auto token = xml.readNext();
        if (token == QXmlStreamReader::DTD || token == QXmlStreamReader::EntityReference)
            return {};
        if (xml.isStartElement()) {
            if (++elements > 10000 || stack.size() >= 32)
                return {};
            const auto tag = xml.name();
            const auto attrs = xml.attributes();
            if (stack.isEmpty()) {
                ns = xml.namespaceUri().toString();
                if (tag != u"tt" || (!ns.isEmpty() && ns != "http://www.w3.org/ns/ttml"))
                    return {};
            }
            for (const auto &decl : xml.namespaceDeclarations())
                apple |= decl.namespaceUri() == u"http://itunes.apple.com/lyric-ttml-extensions" ||
                         decl.namespaceUri() == u"http://music.apple.com/lyric-ttml-internal";
            Span scope = stack.isEmpty() ? Span{} : stack.last();
            scope.wordAt = -1;
            for (const auto &attr : attrs) {
                const auto key = attr.name();
                const auto value = attr.value();
                if ((key == u"timeBase" && value != u"media") || (key == u"timeContainer" && value != u"par"))
                    return {};
                if ((key == u"agent" || key == u"lang" || key == u"role") && value.size() > 256)
                    return {};
                if (key == u"lang")
                    scope.language = value.toString();
                if (key == u"agent")
                    scope.voice = value.toString();
                if (key == u"role")
                    scope.role = value.toString();
                if (key == u"space")
                    scope.preserve = value == u"preserve";
            }
            if (tag == u"agent" && !body)
                agent = attrs.value(QStringLiteral("xml:id")).toString();
            if (tag == u"name" && !agent.isEmpty()) {
                inName = true;
                name.clear();
            }
            if (tag == u"body" && xml.namespaceUri() == ns)
                body = true;
            if (body) {
                scope.ignored |= xml.namespaceUri() != ns || scope.role == "x-roman";
                const auto begin = attrs.value(QStringLiteral("begin"));
                const auto end = attrs.value(QStringLiteral("end"));
                const auto dur = attrs.value(QStringLiteral("dur"));
                const auto parent = scope.start;
                if (!begin.isNull()) {
                    scope.start = ttmlTime(begin, apple, parent);
                    scope.timed = true;
                }
                if (scope.start < parent || scope.start > maxLyricTimeMs)
                    return {};
                if (!end.isNull()) {
                    const auto stop = ttmlTime(end, apple, parent);
                    if (stop < 0)
                        return {};
                    scope.end = scope.end < 0 ? stop : std::min(scope.end, stop);
                }
                if (!dur.isNull()) {
                    const auto length = ttmlTime(dur, apple, 0);
                    if (length <= 0)
                        return {};
                    scope.end =
                        scope.end < 0 ? scope.start + length : std::min(scope.end, scope.start + length);
                }
                if (scope.end != -1 && (scope.end <= scope.start || scope.end > maxLyricTimeMs))
                    return {};
                scope.translation = scope.role == "translation" || scope.role == "x-translation";
                if (tag == u"p") {
                    if (inLine)
                        return {};
                    inLine = true;
                    line = {};
                    if (scope.timed || !end.isNull() || !dur.isNull())
                        line.startMs = scope.start;
                    line.endMs = scope.end;
                    line.voice = agents.value(scope.voice, scope.voice);
                    line.language = scope.language;
                } else if (inLine && !scope.ignored) {
                    if (tag == u"br") {
                        if (line.text.endsWith(' '))
                            line.text.chop(1);
                        line.text += '\n';
                    } else if (tag == u"span" && scope.translation && !stack.last().translation) {
                        translated = QStringLiteral("");
                    } else if (tag == u"span" && !begin.isNull() && !scope.translation) {
                        scope.wordAt = int(line.text.size());
                        scope.wordsBefore = int(line.words.size());
                    }
                }
            }
            stack.append(std::move(scope));
        } else if (xml.isCharacters() && !stack.isEmpty()) {
            const auto &s = stack.last();
            if (inName)
                name += xml.text();
            if (inLine && !s.ignored)
                append(s.translation && !translated.isNull() ? translated : line.text, xml.text(),
                       s.preserve);
        } else if (xml.isEndElement()) {
            if (stack.isEmpty())
                return {};
            const auto tag = xml.name();
            const auto s = stack.takeLast();
            if (tag == u"name" && inName) {
                inName = false;
                if (!name.trimmed().isEmpty() && name.size() <= 256)
                    agents.insert(agent, name.trimmed());
            }
            if (tag == u"agent")
                agent.clear();
            if (inLine && tag == u"span") {
                if (s.translation && !stack.isEmpty() && !stack.last().translation) {
                    if (!translated.trimmed().isEmpty())
                        line.translations.append(translated.trimmed());
                    translated = {};
                } else if (s.wordAt >= 0 && s.wordsBefore == line.words.size()) {
                    int from = s.wordAt;
                    int to = int(line.text.size());
                    while (from < to && line.text.at(from).isSpace())
                        ++from;
                    while (to > from && line.text.at(to - 1).isSpace())
                        --to;
                    if (from < to)
                        line.words.append({s.start, from, to - from});
                }
            }
            if (tag == u"p" && inLine) {
                inLine = false;
                if (!s.preserve)
                    line.text = line.text.trimmed();
                if (!std::is_sorted(line.words.cbegin(), line.words.cend(),
                                    [](const auto &a, const auto &b) { return a.startMs < b.startMs; }))
                    line.words.clear();
                if (line.startMs < 0 && !line.words.isEmpty())
                    line.startMs = line.words.first().startMs;
                if (!s.ignored && !line.text.trimmed().isEmpty() && line.startMs >= 0) {
                    if (cues.size() + translations.size() >= maxCues)
                        return {};
                    (s.translation ? translations : cues).append(line);
                }
            }
            if (tag == u"body")
                body = false;
        }
    }
    if (xml.hasError())
        return {};
    for (const auto &translation : std::as_const(translations)) {
        auto found = cues.end();
        for (auto it = cues.begin(); it != cues.end(); ++it) {
            if (it->startMs == translation.startMs &&
                (translation.voice.isEmpty() || it->voice == translation.voice)) {
                if (found != cues.end()) {
                    found = cues.end();
                    break;
                }
                found = it;
            }
        }
        if (found != cues.end())
            found->translations.append(translation.text);
        else
            cues.append(translation);
    }
    return cues;
}

}

std::optional<qint64> lyricStampPosition(const QString &text, qint64 positionMs) {
    if (positionMs < 0 || positionMs > maxLyricTimeMs || text.size() > maxLyricLength)
        return {};
    const auto offset = lrcOffset(text);
    if (!offset || positionMs + *offset < 0)
        return {};
    return positionMs + *offset;
}

QString lyricTimestamp(qint64 milliseconds) {
    return QString("[%1:%2.%3]")
        .arg(milliseconds / 60000, 2, 10, QChar('0'))
        .arg(milliseconds / 1000 % 60, 2, 10, QChar('0'))
        .arg(milliseconds % 1000, 3, 10, QChar('0'));
}

QString timedText(const QList<LyricLine> &lines) {
    QStringList rows;
    for (const auto &line : lines) {
        QStringList display{line.text};
        display.append(line.translations);
        rows.append(lyricTimestamp(line.startMs) + display.join(" · ").replace('\n', ' '));
    }
    return rows.join('\n');
}

QList<LyricLine> parseTimedLyrics(const QString &text, const QString &extension) {
    if (text.size() > maxLyricLength || text.contains(QChar::Null))
        return {};
    auto cues = extension == "srt" ? srt(text) : extension == "ttml" ? ttml(text) : lrc(text);
    std::stable_sort(cues.begin(), cues.end(),
                     [](const auto &a, const auto &b) { return a.startMs < b.startMs; });
    return cues;
}

LocalLyrics localLyrics(const Track &track) {
    if (track.isCue()) {
        if (!track.cueRevision || fileRevision(track.cuePath) != track.cueRevision ||
            (track.cueEndUs >= 0 && track.cueEndUs <= track.cueStartUs))
            return {{}, {}, {}, QObject::tr("This CUE sheet is unavailable or has changed.")};
        Track file = track;
        file.cueStartUs = -1;
        file.cueEndUs = -1;
        file.cuePath.clear();
        file.cueRevision.reset();
        auto lyrics = localLyrics(file);
        if (fileRevision(track.cuePath) != track.cueRevision)
            return {{}, {}, {}, QObject::tr("This CUE sheet changed while loading lyrics.")};
        const qint64 start = track.cueStartUs / 1000;
        const qint64 end = track.cueEndUs < 0 ? -1 : track.cueEndUs / 1000;
        lyrics.lines.removeIf(
            [&](const auto &line) { return line.startMs < start || (end >= 0 && line.startMs >= end); });
        if (lyrics.lines.isEmpty())
            return {{}, {}, {}, QObject::tr("No synchronized lyrics found for this part of the recording.")};
        for (auto &line : lyrics.lines) {
            line.startMs -= start;
            if (line.endMs >= 0)
                line.endMs = (end < 0 ? line.endMs : std::min(end, line.endMs)) - start;
            line.words.removeIf([&](const auto &word) { return end >= 0 && word.startMs >= end; });
            for (auto &word : line.words)
                word.startMs -= start;
        }
        lyrics.text = timedText(lyrics.lines);
        return lyrics;
    }
    if (fileRevision(track.path) != track.revision)
        return {{}, {}, {}, QObject::tr("This track is unavailable or has changed.")};
    const QFileInfo file(track.path);
    const auto stem = file.completeBaseName();
    const QStringList formats = {"ttml", "srt", "lrc"};
    QMultiMap<QString, QString> files;
    int audio = 0;
    QDirIterator siblings(file.absolutePath(), QDir::Files | QDir::NoSymLinks | QDir::Hidden);
    while (siblings.hasNext()) {
        const auto entry = siblings.nextFileInfo();
        if (entry.completeBaseName() != stem && entry.completeBaseName() != file.fileName() &&
            entry.fileName() != stem)
            continue;
        if (isAudioFile(entry.filePath()) && (entry.completeBaseName() == stem || entry.fileName() == stem))
            ++audio;
        if (formats.contains(entry.suffix().toLower()))
            files.insert(entry.completeBaseName() + "." + entry.suffix().toLower(), entry.filePath());
    }
    const auto prefixes = audio == 1 ? QStringList{file.fileName(), stem} : QStringList{file.fileName()};
    for (const auto &name : prefixes) {
        for (const auto &ext : formats) {
            const auto key = name + "." + ext;
            if (files.count(key) != 1)
                continue;
            const auto path = files.value(key);
            const auto data = readDocument(path, maxLyricLength * 3 + 3);
            const auto text = data ? decodeDocument(*data) : std::nullopt;
            if (!text || text->size() > maxLyricLength || text->trimmed().isEmpty())
                continue;
            auto parsed = parseTimedLyrics(*text, ext);
            if (parsed.isEmpty() && ext != "lrc")
                continue;
            if (fileRevision(track.path) != track.revision)
                return {{}, {}, {}, QObject::tr("The file changed while loading lyrics.")};
            return {QFileInfo(path).fileName(), *text, std::move(parsed), {}};
        }
    }
    QString error;
    auto text = readEmbeddedLyrics(track, &error);
    if (text.size() > maxLyricLength)
        return {{}, {}, {}, QObject::tr("The embedded lyrics are too large.")};
    return {QObject::tr("Embedded lyrics"), text, parseTimedLyrics(text, "lrc"), error};
}

}
