#include "network/catalog.h"
#include "core/community_rules.h"
#include "core/durable.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QRegularExpression>
#include <QSet>
#include <QTextDocumentFragment>
#include <QUrlQuery>
#include <algorithm>
#include <cmath>
#include <limits>

namespace videre::catalog {
namespace {

constexpr int feedPageSize = 20;

QString translate(const char *text) {
    return QCoreApplication::translate("Catalog", text);
}

bool identifier(QStringView id) {
    return !id.isEmpty() && id.size() <= 128 && std::all_of(id.cbegin(), id.cend(), [](QChar c) {
        return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' ||
               c == '_';
    });
}

bool videoId(QStringView id) {
    return id.size() == 11 && identifier(id);
}

QString authorId(const QJsonObject &data) {
    const auto value = data.value(u"authorId");
    const auto id = value.toString();
    if (!id.isEmpty())
        return identifier(id) ? id : community::normalizeChannelId(id);
    if (!value.isUndefined() && !value.isNull() && !value.isString())
        return {};
    return community::parseAuthorUrl(data.value(u"authorUrl").toString()).id;
}

bool validCursor(QStringView token) {
    constexpr int maxCursorLength = 8192;
    return token.size() <= maxCursorLength && std::none_of(token.begin(), token.end(), [](QChar c) {
        return c.isSpace() || c.unicode() < 0x20 || c.unicode() == 0x7f;
    });
}

bool albumId(QStringView id) {
    return id.startsWith(u"OLAK5uy_") && id.size() > 8 && identifier(id);
}

QString playlistId(QString id) {
    if (id.startsWith("VL") && id.size() > 2)
        id.remove(0, 2);
    return id;
}

QString searchType(const Query &query) {
    return query.options.value("type").toString("all").toLower();
}

bool music(const Query &query) {
    return query.type == QueryType::MusicSearch || query.type == QueryType::MusicHome ||
           query.type == QueryType::Artist || query.type == QueryType::Album ||
           query.options.value("music").toBool();
}

bool authenticated(const Query &query) {
    return query.type == QueryType::Feed || query.type == QueryType::Subscriptions ||
           (query.type == QueryType::Playlist && query.options.value("authenticated").toBool());
}

bool mix(const Query &query) {
    return query.type == QueryType::Playlist && !authenticated(query) &&
           (query.options.value("mix").toBool() ||
            (query.id.startsWith("RD") && !query.id.startsWith("RDCLAK5uy_")));
}

}

Request request(const Query &query, const QString &region, const QString &language) {
    const auto invalid = [] { return Request{{}, false, translate("Invalid catalog request.")}; };
    const auto accountOption = query.options.value("authenticated");
    if (query.page < 1 || (!accountOption.isUndefined() && !accountOption.isBool()) ||
        (accountOption.toBool() && !authenticated(query)))
        return invalid();

    QString endpoint;
    QUrlQuery parameters;
    auto add = [&](const QString &name, const QString &value) {
        if (!value.isEmpty())
            parameters.addQueryItem(name, QString::fromLatin1(QUrl::toPercentEncoding(value)));
    };
    const auto page = QString::number(query.page);
    const auto tab = query.options.value("tab").toString();
    const auto country = query.options.value("region").toString(region).toUpper();
    const auto text = query.text.trimmed();
    const auto &id = query.id;
    const bool account = authenticated(query);
    switch (query.type) {
    case QueryType::SponsorSegments:
        return invalid();
    case QueryType::Popular:
        endpoint = "popular";
        break;
    case QueryType::Trending:
    case QueryType::MusicHome:
        endpoint = "trending";
        add("region", country);
        add("type", query.type == QueryType::MusicHome ? "Music" : query.options.value("type").toString());
        break;
    case QueryType::Search:
    case QueryType::MusicSearch:
    case QueryType::Suggestions: {
        if (text.isEmpty())
            return invalid();
        add("q", text);
        if (query.type == QueryType::Suggestions) {
            endpoint = "search/suggestions";
            break;
        }
        endpoint = "search";
        auto type = searchType(query);
        if (type == "songs" || type == "song")
            type = "video";
        else if (type == "artists" || type == "artist")
            type = "channel";
        else if (type == "albums" || type == "album" || type == "playlists")
            type = "playlist";
        add("type", type);
        add("page", page);
        add("region", country);
        for (const auto key : {"sort", "date", "duration", "features"}) {
            const auto filter = query.options.value(key).toString();
            if (filter != "any")
                add(key, filter);
        }
        break;
    }
    case QueryType::Video:
        if (!videoId(id))
            return invalid();
        endpoint = "videos/" + id;
        add("local", "true");
        break;
    case QueryType::Channel:
    case QueryType::Artist:
        if (!identifier(id))
            return invalid();
        endpoint = "channels/" + id;
        if (tab == "search") {
            if (text.isEmpty())
                return invalid();
            endpoint += "/search";
            add("q", text);
            add("page", page);
        } else if (tab == "videos" || tab == "shorts" || tab == "streams" || tab == "playlists" ||
                   tab == "releases") {
            const auto sort = query.options.value("sort").toString();
            if (!validCursor(query.continuation) ||
                (tab == "videos" && !sort.isEmpty() && sort != "newest" && sort != "oldest" && sort != "popular"))
                return invalid();
            endpoint += "/" + tab;
            add("continuation", query.continuation);
            add("sort_by", sort);
        } else if (!tab.isEmpty()) {
            return invalid();
        }
        break;
    case QueryType::Playlist:
    case QueryType::Album: {
        const auto list = account ? id : playlistId(id);
        if (account && list.isEmpty()) {
            endpoint = "auth/playlists";
            break;
        }
        if (!identifier(list))
            return invalid();
        if (mix(query)) {
            endpoint = "mixes/" + list;
            add("continuation", query.continuation);
        } else {
            endpoint = (account ? "auth/playlists/" : "playlists/") + list;
            add("page", page);
        }
        break;
    }
    case QueryType::Comments:
        if (!videoId(id) || !validCursor(query.continuation))
            return invalid();
        endpoint = "comments/" + id;
        add("continuation", query.continuation);
        add("sort_by", query.options.value("sort").toString());
        add("source", query.options.value("source").toString());
        break;
    case QueryType::Lyrics:
        if (!videoId(id))
            return invalid();
        endpoint = "transcripts/" + id;
        add("label", query.options.value("label").toString());
        break;
    case QueryType::Subscriptions:
        endpoint = "auth/subscriptions";
        break;
    case QueryType::Feed:
        if (!tab.isEmpty() && tab != "history")
            return invalid();
        endpoint = tab == "history" ? "auth/history" : "auth/feed";
        add("page", page);
        add("max_results", QString::number(feedPageSize));
        break;
    }
    add("hl", language);
    QUrl relative;
    relative.setPath("/api/v1/" + endpoint);
    relative.setQuery(parameters);
    return {relative, account, {}};
}

namespace {

qint64 integer(const QJsonValue &value, qint64 fallback = 0) {
    if (!value.isString())
        return value.toInteger(fallback);
    bool ok = false;
    const auto number = value.toString().toLongLong(&ok);
    return ok ? number : fallback;
}

QString plainText(QString value) {
    if (!value.contains('&'))
        return value;
    value.replace('<', "&lt;");
    return QTextDocumentFragment::fromHtml("<pre>" + value + "</pre>").toPlainText();
}

QString description(const QJsonObject &row, QStringView key = u"description",
                    QStringView htmlKey = u"descriptionHtml") {
    const auto text = row.value(key).toString().trimmed();
    if (!text.isEmpty())
        return text;
    auto html = row.value(htmlKey).toString();
    if (html.isEmpty())
        return {};
    static const QRegularExpression breaks("<(?:br\\s*/?|/p|/div)>",
                                           QRegularExpression::CaseInsensitiveOption);
    static const QRegularExpression tags("<[^>]*>");
    html.replace(breaks, "\n");
    html.remove(tags);
    return plainText(html).trimmed();
}

bool reportsError(const QJsonValue &value) {
    if (value.isString())
        return !value.toString().isEmpty();
    if (value.isDouble())
        return value.toDouble() != 0;
    if (value.isBool())
        return value.toBool();
    return value.isObject() || value.isArray();
}

bool reportsError(const QJsonObject &data) {
    return reportsError(data.value("error")) || reportsError(data.value("errorCode"));
}

bool restricted(const QJsonObject &data) {
    if (unlistedOrigin(data))
        return true;
    const auto title = data.value("title").toString().trimmed().toLower();
    return title == "[private video]" || title == "[deleted video]";
}

QUrl artwork(const Instance &instance, const QString &source) {
    const QUrl image(source, QUrl::StrictMode);
    if (!image.isValid() || !image.userInfo().isEmpty() ||
        (!image.scheme().isEmpty() && image.scheme() != "https" && image.scheme() != "http"))
        return {};

    auto url = instance.url.adjusted(QUrl::StripTrailingSlash);
    auto path = image.path(QUrl::FullyEncoded);
    if (!path.startsWith('/'))
        path.prepend('/');
    const auto prefix = url.path(QUrl::FullyEncoded);
    if (!prefix.isEmpty() && path.startsWith(prefix + '/'))
        path.remove(0, prefix.size());
    const auto host = image.host();
    if (host == "yt3.ggpht.com" || host == "yt3.googleusercontent.com" || host == "lh3.googleusercontent.com")
        path.prepend("/ggpht");
    if (path.startsWith("/vi_webp/") && path.endsWith(".webp"))
        path = "/vi/" + path.mid(9).chopped(5) + ".jpg";

    static const QRegularExpression route(
        R"(^/(?:(?:vi|s_p|pl_c|tvfilm_banner)/[A-Za-z0-9_-]+/[A-Za-z0-9_-]+\.(?:jpg|jpeg|png)|ggpht/[A-Za-z0-9_-]+(?:/[A-Za-z0-9_-]+)*(?:=[A-Za-z0-9_,-]+)?)$)");
    if (!route.match(path).hasMatch())
        return {};
    url.setPath(prefix + path, QUrl::StrictMode);
    return url;
}

QUrl thumbnail(const Instance &instance, const QJsonArray &images) {
    if (images.isEmpty())
        return {};
    constexpr int cardWidth = 320;
    const auto better = [](int width, int current) {
        return current < cardWidth ? width > current : width >= cardWidth && width < current;
    };
    const auto widthAt = [&](qsizetype index) {
        return images.at(index).toObject().value(QLatin1String("width")).toInt();
    };
    const auto artworkAt = [&](qsizetype index) {
        return artwork(instance, images.at(index).toObject().value(QLatin1String("url")).toString());
    };
    if (images.size() == 1)
        return artworkAt(0);

    qsizetype preferred = 0;
    int bestWidth = widthAt(0);
    for (qsizetype i = 1; i < images.size() && bestWidth != cardWidth; ++i) {
        const auto width = widthAt(i);
        if (better(width, bestWidth)) {
            preferred = i;
            bestWidth = width;
        }
    }
    auto best = artworkAt(preferred);
    if (!best.isEmpty())
        return best;

    for (qsizetype i = 0; i < images.size(); ++i) {
        if (i == preferred)
            continue;
        const auto width = widthAt(i);
        if (!best.isEmpty() && !better(width, bestWidth))
            continue;
        const auto url = artworkAt(i);
        if (url.isEmpty())
            continue;
        best = url;
        bestWidth = width;
        if (bestWidth == cardWidth)
            break;
    }
    return best;
}

void copyCount(const QJsonObject &source, QJsonObject &target, const char *key) {
    const auto name = QLatin1String(key);
    const auto count = integer(source.value(name), -1);
    if (count >= 0)
        target.insert(name, count);
}

QJsonObject details(const QJsonObject &data, Kind kind) {
    QJsonObject extra;
    if (kind != Kind::Comment) {
        if (restricted(data))
            extra.insert("isListed", false);
        else if (data.contains("isListed"))
            extra.insert("isListed", true);
        const auto authorUrl = community::canonicalAuthorUrl(data.value("authorUrl").toString());
        if (!authorUrl.isEmpty())
            extra.insert("authorUrl", authorUrl);
    }
    for (const auto key : {"viewCount", "likeCount", "dislikeCount", "subCount", "videoCount", "index",
                           "premiereTimestamp", "commentCount"})
        copyCount(data, extra, key);
    for (const auto key : {"publishedText", "viewCountText", "subCountText", "genre", "indexId"}) {
        const auto name = QLatin1String(key);
        const auto text = data.value(name).toString();
        if (!text.isEmpty())
            extra.insert(name, text);
    }
    for (const auto key : {"isUpcoming", "authorVerified", "isShort", "isPinned", "isEdited"}) {
        const auto name = QLatin1String(key);
        const auto flag = data.value(name);
        if (flag.isBool())
            extra.insert(name, flag);
    }
    constexpr int maxKeywords = 64;
    constexpr int keywordLength = 100;
    QJsonArray keywords;
    const auto tags = data.value("keywords").toArray();
    for (qsizetype i = 0; i < qMin<qsizetype>(maxKeywords, tags.size()); ++i) {
        auto text = tags.at(i).toString().left(keywordLength);
        if (!text.isEmpty() && text.back().isHighSurrogate())
            text.chop(1);
        if (!text.isEmpty())
            keywords.append(text);
    }
    if (!keywords.isEmpty())
        extra.insert("keywords", keywords);
    const auto published = data.value("published");
    auto seconds = integer(published, -1);
    if (seconds < 0 && published.isString()) {
        const auto date = QDateTime::fromString(published.toString(), Qt::ISODate);
        if (date.isValid())
            seconds = date.toSecsSinceEpoch();
    }
    if (seconds >= 0)
        extra.insert("published", seconds);
    return extra;
}

void addChapters(MediaItem &item, const QJsonArray &chapters) {
    QMap<qint64, QString> sorted;
    for (const auto &entry : chapters) {
        auto row = entry.toObject();
        if (row.contains("chapterRenderer"))
            row = row.value("chapterRenderer").toObject();
        else if (row.contains("macroMarkersListItemRenderer"))
            row = row.value("macroMarkersListItemRenderer").toObject();
        const auto label = row.value("title");
        auto title = label.toString(row.value("name").toString());
        if (label.isObject()) {
            const auto value = label.toObject();
            title = value.value("simpleText").toString();
            if (title.isEmpty()) {
                for (const auto &run : value.value("runs").toArray())
                    title += run.toObject().value("text").toString();
            }
        }
        title = title.trimmed();
        if (title.isEmpty())
            continue;
        qint64 start = -1;
        for (const auto key : {"startMs", "startTimeMs", "startTimeMillis", "startTimeMilliseconds",
                               "timeRangeStartMillis", "startTimeSeconds", "startSeconds"}) {
            if (!row.contains(key))
                continue;
            start = integer(row.value(key), -1);
            if (QByteArrayView(key).endsWith("Seconds"))
                start = start < 0 || start > std::numeric_limits<qint64>::max() / 1000 ? -1 : start * 1000;
            break;
        }
        if (start >= 0 && (item.durationMs == 0 || start < item.durationMs) && !sorted.contains(start))
            sorted.insert(start, title);
    }
    if (sorted.isEmpty())
        return;
    QJsonArray result;
    for (auto it = sorted.cbegin(); it != sorted.cend(); ++it)
        result.append(QJsonObject{{"title", it.value()}, {"startMs", it.key()}});
    item.extra.insert("chapters", result);
}

void descriptionChapters(MediaItem &item) {
    if (item.extra.contains("chapters") || item.durationMs <= 0 || !item.description.contains(':'))
        return;
    static const QRegularExpression line(
        R"(^[ \t]*(?:[-*•]\h*)?(?:\d{1,3}[.)]\h+)?[\[(]?(?:(\d{1,3}):)?([0-5]?\d):([0-5]\d)[\])]?\h+(?:[-–—|]\h+)?([^\r\n]+))",
        QRegularExpression::MultilineOption);
    auto matches = line.globalMatch(item.description);
    QJsonArray chapters;
    qint64 previous = -1;
    while (matches.hasNext()) {
        const auto match = matches.next();
        const qint64 start = (match.capturedView(1).toLongLong() * 3600 +
                              match.capturedView(2).toLongLong() * 60 + match.capturedView(3).toLongLong()) *
                             1000;
        if ((chapters.isEmpty() && start != 0) || start <= previous || start >= item.durationMs)
            continue;
        const auto title = match.captured(4).trimmed();
        if (title.isEmpty() || title.startsWith("https://") || title.startsWith("http://"))
            continue;
        chapters.append(QJsonObject{{"title", title}, {"startMs", start}});
        previous = start;
    }
    if (chapters.size() >= 2)
        item.extra.insert("chapters", chapters);
}

void addCaptions(MediaItem &item, const QJsonArray &captions) {
    QJsonArray labels;
    for (const auto &entry : captions) {
        const auto caption = entry.toObject();
        const auto label = caption.value("label").toString().trimmed();
        if (!label.isEmpty())
            labels.append(QJsonObject{
                {"label", label},
                {"languageCode",
                 caption.value("languageCode").toString(caption.value("language_code").toString())}});
    }
    if (!labels.isEmpty())
        item.extra.insert("captions", labels);
}

void addMusic(MediaItem &item, const QJsonObject &metadata) {
    if (!metadata.isEmpty()) {
        const auto title = metadata.value("title").toString().trimmed();
        const auto artist = metadata.value("artist").toString().trimmed();
        if (!title.isEmpty())
            item.title = title;
        if (!artist.isEmpty())
            item.author = artist;
        item.album = metadata.value("album").toString();
        const auto album = metadata.value("albumPlaylistId").toString();
        if (albumId(album))
            item.extra.insert("albumPlaylistId", album);
    }
    if (!item.author.endsWith(" - Topic"))
        return;
    item.author.chop(8);
    if (item.live || item.extra.value("isUpcoming").toBool() ||
        item.extra.value("genre").toString().toLower() != "music" ||
        !item.description.startsWith("Provided to YouTube by ") ||
        !(item.description.endsWith("Auto-generated by YouTube.") ||
          item.description.endsWith("Auto-generated by YouTube")))
        return;
    item.extra.insert("isArtTrack", true);
    const auto blocks = QString(item.description).remove('\r').split("\n\n");
    if (blocks.size() >= 5 && item.album.isEmpty() && blocks[1].startsWith(item.title + " · ") &&
        !blocks[2].contains('\n') && (blocks[3].startsWith(u'℗') || blocks[3].startsWith(u'©')))
        item.album = blocks[2].trimmed();
}

MediaItem video(const Instance &instance, const QJsonObject &data, bool asSong, bool listing) {
    MediaItem item;
    item.id = data.value(u"videoId").toString();
    item.title = data.value(u"title").toString().trimmed();
    if (!videoId(item.id) || item.title.isEmpty())
        return {};
    item.kind = asSong ? Kind::Song : Kind::Video;
    item.instanceId = instance.id;
    item.author = data.value(u"author").toString().trimmed();
    item.authorId = authorId(data);
    item.description = description(data);
    item.live = data.value(u"liveNow").toBool();
    const auto seconds = integer(data.value(u"lengthSeconds"));
    if (seconds > 0 && seconds <= std::numeric_limits<qint64>::max() / 1000)
        item.durationMs = seconds * 1000;
    item.extra = details(data, item.kind);
    item.isPublic = item.extra.value(u"isListed").toBool(listing);
    if (data.value(u"type").toString() == "shortVideo")
        item.extra.insert("isShort", true);
    if (asSong) {
        const auto track = data.value(u"musicMetadata").toObject();
        addMusic(item, track);
        item.thumbnail = thumbnail(instance, track.value(u"thumbnails").toArray());
    }
    if (item.thumbnail.isEmpty())
        item.thumbnail = thumbnail(instance, data.value(u"videoThumbnails").toArray());
    if (item.thumbnail.isEmpty())
        item.thumbnail = artwork(instance, "/vi/" + item.id + "/mqdefault.jpg");
    addChapters(item, data.value(u"chapters").toArray());
    addCaptions(item, data.value(u"captions").toArray());
    return item;
}

MediaItem channel(const Instance &instance, const QJsonObject &data, bool asArtist) {
    MediaItem item;
    item.id = data.value("authorId").toString();
    item.author = data.value("author").toString().trimmed();
    if (!identifier(item.id) || item.author.isEmpty())
        return {};
    item.authorId = item.id;
    if (asArtist && item.author.endsWith(" - Topic"))
        item.author.chop(8);
    item.title = item.author;
    item.kind = asArtist ? Kind::Artist : Kind::Channel;
    item.instanceId = instance.id;
    item.description = description(data);
    item.thumbnail = thumbnail(instance, data.value("authorThumbnails").toArray());
    item.extra = details(data, item.kind);
    item.isPublic = item.extra.value("isListed").toBool(true);
    return item;
}

MediaItem playlist(const Instance &instance, const QJsonObject &data, bool asMusic, bool account) {
    MediaItem item;
    item.id = data.value("playlistId").toString(data.value("mixId").toString());
    if (!account)
        item.id = playlistId(item.id);
    item.title = data.value("title").toString().trimmed();
    if (!identifier(item.id) || item.title.isEmpty())
        return {};
    item.kind = asMusic && albumId(item.id) ? Kind::Album : Kind::Playlist;
    item.instanceId = instance.id;
    item.author = data.value("author").toString().trimmed();
    item.authorId = authorId(data);
    item.description = description(data);
    item.thumbnail = artwork(instance, data.value("playlistThumbnail").toString());
    if (item.thumbnail.isEmpty()) {
        const auto entries = data.value("videos").toArray();
        for (const auto &entry : entries) {
            item.thumbnail = thumbnail(instance, entry.toObject().value("videoThumbnails").toArray());
            if (!item.thumbnail.isEmpty())
                break;
        }
    }
    item.extra = details(data, item.kind);
    item.isPublic = !account && item.extra.value("isListed").toBool(true);
    if (asMusic)
        item.extra.insert("music", true);
    if (account)
        item.extra.insert("authenticated", true);
    if (data.contains("mixId"))
        item.extra.insert("mix", true);
    return item;
}

MediaItem comment(const Instance &instance, const QJsonObject &data) {
    MediaItem item;
    item.description = description(data, u"content", u"contentHtml");
    if (item.description.isEmpty())
        return {};
    item.kind = Kind::Comment;
    item.id = data.value(u"commentId").toString();
    item.title = item.author = data.value(u"author").toString().trimmed();
    item.authorId = authorId(data);
    item.instanceId = instance.id;
    item.thumbnail = thumbnail(instance, data.value(u"authorThumbnails").toArray());
    if (item.thumbnail.isEmpty())
        item.thumbnail = artwork(instance, data.value(u"authorThumbnail").toString());
    item.extra = details(data, item.kind);
    const auto owner = data.value(u"authorIsChannelOwner");
    if (owner.isBool())
        item.extra.insert("authorIsChannelOwner", owner);
    const auto replies = data.value(u"replies").toObject();
    if (!replies.isEmpty()) {
        QJsonObject thread;
        copyCount(replies, thread, "replyCount");
        const auto token = replies.value(u"continuation").toString();
        if (!token.isEmpty() && validCursor(token))
            thread.insert("continuation", token);
        if (!thread.isEmpty())
            item.extra.insert("replies", thread);
    }
    return item;
}

void transcript(const QJsonObject &data, Result &result) {
    QJsonArray lines;
    for (const auto &entry : data.value("body").toArray()) {
        const auto row = entry.toObject();
        const auto start = integer(row.value("startMs"), -1);
        const auto end = integer(row.value("endMs"), -1);
        const auto text = plainText(row.value("line").toString()).trimmed();
        if (start >= 0 && end >= start && !text.isEmpty())
            lines.append(QJsonObject{{"startMs", start}, {"endMs", end}, {"text", text}});
    }
    if (lines.isEmpty()) {
        result.error = translate("No transcript is available for this recording.");
        return;
    }
    result.extra.insert("label", data.value("label").toString());
    result.extra.insert("languageCode", data.value("languageCode").toString());
    result.extra.insert("lines", lines);
}

qint64 milliseconds(const QJsonValue &seconds) {
    const double value = seconds.toDouble(-1) * 1000;
    if (!std::isfinite(value) || value < 0 || value >= double(std::numeric_limits<qint64>::max()))
        return -1;
    return qRound64(value);
}

QJsonArray sponsorSegments(const QJsonArray &entries, const QJsonArray &categories, qint64 durationMs,
                           bool strict) {
    qsizetype accepted = 0;
    QMap<QPair<qint64, qsizetype>, qint64> spans;
    for (const auto &entry : entries) {
        const auto row = entry.toObject();
        if (row.value("actionType").toString() != "skip")
            continue;
        const auto category = std::find(categories.begin(), categories.end(), row.value("category"));
        if (category == categories.end())
            continue;
        const auto segment = row.value("segment").toArray();
        if (segment.size() != 2)
            continue;
        const auto start = milliseconds(segment.first());
        const auto end = milliseconds(segment.last());
        const auto reported = milliseconds(row.value("videoDuration"));
        if (start < 0 || end <= start || (durationMs > 0 && end > durationMs) ||
            (strict && row.contains("videoDuration") && reported < 0) || (reported > 0 && end > reported))
            continue;
        ++accepted;
        auto &latest = spans[{start, category - categories.begin()}];
        latest = qMax(latest, end);
    }
    if (strict && accepted != entries.size())
        return {};
    QJsonArray result;
    for (auto it = spans.cbegin(); it != spans.cend(); ++it) {
        const auto &[start, category] = it.key();
        result.append(QJsonObject{
            {"category", categories.at(category)}, {"startMs", start}, {"endMs", it.value()}});
    }
    return result;
}

bool matchesMusicFilter(Kind kind, const QString &filter) {
    if (filter == "album" || filter == "albums")
        return kind == Kind::Album;
    if (filter == "playlist" || filter == "playlists")
        return kind == Kind::Playlist;
    if (filter == "artist" || filter == "artists" || filter == "channel")
        return kind == Kind::Artist;
    if (filter == "song" || filter == "songs" || filter == "video")
        return kind == Kind::Song;
    return true;
}

enum class Listing { Videos, Channels, Playlists, Search, Comments, History };

void pagination(Result &result, const Query &query, const QJsonObject &data, const QJsonArray &rows,
                Listing listing) {
    result.extra.insert("receivedCount", rows.size());
    const bool channel = (query.type == QueryType::Channel || query.type == QueryType::Artist) &&
                         listing != Listing::Search;
    if (rows.isEmpty() && (!channel || query.options.value("tab").toString().isEmpty()))
        return;
    auto next = data.value("continuation").toString();
    if ((channel || listing == Listing::Comments) && !validCursor(next))
        next.clear();
    bool paged = listing == Listing::Search;
    if (query.type == QueryType::Feed) {
        paged = rows.size() >= feedPageSize;
    } else if (query.type == QueryType::Playlist || query.type == QueryType::Album) {
        if (data.contains("mixId")) {
            if (next.isEmpty() && !result.items.isEmpty())
                next = result.items.last().id;
        } else if (listing == Listing::Videos) {
            const auto total = integer(data.value("videoCount"), -1);
            const auto lastIndex = integer(rows.last().toObject().value("index"), -1);
            paged = total < 0 || (lastIndex < total - 1 && rows.size() * query.page < total);
        }
    }
    if (paged && query.page < std::numeric_limits<int>::max())
        next = QString::number(query.page + 1);
    if (next != query.continuation)
        result.continuation = next;
    result.extra.insert("hasMore", !result.continuation.isEmpty());
}

}

QJsonArray sponsorCategories(const Query &query) {
    if (query.type != QueryType::SponsorSegments)
        return {};
    if (!query.options.contains("categories"))
        return {"sponsor"};
    static const QSet<QString> allowed{"sponsor", "selfpromo", "interaction", "intro",
                                       "outro", "preview", "music_offtopic", "filler"};
    QJsonArray selected;
    for (const auto &category : query.options.value("categories").toArray()) {
        if (!allowed.contains(category.toString()))
            return {};
        if (!selected.contains(category))
            selected.append(category);
    }
    return selected;
}

bool isArtwork(const Instance &instance, const QUrl &url) {
    return !url.isEmpty() && url == artwork(instance, url.toString(QUrl::FullyEncoded));
}

Result parse(const Query &query, const Instance &instance, const QJsonDocument &document) {
    Result result;
    result.instanceId = instance.id;
    auto invalid = [&]() {
        result.items.clear();
        result.error = translate("The instance returned invalid catalog data.");
        return result;
    };
    const auto data = document.object();
    const auto tab = query.options.value("tab").toString();
    const bool asMusic = music(query);
    const bool account = authenticated(query);
    const bool restrictedPage = account || restricted(data);
    if (restrictedPage)
        result.extra.insert("restricted", true);
    if (reportsError(data)) {
        result.extra.insert("restricted", true);
        result.error = translate("The instance could not provide this content.");
        return result;
    }
    QJsonValue rows;
    auto listing = Listing::Videos;
    const QJsonArray array = document.array();
    if (document.isArray())
        rows = array;
    switch (query.type) {
    case QueryType::SponsorSegments: {
        if (!document.isArray())
            return invalid();
        const auto segments =
            sponsorSegments(array, sponsorCategories(query), integer(query.options.value("durationMs")),
                            query.options.value("requireValidSegments").toBool());
        if (!array.isEmpty() && segments.isEmpty())
            return invalid();
        result.extra.insert("segments", segments);
        return result;
    }
    case QueryType::Popular:
    case QueryType::Trending:
    case QueryType::MusicHome:
        break;
    case QueryType::MusicSearch:
    case QueryType::Search:
        listing = Listing::Search;
        break;
    case QueryType::Suggestions: {
        if (!data.value("suggestions").isArray())
            return invalid();
        QJsonArray suggestions;
        for (const auto &entry : data.value("suggestions").toArray()) {
            const auto value = plainText(entry.toString()).trimmed();
            if (!value.isEmpty())
                suggestions.append(value);
        }
        result.extra.insert("suggestions", suggestions);
        return result;
    }
    case QueryType::Video: {
        auto detail = video(instance, data, asMusic, false);
        if (detail.id.isEmpty() || detail.id != query.id)
            return invalid();
        descriptionChapters(detail);
        result.items.append(std::move(detail));
        rows = data.value("recommendedVideos").toArray();
        break;
    }
    case QueryType::Artist:
    case QueryType::Channel:
        if (data.contains("authorId") && data.value("authorId").toString() != query.id)
            return invalid();
        if (tab.isEmpty()) {
            const auto detail = channel(instance, data, asMusic);
            if (detail.id.isEmpty() || detail.id != query.id)
                return invalid();
            result.extra.insert("channel", detail.toJson());
            rows = data.value("latestVideos").toArray();
        } else if (tab == "releases" || tab == "playlists") {
            rows = data.value("playlists");
            listing = Listing::Playlists;
        } else if (tab == "search") {
            listing = Listing::Search;
        } else if (tab == "videos" || tab == "shorts" || tab == "streams") {
            if (!document.isArray())
                rows = data.value("videos");
        } else {
            return invalid();
        }
        break;
    case QueryType::Album:
    case QueryType::Playlist:
        if (account && query.id.isEmpty()) {
            listing = Listing::Playlists;
        } else {
            const auto detail = playlist(instance, data, asMusic, account);
            if (detail.id.isEmpty() || detail.id != (account ? query.id : playlistId(query.id)))
                return invalid();
            result.extra.insert("playlist", detail.toJson());
            rows = data.value("videos");
        }
        break;
    case QueryType::Lyrics:
        transcript(data.value("transcript").toObject(), result);
        return result;
    case QueryType::Comments:
        if (data.contains("videoId") && data.value("videoId").toString() != query.id)
            return invalid();
        rows = data.value("comments");
        listing = Listing::Comments;
        copyCount(data, result.extra, "commentCount");
        break;
    case QueryType::Subscriptions:
        listing = Listing::Channels;
        break;
    case QueryType::Feed:
        if (tab == "history") {
            listing = Listing::History;
        } else {
            auto notices = data.value("notifications").toArray();
            if (!data.value("videos").isArray() && !data.value("notifications").isArray())
                return invalid();
            const auto uploads = data.value("videos").toArray();
            if (notices.isEmpty()) {
                rows = uploads;
            } else {
                for (const auto &upload : uploads)
                    notices.append(upload);
                rows = notices;
            }
        }
        break;
    }
    if (!rows.isArray())
        return invalid();
    const auto entries = rows.toArray();
    result.items.reserve(result.items.size() + entries.size());
    const auto filter = searchType(query);
    QSet<QString> seen;
    bool filtered = false;
    for (const auto &entry : entries) {
        auto row = entry.toObject();
        auto kind = listing;
        if (kind == Listing::Search) {
            const auto type = row.value("type").toString();
            if (type == "channel")
                kind = Listing::Channels;
            else if (type == "playlist" || type == "mix")
                kind = Listing::Playlists;
            else if (type == "video" || type == "shortVideo" || type == "movie" || type == "show")
                kind = Listing::Videos;
            else
                continue;
        }
        MediaItem item;
        switch (kind) {
        case Listing::Videos:
            item =
                video(instance, row, asMusic,
                      !restrictedPage && query.type != QueryType::Playlist && query.type != QueryType::Album);
            if (!item.id.isEmpty() && tab == "shorts")
                item.extra.insert("isShort", true);
            if (query.type == QueryType::Video && (query.id == item.id || authenticatedOrigin(row)))
                continue;
            if (query.type == QueryType::Album) {
                item.album = data.value("title").toString();
                item.extra.insert("albumPlaylistId", playlistId(query.id));
            }
            break;
        case Listing::Channels:
            item = channel(instance, row, asMusic);
            break;
        case Listing::Playlists:
            if (listing == Listing::Playlists && !account)
                row.remove("mixId");
            item = playlist(instance, row, asMusic, account);
            break;
        case Listing::Comments:
            item = comment(instance, row);
            break;
        case Listing::History:
            if (!videoId(entry.toString()))
                continue;
            item.id = item.title = entry.toString();
            item.instanceId = instance.id;
            break;
        case Listing::Search:
            continue;
        }
        if (item.id.isEmpty() && item.kind != Kind::Comment)
            continue;
        if (restrictedPage || reportsError(row)) {
            item.isPublic = false;
            if (!account)
                item.extra.insert("isListed", false);
        }
        if (account && kind != Listing::Playlists)
            item.extra.insert("authenticated", true);
        if (query.type == QueryType::MusicSearch &&
            (!item.isPublic || !matchesMusicFilter(item.kind, filter))) {
            filtered = true;
            continue;
        }
        if (query.type == QueryType::MusicHome &&
            (item.live || item.extra.value("isUpcoming").toBool() ||
             (item.extra.contains("genre") && item.extra.value("genre").toString().toLower() != "music"))) {
            filtered = true;
            continue;
        }
        if (query.type == QueryType::Feed || listing == Listing::Search) {
            const auto key = item.key();
            if (seen.contains(key))
                continue;
            seen.insert(key);
        }
        result.items.append(std::move(item));
    }
    if (!entries.isEmpty() && result.items.isEmpty() && !filtered && !result.extra.contains("channel"))
        return invalid();
    pagination(result, query, data, entries, listing);
    return result;
}

}
