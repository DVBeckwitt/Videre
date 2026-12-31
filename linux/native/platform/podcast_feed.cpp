#include "podcast_feed.h"

#include <QCryptographicHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSet>
#include <QTextDocumentFragment>
#include <QXmlStreamReader>
#include <QXmlStreamWriter>

namespace videre::podcasts {

namespace {

QUrl resolve(const QUrl &base, const QString &value) {
    const QUrl link(value.trimmed(), QUrl::StrictMode);
    if (!link.isValid() || link.isEmpty())
        return {};
    if (link.isRelative())
        return base.isValid() ? base.resolved(link) : QUrl();
    return link;
}

QUrl elementBase(const QXmlStreamReader &xml, const QUrl &parent) {
    const auto base = xml.attributes().value(QStringLiteral("xml:base"));
    return base.isEmpty() ? parent : resolve(parent, base.toString());
}

bool startDocument(QXmlStreamReader &xml) {
    xml.setEntityExpansionLimit(1);
    while (!xml.atEnd()) {
        const auto token = xml.readNext();
        if (token == QXmlStreamReader::DTD)
            return false;
        if (token == QXmlStreamReader::StartElement)
            return true;
    }
    return false;
}

QString plainText(QString text, bool paragraphs = false) {
    if (text.contains('<')) {
        static const QRegularExpression hidden(
            R"(<(head|script|style|template|iframe|object|noscript|time)\b[^>]*>.*?</\1\s*>)",
            QRegularExpression::CaseInsensitiveOption | QRegularExpression::DotMatchesEverythingOption);
        static const QRegularExpression block(
            R"(</?(?:article|div|br|p|li|hr|section|h[1-6]|pre|blockquote|tr)\b[^>]*>)",
            QRegularExpression::CaseInsensitiveOption);
        static const QRegularExpression tags(R"(</?[A-Za-z][^<>]*>)");
        text.remove(hidden);
        text.replace(block, paragraphs ? "\n" : " ");
        text.remove(tags);
    }
    if (text.contains('&')) {
        text.replace('<', "&lt;");
        if (paragraphs)
            text.replace('\n', "<br>");
        text = QTextDocumentFragment::fromHtml(text).toPlainText();
    }
    if (!paragraphs)
        return text.simplified();
    QStringList lines;
    for (const auto &line : QStringView(text).tokenize(u'\n')) {
        if (!line.trimmed().isEmpty())
            lines.append(line.toString().simplified());
    }
    return lines.join('\n');
}

QString textOf(QXmlStreamReader &xml, int length = 512) {
    QString content;
    int depth = 1;
    constexpr int maxMarkup = 65536;
    while (depth && !xml.atEnd()) {
        const auto token = xml.readNext();
        if (token == QXmlStreamReader::StartElement) {
            static const QSet<QString> hidden{"script", "style", "object", "template", "iframe", "noscript"};
            if (hidden.contains(xml.name().toString().toLower())) {
                xml.skipCurrentElement();
                continue;
            }
            ++depth;
        } else if (token == QXmlStreamReader::EndElement)
            --depth;
        if (content.size() >= maxMarkup)
            continue;
        if (xml.isCharacters())
            content.append(xml.text().left(qMin<qsizetype>(xml.text().size(), maxMarkup - content.size())));
        else if (xml.isStartElement() || xml.isEndElement())
            content.append(' ');
    }
    return plainText(content).left(length);
}

int duration(const QString &text) {
    const auto fields = text.trimmed().split(':');
    if (fields.size() > 3)
        return 0;
    int result = 0;
    for (const auto &field : fields) {
        bool ok;
        const auto n = field.toUInt(&ok);
        if (!ok || n > 7 * 86400)
            return 0;
        result = result * 60 + int(n);
        if (result > 7 * 86400)
            return 0;
    }
    return result;
}

QDateTime published(QString text) {
    text = text.simplified();
    auto parsed = QDateTime::fromString(text, Qt::ISODate);
    if (parsed.isValid())
        return parsed.toUTC();
    static const QHash<QString, QString> zones{
        {"UT", "+0000"},  {"UTC", "+0000"}, {"GMT", "+0000"}, {"EDT", "-0400"},
        {"EST", "-0500"}, {"CDT", "-0500"}, {"CST", "-0600"}, {"MDT", "-0600"},
        {"MST", "-0700"}, {"PDT", "-0700"}, {"PST", "-0800"},
    };
    const auto zone = text.section(' ', -1);
    if (const auto found = zones.constFind(zone.toUpper()); found != zones.cend())
        text.replace(text.size() - zone.size(), zone.size(), *found);
    return QDateTime::fromString(text, Qt::RFC2822Date).toUTC();
}

QString mediaType(const QXmlStreamAttributes &attributes, const QUrl &url) {
    QString mime = attributes.value(QStringLiteral("type")).toString().section(';', 0, 0).trimmed().toLower();
    const QString medium = attributes.value(QStringLiteral("medium")).toString().trimmed().toLower();
    if (!medium.isEmpty() && medium != "video" && medium != "audio")
        return {};
    if (mime.startsWith("audio/") || mime.startsWith("video/"))
        return mime;
    if (!mime.isEmpty() && mime != "application/octet-stream" && mime != "binary/octet-stream" &&
        mime != "application/mp4" && mime != "application/ogg")
        return {};
    static const QHash<QString, QString> extensions{
        {"mp3", "audio/mpeg"},  {"m4a", "audio/mp4"},       {"m4b", "audio/mp4"},
        {"aac", "audio/aac"},   {"wav", "audio/wav"},       {"flac", "audio/flac"},
        {"oga", "audio/ogg"},   {"opus", "audio/opus"},     {"mp4", "video/mp4"},
        {"m4v", "video/mp4"},   {"webm", "video/webm"},     {"ogg", "audio/ogg"},
        {"ogv", "video/ogg"},   {"mov", "video/quicktime"}, {"mkv", "video/x-matroska"},
        {"mpeg", "video/mpeg"}, {"mpg", "video/mpeg"},      {"3gp", "video/3gpp"},
        {"3g2", "video/3gpp2"},
    };
    const auto ext = url.fileName().section('.', -1).toLower();
    if ((medium == "audio" && (ext == "webm" || ext == "mp4")) || (medium == "video" && ext == "ogg"))
        return medium + "/" + ext;
    return extensions.value(ext, medium.isEmpty() ? QString() : medium + "/*");
}

QByteArray digest(const QByteArray &bytes) {
    return QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex();
}

bool podcastNamespace(QStringView ns) {
    return ns == u"https://podcastindex.org/namespace/1.0" ||
           ns == u"https://github.com/Podcastindex-org/podcast-namespace/blob/main/docs/1.0.md";
}

QString episodeGuid(QString text) {
    static const QRegularExpression controls(R"([\x00-\x1F\x7F])");
    text = text.replace(controls, " ").trimmed();
    constexpr qsizetype limit = 4096;
    if (text.size() <= limit)
        return text;
    qsizetype end = 0;
    for (qsizetype count = 0; count < limit && end < text.size(); ++count)
        end += text.at(end).isHighSurrogate() ? 2 : 1;
    return text.left(end);
}

Episode parseEpisode(QXmlStreamReader &xml, const QUrl &entryBase, const QByteArray &feedId,
                     bool &missingRecording) {
    Episode episode;
    const bool atom = xml.name() == u"entry";
    bool gotGuid = false;
    QString guid;
    QString fallback;
    QUrl legacyAudio;
    enum class Origin { Enclosure, Media, Group, Alternate };
    Origin selected = Origin::Alternate;
    auto candidate = [&](const QXmlStreamAttributes &attributes, const QUrl &raw, Origin origin) {
        const auto mime = mediaType(attributes, raw);
        if (mime.isEmpty())
            return;
        const auto url = publisherUrl(raw);
        if (url.isEmpty()) {
            missingRecording = true;
            return;
        }
        // Android keeps the original explicit audio enclosure as the ID when a feed adds video.
        if (origin == Origin::Enclosure && legacyAudio.isEmpty() &&
            attributes.value(QStringLiteral("type")).trimmed().startsWith(u"audio/", Qt::CaseInsensitive))
            legacyAudio = url;
        const bool video = mime.startsWith("video/");
        const bool selectedVideo = episode.mime.startsWith("video/");
        if (episode.media.isEmpty() || (video && !selectedVideo) ||
            (video == selectedVideo && origin < selected)) {
            selected = origin;
            episode.media = url;
            episode.mime = mime;
        }
    };
    auto mediaContent = [&](const QUrl &base, Origin origin) {
        const auto attributes = xml.attributes();
        if (!attributes.hasAttribute(QStringLiteral("expression")) ||
            attributes.value(QStringLiteral("expression")) == u"full")
            candidate(attributes, resolve(base, attributes.value(QStringLiteral("url")).toString()), origin);
        xml.skipCurrentElement();
    };
    while (xml.readNextStartElement()) {
        const auto tag = xml.name();
        const auto ns = xml.namespaceUri();
        const auto attrs = xml.attributes();
        const auto base = elementBase(xml, entryBase);
        if (tag == u"title")
            episode.title = textOf(xml);
        else if (!gotGuid && tag == (atom ? u"id" : u"guid")) {
            guid = episodeGuid(xml.readElementText());
            gotGuid = true;
        } else if (tag == u"description" || (tag == u"summary" && episode.description.isEmpty()))
            episode.description = textOf(xml, 4096);
        else if (ns == u"http://search.yahoo.com/mrss/" && tag == u"content")
            mediaContent(base, Origin::Media);
        else if (ns == u"http://search.yahoo.com/mrss/" && tag == u"group") {
            while (xml.readNextStartElement()) {
                if (xml.namespaceUri() == u"http://search.yahoo.com/mrss/" && xml.name() == u"content")
                    mediaContent(elementBase(xml, base), Origin::Group);
                else
                    xml.skipCurrentElement();
            }
        } else if (tag == u"encoded" || tag == u"content")
            fallback = textOf(xml, 4096);
        else if (tag == u"duration")
            episode.seconds = duration(xml.readElementText());
        else if (tag == u"pubDate" || tag == u"published" ||
                 (tag == u"updated" && !episode.published.isValid()))
            episode.published = published(xml.readElementText());
        else if (tag == u"enclosure" ||
                 (tag == u"link" && attrs.value(QStringLiteral("rel")) == u"enclosure")) {
            const auto ref = attrs.value(tag == u"link" ? QStringLiteral("href") : QStringLiteral("url"));
            candidate(attrs, resolve(base, ref.toString()), Origin::Enclosure);
            xml.skipCurrentElement();
        } else if (podcastNamespace(ns) && tag == u"alternateEnclosure" &&
                   (!attrs.hasAttribute(QStringLiteral("rel")) ||
                    attrs.value(QStringLiteral("rel")) == u"default")) {
            while (xml.readNextStartElement()) {
                const auto source = xml.attributes();
                if (podcastNamespace(xml.namespaceUri()) && xml.name() == u"source" &&
                    (!source.hasAttribute(QStringLiteral("contentType")) ||
                     source.value(QStringLiteral("contentType")) == attrs.value(QStringLiteral("type"))))
                    candidate(attrs,
                              resolve(elementBase(xml, base), source.value(QStringLiteral("uri")).toString()),
                              Origin::Alternate);
                xml.skipCurrentElement();
            }
        } else if (podcastNamespace(ns) && tag == u"transcript" && episode.transcripts.size() < 8) {
            const auto url = publisherUrl(resolve(base, attrs.value(QStringLiteral("url")).toString()));
            const auto mime =
                attrs.value(QStringLiteral("type")).toString().section(';', 0, 0).trimmed().toLower();
            static const QSet<QString> types{"text/plain",           "text/html",       "text/vtt",
                                             "application/x-subrip", "application/srt", "application/json"};
            if (!url.isEmpty() && types.contains(mime))
                episode.transcripts.append(
                    {url, mime, attrs.value(QStringLiteral("language")).toString().left(64)});
            xml.skipCurrentElement();
        } else
            xml.skipCurrentElement();
    }
    if (episode.title.isEmpty())
        episode.title = "Untitled episode";
    if (episode.description.isEmpty())
        episode.description = fallback;
    const QByteArray identity =
        guid.isEmpty() ? (legacyAudio.isEmpty() ? episode.media : legacyAudio).toEncoded() : guid.toUtf8();
    episode.id = QString::fromLatin1(digest(feedId + '\n' + identity));
    return episode;
}

}

Feed parseFeed(const QByteArray &data, const QUrl &source, const QUrl &document) {
    Feed feed;
    feed.show.url = publisherUrl(source);
    const auto base = publisherUrl(document);
    if (feed.show.url.isEmpty() || base.isEmpty())
        return {{}, {}, "This podcast address is blocked or invalid."};
    if (data.size() > maxFeedBytes)
        return {{}, {}, "This podcast feed exceeds 4 MiB."};
    QXmlStreamReader xml(data);
    if (!startDocument(xml) || (xml.name() != u"rss" && xml.name() != u"feed"))
        return {{}, {}, "Choose a valid RSS or Atom podcast feed."};
    const bool rss = xml.name() == u"rss";
    QUrl channelBase = elementBase(xml, base);
    if (rss) {
        while (xml.readNextStartElement() && xml.name() != u"channel")
            xml.skipCurrentElement();
        if (!xml.isStartElement())
            return {{}, {}, "This RSS feed has no channel."};
        channelBase = elementBase(xml, channelBase);
    }
    QSet<QString> seen;
    const auto feedId = digest(feed.show.url.toEncoded());
    bool missingRecording = false;
    while (xml.readNextStartElement()) {
        const auto name = xml.name();
        if (name == u"title")
            feed.show.title = textOf(xml);
        else if (name == u"description" || name == u"subtitle")
            feed.show.description = textOf(xml, 4096);
        else if (name == u"author" || name == u"managingEditor")
            feed.show.author = textOf(xml);
        else if (name == (rss ? u"item" : u"entry") && feed.episodes.size() < maxEpisodes) {
            Episode episode = parseEpisode(xml, elementBase(xml, channelBase), feedId, missingRecording);
            if (!episode.media.isEmpty() && !seen.contains(episode.id)) {
                seen.insert(episode.id);
                feed.episodes.append(std::move(episode));
            }
        } else
            xml.skipCurrentElement();
    }
    while (!xml.atEnd())
        xml.readNext();
    if (xml.hasError() || feed.show.title.isEmpty())
        return {{}, {}, "This podcast feed is incomplete or invalid."};
    if (feed.episodes.isEmpty() && missingRecording)
        return {{}, {}, "This feed has no usable recordings."};
    feed.show.updated = QDateTime::currentDateTimeUtc();
    return feed;
}

Outlines parseOpml(const QByteArray &data) {
    if (data.size() > maxOpmlBytes)
        return {{}, 0, "OPML files must be at most 1 MiB."};
    QXmlStreamReader xml(data);
    if (!startDocument(xml) || xml.name() != u"opml")
        return {{}, 0, "Choose a valid OPML file."};
    Outlines outlines;
    QSet<QUrl> seen;
    bool body = false;
    while (xml.readNextStartElement()) {
        if (xml.name() != u"body") {
            xml.skipCurrentElement();
            continue;
        }
        body = true;
        int depth = 1;
        while (depth && !xml.atEnd()) {
            xml.readNext();
            if (xml.isEndElement())
                --depth;
            if (!xml.isStartElement())
                continue;
            ++depth;
            if (xml.name() != u"outline" || !xml.attributes().hasAttribute(QStringLiteral("xmlUrl")))
                continue;
            const auto attributes = xml.attributes();
            Subscription show;
            show.url = publisherUrl(
                QUrl(attributes.value(QStringLiteral("xmlUrl")).toString().trimmed(), QUrl::StrictMode));
            if (seen.contains(show.url))
                continue;
            if (show.url.isEmpty())
                ++outlines.rejected;
            else {
                seen.insert(show.url);
                show.title = attributes.value(QStringLiteral("title")).toString().trimmed().left(300);
                if (show.title.isEmpty())
                    show.title = attributes.value(QStringLiteral("text")).toString().trimmed().left(300);
                outlines.shows.append(std::move(show));
            }
            if (seen.size() + outlines.rejected > maxSubscriptions)
                return {{}, 0, "An OPML file can contain up to 1,000 feeds."};
        }
    }
    while (!xml.atEnd())
        xml.readNext();
    if (!body || xml.hasError())
        return {{}, 0, "Choose a valid OPML file."};
    return outlines;
}

QByteArray writeOpml(const QList<Subscription> &shows) {
    QByteArray data;
    QXmlStreamWriter xml(&data);
    xml.setAutoFormatting(true);
    xml.writeStartDocument();
    xml.writeStartElement("opml");
    xml.writeAttribute("version", "2.0");
    xml.writeStartElement("body");
    for (const auto &show : shows) {
        xml.writeEmptyElement("outline");
        xml.writeAttribute("type", "rss");
        xml.writeAttribute("text", show.title);
        xml.writeAttribute("title", show.title);
        xml.writeAttribute("xmlUrl", show.url.toString(QUrl::FullyEncoded));
    }
    xml.writeEndElement();
    xml.writeEndElement();
    xml.writeEndDocument();
    return data;
}

QString transcriptText(const QByteArray &data, const QString &mime) {
    if (data.size() > maxFeedBytes)
        return {};
    static const QRegularExpression controls(R"([\x00-\x08\x0B\x0C\x0E-\x1F\x7F])");
    if (mime == "application/json") {
        const auto doc = QJsonDocument::fromJson(data);
        const auto segments = doc.isArray() ? doc.array() : doc.object().value("segments").toArray();
        QString result;
        QString speaker;
        for (const auto &segment : segments) {
            const auto part = segment.toObject();
            const auto text = part.value("body").toString().remove(controls).trimmed();
            if (text.isEmpty())
                continue;
            const auto name = part.value("speaker").toString().remove(controls).trimmed();
            if (result.isEmpty() || name != speaker) {
                if (!result.isEmpty())
                    result.append("\n\n");
                if (!name.isEmpty())
                    result.append(name + ": ");
                speaker = name;
            } else
                result.append(' ');
            result.append(text);
        }
        return result;
    }
    auto text = QString::fromUtf8(data).replace("\r\n", "\n").replace('\r', '\n').remove(controls).trimmed();
    if (mime == "text/html")
        return plainText(std::move(text), true);
    if (mime == "text/plain")
        return text;
    if (mime != "text/vtt" && mime != "application/srt" && mime != "application/x-subrip")
        return {};
    static const QRegularExpression voice(R"(^<v\s+([^>]+)>)");
    static const QRegularExpression timing(R"(^(?:\d+:)?\d\d:\d\d[.,]\d{3}\s+-->\s+)");
    QStringList lines;
    bool caption = false;
    bool skip = false;
    for (const auto part : QStringView(text).tokenize(u'\n')) {
        const auto line = part.trimmed();
        if (line.isEmpty()) {
            caption = false;
            skip = false;
        } else if (!skip && !caption) {
            skip = line.startsWith(u"NOTE") || line == u"STYLE" || line == u"REGION";
            caption = timing.match(line.toString()).hasMatch();
        } else if (caption) {
            const auto content = plainText(line.toString().replace(voice, "\\1: "));
            if (!content.isEmpty())
                lines.append(content);
        }
    }
    return lines.join('\n');
}

}
