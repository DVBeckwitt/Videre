#include "stream_hls.h"

#include <QMap>
#include <QRegularExpression>
#include <QSet>

namespace videre::hls {
namespace {

using Attributes = QMap<QByteArray, QByteArray>;

Attributes attributes(const QByteArray &line) {
    Attributes parts;
    static const QRegularExpression pair(
        QStringLiteral(R"(([A-Z0-9-]+)=("[^"\x00-\x1f\\]*"|[a-zA-Z0-9./-]+)(?:,|$))"));
    const QString text = QString::fromUtf8(line);
    qsizetype offset = 0;
    while (offset < text.size()) {
        const auto match = pair.match(text, offset, QRegularExpression::NormalMatch,
                                      QRegularExpression::AnchorAtOffsetMatchOption);
        if (!match.hasMatch())
            return {};
        const auto key = match.captured(1).toLatin1();
        if (parts.contains(key))
            return {};
        parts.insert(key, match.captured(2).toUtf8());
        offset = match.capturedEnd();
    }
    return parts;
}

QByteArray quoted(const QByteArray &value) {
    return value.size() >= 2 && value.startsWith('"') && value.endsWith('"') ? value.mid(1, value.size() - 2)
                                                                             : QByteArray{};
}

QByteArray render(const Attributes &attributes, const QList<QByteArray> &allowed) {
    QList<QByteArray> output;
    for (const auto &key : allowed) {
        const auto value = attributes.value(key);
        if (!value.isEmpty()) {
            if (key != "URI" && value.contains("://"))
                return {};
            output.append(key + "=" + value);
        }
    }
    return output.join(',');
}

}

QByteArray rewrite(const QByteArray &body, Part type, const LocalUrl &localUrl) {
    if (body.size() > maximumPlaylistBytes || body.contains('\0'))
        return {};
    const auto lines = body.split('\n');
    if (lines.isEmpty() || lines.first().trimmed() != "#EXTM3U")
        return {};

    static const QRegularExpression duration(QStringLiteral(R"(^[0-9]+(?:\.[0-9]+)?$)"));
    static const QRegularExpression byteRange(QStringLiteral(R"(^[0-9]+(?:@[0-9]+)?$)"));
    static const QRegularExpression integer(QStringLiteral(
        R"(^#EXT-X-(?:VERSION|MEDIA-SEQUENCE|TARGETDURATION|DISCONTINUITY-SEQUENCE):[0-9]+$)"));
    static const QSet<QByteArray> flags{
        "#EXT-X-INDEPENDENT-SEGMENTS", "#EXT-X-DISCONTINUITY",       "#EXT-X-ENDLIST",
        "#EXT-X-PLAYLIST-TYPE:VOD",    "#EXT-X-PLAYLIST-TYPE:EVENT", "#EXT-X-GAP"};
    QSet<QByteArray> externalAudioGroups;
    if (type == Part::Root && body.contains("#EXT-X-MEDIA:")) {
        for (const auto &raw : lines) {
            const auto line = raw.trimmed();
            if (!line.startsWith("#EXT-X-MEDIA:") || !line.contains("URI="))
                continue;
            const auto values = attributes(line.mid(line.indexOf(':') + 1));
            if (values.value("TYPE") == "AUDIO" && values.contains("URI"))
                externalAudioGroups.insert(values.value("GROUP-ID"));
        }
    }
    bool hasMaster = false;
    bool hasMedia = false;
    bool hasDuration = false;
    bool fragmented = false;
    Part pending = Part::None;
    int emitted = 0;
    QByteArray playlist = "#EXTM3U\n";
    for (qsizetype i = 1; i < lines.size(); ++i) {
        const auto line = lines[i].trimmed();
        if (line.isEmpty())
            continue;
        if (!line.startsWith('#')) {
            if (pending == Part::None)
                return {};
            const auto local = localUrl(line, pending);
            if (local.isEmpty())
                return {};
            playlist += local + '\n';
            pending = Part::None;
            ++emitted;
            continue;
        }
        if (line.contains('\r') || line == "#EXTM3U")
            return {};
        if (line.startsWith("#EXT-X-STREAM-INF:") || line.startsWith("#EXT-X-MEDIA:")) {
            if (type != Part::Root || hasMedia || pending != Part::None)
                return {};
            hasMaster = true;
            const bool variant = line.startsWith("#EXT-X-STREAM-INF:");
            auto values = attributes(line.mid(line.indexOf(':') + 1));
            QByteArray output;
            if (variant) {
                if (!values.value("BANDWIDTH").toULongLong())
                    return {};
                output = render(values, {"BANDWIDTH", "AVERAGE-BANDWIDTH", "CODECS", "RESOLUTION",
                                         "FRAME-RATE", "AUDIO"});
                pending = externalAudioGroups.contains(values.value("AUDIO")) ? Part::VideoVariant
                                                                              : Part::MuxedVariant;
            } else {
                if (values.isEmpty())
                    return {};
                if (values.value("TYPE") != "AUDIO")
                    continue;
                if (quoted(values.value("GROUP-ID")).isEmpty() || quoted(values.value("NAME")).isEmpty())
                    return {};
                if (values.contains("URI")) {
                    const auto url = localUrl(quoted(values.value("URI")), Part::AudioVariant);
                    if (url.isEmpty())
                        return {};
                    values.insert("URI", "\"" + url + "\"");
                }
                output = render(values, {"TYPE", "GROUP-ID", "NAME", "LANGUAGE", "DEFAULT", "AUTOSELECT",
                                         "CHANNELS", "URI"});
            }
            if (output.isEmpty())
                return {};
            playlist += line.left(line.indexOf(':') + 1) + output + '\n';
        } else if (line.startsWith("#EXTINF:")) {
            if (hasMaster || pending != Part::None)
                return {};
            const auto seconds = line.mid(8).split(',').first();
            if (!duration.match(QString::fromLatin1(seconds)).hasMatch())
                return {};
            hasMedia = true;
            pending = fragmented ? Part::Fragment : Part::Segment;
            playlist += "#EXTINF:" + seconds + ",\n";
        } else if (line.startsWith("#EXT-X-MAP:")) {
            if (hasMaster || pending != Part::None)
                return {};
            auto values = attributes(line.mid(line.indexOf(':') + 1));
            const auto url = localUrl(quoted(values.value("URI")), Part::Initialization);
            if (url.isEmpty())
                return {};
            playlist += "#EXT-X-MAP:URI=\"" + url + "\"";
            if (values.contains("BYTERANGE")) {
                const auto range = quoted(values.value("BYTERANGE"));
                if (!byteRange.match(QString::fromLatin1(range)).hasMatch())
                    return {};
                playlist += ",BYTERANGE=\"" + range + "\"";
            }
            playlist += '\n';
            fragmented = true;
            hasMedia = true;
        } else if (line.startsWith("#EXT-X-BYTERANGE:")) {
            if (hasMaster || pending == Part::None ||
                !byteRange.match(QString::fromLatin1(line.mid(line.indexOf(':') + 1))).hasMatch())
                return {};
            playlist += line + '\n';
        } else if (flags.contains(line) || integer.match(QString::fromLatin1(line)).hasMatch()) {
            hasDuration |=
                line.startsWith("#EXT-X-TARGETDURATION:") && line.mid(line.indexOf(':') + 1).toUInt() > 0;
            playlist += line + '\n';
        } else if (line.startsWith("#EXT-X-") && line != "#EXT-X-KEY:METHOD=NONE" &&
                   (line.startsWith("#EXT-X-KEY:") || line.startsWith("#EXT-X-SESSION-KEY:") ||
                    line.contains("URI=") || line.startsWith("#EXT-X-SKIP:"))) {
            return {};
        }
    }
    if (pending != Part::None || emitted == 0 || (!hasMaster && !hasDuration))
        return {};
    return playlist;
}

}
