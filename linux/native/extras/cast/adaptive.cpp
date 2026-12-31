#include "adaptive.h"

#include <QJsonArray>
#include <QRegularExpression>
#include <QXmlStreamWriter>

namespace videre::cast {
namespace {

constexpr int videoLimit = 8;
constexpr int audioLimit = 3;

int number(const QJsonValue &value) {
    return value.isString() ? value.toString().toInt() : value.toInt();
}

bool validRanges(const QString &init, const QString &index, qint64 length) {
    static const QRegularExpression pattern(R"(\A([0-9]{1,18})-([0-9]{1,18})\z)");
    const auto first = pattern.match(init);
    const auto second = pattern.match(index);
    if (!first.hasMatch() || !second.hasMatch() || first.captured(1) != "0")
        return false;
    const auto start = second.captured(1).toLongLong();
    const auto end = second.captured(2).toLongLong();
    return first.captured(2).toLongLong() + 1 == start && start <= end && end < length;
}

struct Representation {
    int tag;
    int bitrate;
    QString codec;
    QString init;
    QString index;
    int width = 0;
    int height = 0;
    int fps = 0;
};

std::optional<Representation> parseTrack(const Stream &stream, const QJsonObject &track) {
    Representation result{number(track.value("itag")),
                          number(track.value("bitrate")),
                          {},
                          track.value("init").toString(),
                          track.value("index").toString()};
    if (result.tag <= 0 || result.bitrate <= 0 || !validRanges(result.init, result.index, stream.size))
        return std::nullopt;
    const auto type = track.value("type").toString().trimmed();
    if (stream.audioOnly && stream.mime == "audio/mp4") {
        static const QRegularExpression aac(R"(\Aaudio/mp4;\s*codecs="mp4a\.40\.2"\z)");
        if (!aac.match(type).hasMatch())
            return std::nullopt;
        result.codec = "mp4a.40.2";
        return result;
    }
    if (!stream.videoOnly || stream.mime != "video/mp4")
        return std::nullopt;
    static const QRegularExpression avc(
        R"codec(\Avideo/mp4;\s*codecs="(avc1\.(?:42|4[dD]|64)[a-fA-F0-9]{2}([a-fA-F0-9]{2}))"\z)codec");
    static const QRegularExpression dimensions(R"(\A([0-9]+)x([0-9]+)\z)");
    const auto codec = avc.match(type);
    const auto size = dimensions.match(track.value("size").toString());
    if (!codec.hasMatch() || !size.hasMatch())
        return std::nullopt;
    const auto level = codec.captured(2).toInt(nullptr, 16);
    result.width = size.captured(1).toInt();
    result.height = size.captured(2).toInt();
    result.fps = number(track.value("fps"));
    if (level < 1 || level > 42 || result.width < 1 || result.width > 1920 || result.height < 1 ||
        result.height > 1080 || result.fps < 0 || result.fps > 60)
        return std::nullopt;
    result.codec = codec.captured(1);
    return result;
}

void writeTrack(QXmlStreamWriter &xml, const Representation &track, const QByteArray &name) {
    xml.writeStartElement("Representation");
    xml.writeAttribute("id", QString::number(track.tag));
    xml.writeAttribute("bandwidth", QString::number(track.bitrate));
    xml.writeAttribute("codecs", track.codec);
    if (track.width) {
        xml.writeAttribute("width", QString::number(track.width));
        xml.writeAttribute("height", QString::number(track.height));
        if (track.fps > 0)
            xml.writeAttribute("frameRate", QString::number(track.fps));
    }
    xml.writeTextElement("BaseURL", QString::fromLatin1(name));
    xml.writeStartElement("SegmentBase");
    xml.writeAttribute("indexRange", track.index);
    xml.writeEmptyElement("Initialization");
    xml.writeAttribute("range", track.init);
    xml.writeEndElement();
    xml.writeEndElement();
}

void writeCaption(QXmlStreamWriter &xml, const Stream &caption) {
    xml.writeStartElement("AdaptationSet");
    xml.writeAttribute("contentType", "text");
    xml.writeAttribute("mimeType", "text/vtt");
    static const QRegularExpression code(R"(\A[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8}){0,4}\z)");
    if (code.match(caption.language).hasMatch())
        xml.writeAttribute("lang", caption.language);
    xml.writeEmptyElement("Role");
    xml.writeAttribute("schemeIdUri", "urn:mpeg:dash:role:2011");
    xml.writeAttribute("value", "subtitle");
    xml.writeStartElement("Representation");
    xml.writeAttribute("id", "subtitle");
    xml.writeAttribute("bandwidth", "256");
    xml.writeTextElement("BaseURL", "caption.vtt");
    xml.writeEndElement();
    xml.writeEndElement();
}

}

std::optional<Media> adaptiveMedia(const Source &source, qint64 durationMs) {
    const auto metadata = source.extra.value("castTracks").toArray();
    if (!source.lease || !source.error.isEmpty() || source.item.kind != Kind::Video || source.item.live ||
        durationMs <= 0 || metadata.isEmpty() || metadata.size() != source.formats.size())
        return std::nullopt;
    Media result;
    result.owner = source;
    QSet<int> selected;
    QXmlStreamWriter xml(&result.manifest);
    xml.writeStartDocument();
    xml.writeStartElement("MPD");
    xml.writeDefaultNamespace("urn:mpeg:dash:schema:mpd:2011");
    xml.writeAttribute("type", "static");
    xml.writeAttribute("profiles", "urn:mpeg:dash:profile:isoff-on-demand:2011");
    xml.writeAttribute("minBufferTime", "PT1.5S");
    xml.writeAttribute("mediaPresentationDuration", QString("PT%1S").arg(durationMs / 1000.0, 0, 'f', 3));
    xml.writeStartElement("Period");
    xml.writeAttribute("start", "PT0S");
    for (bool audio : {false, true}) {
        xml.writeStartElement("AdaptationSet");
        xml.writeAttribute("mimeType", audio ? "audio/mp4" : "video/mp4");
        int count = 0;
        QString language;
        for (qsizetype i = 0; i < source.formats.size(); ++i) {
            const auto &stream = source.formats.at(i);
            if (stream.audioOnly != audio || (audio && count > 0 && language != stream.language) ||
                !leasedTrack(stream, source))
                continue;
            const auto track = parseTrack(stream, metadata.at(i).toObject());
            if (!track || selected.contains(track->tag))
                continue;
            selected.insert(track->tag);
            const auto name = "media/" + QByteArray::number(track->tag);
            result.tracks.insert(name, stream);
            writeTrack(xml, *track, name);
            language = stream.language;
            if (++count == (audio ? audioLimit : videoLimit))
                break;
        }
        if (count == 0)
            return std::nullopt;
        xml.writeEndElement();
    }
    for (const auto &caption : source.subtitles) {
        if (caption.mime == "text/vtt" && leasedTrack(caption, source)) {
            result.tracks.insert("caption.vtt", caption);
            writeCaption(xml, caption);
            break;
        }
    }
    xml.writeEndElement();
    xml.writeEndElement();
    xml.writeEndDocument();
    if (xml.hasError())
        return std::nullopt;
    return result;
}

}
