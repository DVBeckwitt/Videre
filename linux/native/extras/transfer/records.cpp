#include "records.h"
#include "core/models.h"

#include <QDateTime>
#include <QJsonDocument>
#include <QRegularExpression>

namespace videre::transfer {
namespace {
bool missing(const QJsonValue &value) {
    return value.isUndefined() || value.isNull();
}

QJsonObject watchState(const QJsonObject &row, MediaItem &item) {
    static const QRegularExpression video(R"(\A[A-Za-z0-9_-]{11}\z)");
    item.id = row.value("videoId").toString();
    const auto manual = row.value("manualWatched");
    const auto local = row.value("localPlayback");
    const auto completed = row.value("completed");
    if (!video.match(item.id).hasMatch() || (!missing(manual) && !manual.isBool()) || !local.isBool() ||
        !completed.isBool())
        return {};
    return {
        {"videoId", item.id}, {"manualWatched", manual}, {"localPlayback", local}, {"completed", completed}};
}

QJsonObject videoFilter(const QJsonObject &row, MediaItem &item) {
    item.id = row.value("uuid").toString();
    item.authorId = row.value("channelId").toString();
    item.title = row.value("value").toString();
    const auto type = row.value("type");
    const auto operation = row.value("operation");
    const auto start = row.value("startTime").toString();
    const auto end = row.value("endTime").toString();
    const auto days = row.value("daysOfWeek").toArray();
    if (item.id.isEmpty() || item.id.size() > 100 || item.title.size() > 1000 ||
        (!missing(row.value("value")) && !row.value("value").isString()) ||
        (!missing(row.value("channelId")) && !row.value("channelId").isString()) ||
        !row.value("filterAll").isBool() || !row.value("hideFromFeed").isBool() ||
        !row.value("daysOfWeek").isArray() || !QTime::fromString(start, "HH:mm:ss").isValid() ||
        !QTime::fromString(end, "HH:mm:ss").isValid() ||
        (!missing(type) && type != "length" && type != "title" && type != "channelName") ||
        (!missing(operation) && operation != "contain" && operation != "notContain" &&
         operation != "lowerThan" && operation != "higherThan"))
        return {};
    for (const auto day : days)
        if (day.toInt() < 1 || day.toInt() > 7)
            return {};
    if (type == "length" && !missing(row.value("value"))) {
        bool ok = false;
        item.title.toLongLong(&ok);
        if (!ok)
            return {};
    } else if (!QRegularExpression(item.title).isValid()) {
        return {};
    }
    return {{"uuid", item.id},
            {"channelId", row.value("channelId")},
            {"type", type},
            {"dbType", type.toString()},
            {"operation", operation},
            {"dbOperation", operation.toString()},
            {"value", row.value("value")},
            {"filterAll", row.value("filterAll")},
            {"hideFromFeed", row.value("hideFromFeed")},
            {"daysOfWeek", days},
            {"startTime", start},
            {"endTime", end}};
}

bool displayLabel(const QString &text, int maxLength) {
    static const QRegularExpression control(R"([\x00-\x1f\x7f])");
    return !text.trimmed().isEmpty() && text.size() <= maxLength && !text.contains(control);
}

QString channelId(const QJsonObject &row, const QString &key) {
    static const QRegularExpression channel(R"(\AUC[A-Za-z0-9_-]{22}\z)");
    const auto id = row.value(key).toString();
    return channel.match(id).hasMatch() ? id : QString{};
}

QJsonObject musicMetadata(const QJsonObject &row) {
    static const QRegularExpression albumId(R"(\AOLAK5uy_[A-Za-z0-9_-]{1,120}\z)");
    QJsonObject clean{{"title", row.value("title").toString()},
                      {"artist", row.value("artist").toString()},
                      {"album", row.value("album").toString()},
                      {"thumbnails", QJsonArray{}}};
    const auto id = row.value("albumPlaylistId").toString();
    if (albumId.match(id).hasMatch())
        clean.insert("albumPlaylistId", id);
    if (row.value("isArtTrack").toBool())
        clean.insert("isArtTrack", true);
    QJsonArray credits;
    const auto artists = row.value("artistCredits").toArray();
    constexpr int creditLimit = 64;
    for (int i = 0; i < qMin<qsizetype>(creditLimit, artists.size()); ++i) {
        const auto artist = artists.at(i).toObject();
        const auto name = artist.value("name").toString();
        if (!displayLabel(name, 1024))
            continue;
        QJsonObject credit{{"name", name}};
        const auto channel = channelId(artist, "id");
        if (!channel.isEmpty())
            credit.insert("id", channel);
        if (artist.value("inferredFromUploader").toBool())
            credit.insert("inferredFromUploader", true);
        credits.append(credit);
    }
    if (!credits.isEmpty())
        clean.insert("artistCredits", credits);
    return clean;
}

QJsonObject playlistReference(const QJsonObject &row) {
    static const QRegularExpression identifier(R"(\A(?:local:)?[A-Za-z0-9_-]{1,256}\z)");
    const auto kind = row.value("kind").toString();
    const auto id = row.value("playlistId").toString();
    if ((kind != "local" && kind != "public") || !identifier.match(id).hasMatch() ||
        (kind == "local") != id.startsWith("local:") || id.startsWith("IVP") ||
        !displayLabel(row.value("profileId").toString(), 2048) || !missing(row.value("accountId")) ||
        !missing(row.value("origin")))
        return {};
    QJsonObject clean{{"kind", kind}, {"playlistId", id}, {"profileId", "portable"}};
    const auto label = row.value("displayTitle").toString();
    if (displayLabel(label, 512) && label.trimmed() != id)
        clean.insert("displayTitle", label.trimmed());
    return clean;
}

QJsonObject listeningEvent(const QJsonObject &row, MediaItem &item) {
    static const QRegularExpression video(R"(\A[A-Za-z0-9_-]{11}\z)");
    static const QRegularExpression device(R"(\Adevice:[0-9a-f]{64}\z)");
    static const QRegularExpression uuid(
        R"(\A[0-9a-f]{8}-[0-9a-f]{4}-[45][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z)");
    static const QRegularExpression timestamp(R"(\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}(\d{3})?Z\z)");
    const auto entry = row.value("entry").toObject();
    const auto track = row.value("trackId").toString();
    const auto source = row.value("source").toString();
    const auto label = row.value("playedAt").toString();
    const auto elapsed = row.value("elapsedMicroseconds");
    const auto legacy = row.value("isLegacy");
    const auto date = QDateTime::fromString(label, Qt::ISODate);
    const auto match = timestamp.match(label);
    item.id = row.value("id").toString();
    item.title = entry.value("title").toString();
    item.author = entry.value("author").toString();
    item.kind = Kind::Song;
    if (!date.isValid() || !match.hasMatch() || label != entry.value("created").toString() ||
        track != entry.value("videoId").toString() || !entry.value("title").isString() ||
        item.title.size() > 1000 || (!missing(elapsed) && elapsed.toInteger(-1) < 0) ||
        (!missing(legacy) && !legacy.isBool()) ||
        (source != "catalog" && source != "device" && source != "download") ||
        !(source == "device" ? device : video).match(track).hasMatch())
        return {};
    if (legacy.toBool()) {
        const auto micros = date.toMSecsSinceEpoch() * 1000 + match.captured(1).toInt();
        if (item.id != "legacy:" + track + ":" + QString::number(micros))
            return {};
    } else if (!uuid.match(item.id).hasMatch()) {
        return {};
    }
    QJsonObject display{{"videoId", track},
                        {"created", label},
                        {"title", item.title},
                        {"author", item.author},
                        {"thumbnail", ""}};
    const auto author = channelId(entry, "authorId");
    if (!author.isEmpty())
        display.insert("authorId", author);
    const auto meta = entry.value("musicMetadata").toObject();
    if (!meta.isEmpty())
        display.insert("musicMetadata", musicMetadata(meta));
    if (entry.value("lengthSeconds").toInteger(-1) >= 0)
        display.insert("lengthSeconds", entry.value("lengthSeconds"));
    item.extra.insert("watchedAt", label);
    QJsonObject result{{"id", item.id},
                       {"trackId", track},
                       {"playedAt", label},
                       {"source", source},
                       {"entry", display},
                       {"isLegacy", legacy},
                       {"elapsedMicroseconds", elapsed}};
    const auto playlist = playlistReference(row.value("playlist").toObject());
    if (!playlist.isEmpty())
        result.insert("playlist", playlist);
    return result;
}
}

QJsonArray convertRecords(const QString &section, const QJsonArray &rows, bool fromAndroid) {
    QJsonArray result;
    for (const auto &value : rows) {
        auto row = value.toObject();
        const auto id = row.value("id").toString();
        if (!fromAndroid) {
            const auto text = row.value("extra").toObject().value("text").toString();
            row = QJsonDocument::fromJson(text.toUtf8()).object();
        }
        MediaItem item;
        QJsonObject clean;
        if (section == "filters")
            clean = videoFilter(row, item);
        else if (section == "watchState")
            clean = watchState(row, item);
        else if (section == "musicListeningEvents")
            clean = listeningEvent(row, item);
        if (clean.isEmpty() || (!fromAndroid && item.id != id))
            return {};
        if (fromAndroid) {
            item.extra.insert("text", QString::fromUtf8(QJsonDocument(clean).toJson(QJsonDocument::Compact)));
            result.append(item.toJson());
        } else {
            result.append(clean);
        }
    }
    return result;
}
}
