// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#include "listening.h"
#include "core/durable.h"
#include "recommendations/ratings.h"

#include <QDateTime>
#include <QJsonArray>
#include <QJsonDocument>
#include <QUuid>
#include <algorithm>
#include <limits>

namespace videre::listening {
namespace {

bool music(const MediaItem &item) {
    return (item.kind == Kind::Song || item.kind == Kind::LocalAudio) && !item.live &&
           validRecordingId(item.id) && item.id.startsWith("device:") == (item.kind == Kind::LocalAudio);
}

MediaItem replaySource(MediaItem item) {
    for (const auto key : {"musicPlays", "playedMs", "watchedAt", "positionMs", "skipped", "source",
                           "playlistId", "playlistTitle", "eventId", "recommendationReason",
                           "recommendationSignal", "recommendationScore"})
        item.extra.remove(key);
    if (restrictedPlaybackOrigin(item))
        item.isPublic = false;
    return item;
}

Origin originFor(const MediaItem &item) {
    if (item.kind == Kind::LocalAudio)
        return Origin::Device;
    if (item.extra.value("downloaded").toBool() || item.url.isLocalFile())
        return Origin::Download;
    return Origin::Catalog;
}

QString originKey(Origin origin) {
    if (origin == Origin::Device)
        return QStringLiteral("device");
    if (origin == Origin::Download)
        return QStringLiteral("download");
    return QStringLiteral("catalog");
}

qint64 measured(qint64 playedMs) {
    if (playedMs < 0 || playedMs > std::numeric_limits<qint64>::max() / 1000)
        return -1;
    return playedMs * 1000;
}

QString eventId(const QString &trackId, const QString &timestamp) {
    static const QUuid urlNamespace("{6ba7b811-9dad-11d1-80b4-00c04fd430c8}");
    return QUuid::createUuidV5(urlNamespace, "videre:listen:" + trackId + ":" + timestamp)
        .toString(QUuid::WithoutBraces);
}

QString label(const QString &text) {
    const auto value = text.trimmed();
    if (value.startsWith('/') || value.contains("://"))
        return {};
    return value.left(1000);
}

QString channel(const QString &id) {
    static const QRegularExpression pattern(R"(\AUC[A-Za-z0-9_-]{22}\z)");
    return pattern.match(id).hasMatch() ? id : QString{};
}

QList<Credit> creditsFor(const QJsonArray &credits) {
    QList<Credit> result;
    constexpr qsizetype transferCreditLimit = 64;
    for (qsizetype i = 0; i < std::min(credits.size(), transferCreditLimit); ++i) {
        const auto row = credits.at(i).toObject();
        const auto name = label(row.value("name").toString());
        if (!name.isEmpty())
            result.append({name, channel(row.value("id").toString())});
    }
    return result;
}
}

bool record(Store &store, const MediaItem &item) {
    if (!music(item) || item.extra.value("openedFile").toBool() ||
        store.setting("incognito", false).toBool() || !store.setting("rememberHistory", true).toBool() ||
        store.setting(pausedKey, false).toBool())
        return false;
    const auto start = QDateTime::fromString(item.extra.value("watchedAt").toString(), Qt::ISODateWithMs);
    if (!start.isValid() || start.toMSecsSinceEpoch() <= 0 || start > QDateTime::currentDateTimeUtc())
        return false;
    const auto timestamp = start.toUTC().toString(Qt::ISODateWithMs);
    const auto elapsed = measured(item.extra.value("playedMs").toInteger(-1));
    const auto title = label(item.title);
    const auto artist = label(item.author);
    QJsonObject entry{{"videoId", item.id}, {"title", title}, {"author", artist}, {"thumbnail", ""},
                      {"created", timestamp}, {"lengthSeconds", std::max<qint64>(0, item.durationMs / 1000)}};
    const auto artistId = channel(item.authorId);
    if (!artistId.isEmpty())
        entry.insert("authorId", artistId);
    const auto album = label(item.album);
    const auto albumId = item.extra.value("albumPlaylistId").toString();
    static const QRegularExpression release(R"(\AOLAK5uy_[A-Za-z0-9_-]{1,120}\z)");
    const bool validRelease = release.match(albumId).hasMatch();
    QJsonArray credits;
    for (const auto &credit : creditsFor(item.extra.value("artistCredits").toArray())) {
        QJsonObject artistCredit{{"name", credit.name}};
        if (!credit.id.isEmpty())
            artistCredit.insert("id", credit.id);
        credits.append(artistCredit);
    }
    if (!album.isEmpty() || validRelease || !credits.isEmpty()) {
        QJsonObject metadata{{"title", title}, {"artist", artist}, {"thumbnails", QJsonArray{}}};
        if (!album.isEmpty())
            metadata.insert("album", album);
        if (validRelease)
            metadata.insert("albumPlaylistId", albumId);
        if (!credits.isEmpty())
            metadata.insert("artistCredits", credits);
        entry.insert("musicMetadata", metadata);
    }

    MediaItem row;
    row.kind = Kind::Song;
    row.id = eventId(item.id, timestamp);
    preserveOrigin(row, item);
    const auto source = originKey(originFor(item));
    QJsonObject event{{"id", row.id}, {"trackId", item.id}, {"source", source},
                      {"playedAt", timestamp}, {"entry", entry}};
    const auto playlist = item.extra.value("playlistId").toString();
    static const QRegularExpression playlistPattern(R"(\A(?:local:|PL|UU|LL|FL|RD|OLAK5uy_)[A-Za-z0-9_-]{1,240}\z)");
    if (playlistPattern.match(playlist).hasMatch()) {
        const auto kind = playlist.startsWith("local:") ? "local" : "public";
        const auto title = label(item.extra.value("playlistTitle").toString()).left(512);
        event.insert("playlist", QJsonObject{{"profileId", "portable"}, {"kind", kind},
                                             {"playlistId", playlist}, {"displayTitle", title}});
    }
    if (elapsed >= 0)
        event.insert("elapsedMicroseconds", elapsed);
    row.extra.insert("text", QString::fromUtf8(QJsonDocument(event).toJson(QJsonDocument::Compact)));
    store.save(eventsBucket, row);
    return true;
}

void History::addRecent(const MediaItem &item) {
    if (!music(item))
        return;
    playable.insert(item.id, replaySource(item));
    std::optional<MediaItem> context;
    auto add = [&](qint64 start, qint64 ms, const QJsonObject &origin) {
        if (start <= 0 || positions.contains({item.id, start}))
            return;
        const auto &source = context ? *context : item;
        if (context)
            priorSources.insert({item.id, start}, source);
        Event event{};
        event.trackId = item.id;
        event.title = label(source.title);
        event.artist = label(source.author);
        event.artistId = channel(source.authorId);
        event.album = label(source.album);
        event.albumId = source.extra.value("albumPlaylistId").toString();
        event.credits = creditsFor(source.extra.value("artistCredits").toArray());
        event.startedMs = start;
        event.date = QDateTime::fromMSecsSinceEpoch(start).date();
        event.heardUs = measured(ms);
        event.origin = originFor(source);
        event.legacy = event.heardUs < 0;
        event.authenticated = origin.value("authenticated").toBool();
        event.unlisted = !origin.value("isListed").toBool(true);
        event.restrictedMetadata = restrictedPlaybackOrigin(source);
        positions.insert({item.id, start}, events.size());
        events.append(std::move(event));
    };
    const auto start = QDateTime::fromString(item.extra.value("watchedAt").toString(), Qt::ISODateWithMs);
    if (start.isValid())
        add(start.toMSecsSinceEpoch(), item.extra.value("playedMs").toInteger(-1), item.extra);
    const auto plays = item.extra.value("musicPlays").toArray();
    constexpr qsizetype recentPlayLimit = 8;
    const auto first = std::max<qsizetype>(0, plays.size() - recentPlayLimit);
    for (auto index = plays.size(); index > first;) {
        const auto data = plays.at(--index).toObject();
        if (data.contains("context")) {
            context = replaySource(MediaItem::fromJson(data.value("context").toObject()));
            if (!music(*context) || context->id != item.id)
                break;
        }
        add(data.value("timeMs").toInteger(), data.value("playedMs").toInteger(-1), data);
    }
}

void History::addStored(const MediaItem &record) {
    if (record.id.isEmpty() || archived.contains(record.id))
        return;
    const auto json = record.extra.value("text").toString().toUtf8();
    const auto row = QJsonDocument::fromJson(json).object();
    const auto entry = row.value("entry").toObject();
    const auto timestamp = row.value("playedAt").toString();
    const auto at = QDateTime::fromString(timestamp, Qt::ISODateWithMs);
    const auto source = row.value("source").toString();
    const auto elapsed = row.value("elapsedMicroseconds");
    const auto legacy = row.value("isLegacy");
    const auto id = row.value("trackId").toString();
    if (!validRecordingId(id) || !at.isValid() || at.toMSecsSinceEpoch() <= 0 ||
        id != entry.value("videoId").toString() || timestamp != entry.value("created").toString() ||
        (source != "catalog" && source != "download" && source != "device") ||
        (source == "device") != id.startsWith("device:") ||
        row.value("id") != record.id || !entry.value("title").isString() ||
        (!legacy.isUndefined() && !legacy.isBool()) ||
        (!elapsed.isUndefined() && !elapsed.isNull() && elapsed.toInteger(-1) < 0))
        return;

    archived.insert(record.id);
    Event event{};
    event.recordId = record.id;
    const auto metadata = entry.value("musicMetadata").toObject();
    event.trackId = id;
    event.title = label(metadata.value("title").toString());
    if (event.title.isEmpty())
        event.title = label(entry.value("title").toString());
    event.artist = label(metadata.value("artist").toString());
    if (event.artist.isEmpty())
        event.artist = label(entry.value("author").toString());
    event.artistId = channel(entry.value("authorId").toString());
    event.album = label(metadata.value("album").toString());
    event.albumId = metadata.value("albumPlaylistId").toString();
    event.credits = creditsFor(metadata.value("artistCredits").toArray());
    const auto playlist = row.value("playlist").toObject();
    const auto listId = playlist.value("playlistId").toString();
    if (listId.startsWith("OLAK5uy_")) {
        if (event.albumId.isEmpty())
            event.albumId = listId;
        if (event.album.isEmpty())
            event.album = label(playlist.value("displayTitle").toString());
    } else if (!listId.isEmpty()) {
        event.playlistId = playlist.value("kind").toString() + ":" + listId;
        event.playlist = label(playlist.value("displayTitle").toString());
    }
    event.startedMs = at.toMSecsSinceEpoch();
    event.date = at.toLocalTime().date();
    event.heardUs = elapsed.toInteger(-1);
    event.origin = source == "device" ? Origin::Device : source == "download" ? Origin::Download : Origin::Catalog;
    event.legacy = legacy.toBool();
    event.authenticated = record.extra.value("authenticated").toBool();
    event.unlisted = !record.extra.value("isListed").toBool(true);

    const auto found = positions.find({id, event.startedMs});
    if (found == positions.end()) {
        events.append(std::move(event));
    } else {
        auto &recent = events[*found];
        event.authenticated |= recent.authenticated;
        event.unlisted |= recent.unlisted;
        if (!recent.restrictedMetadata || event.restricted()) {
            if (event.artistId.isEmpty())
                event.artistId = recent.artistId;
            if (event.albumId.isEmpty())
                event.albumId = recent.albumId;
            if (event.credits.isEmpty())
                event.credits = recent.credits;
        }
        recent = std::move(event);
        positions.erase(found);
    }
}

void History::finish() {
    archived.clear();
    positions.clear();
    std::stable_sort(events.begin(), events.end(), [](const Event &a, const Event &b) {
        if (a.startedMs != b.startedMs)
            return a.startedMs > b.startedMs;
        return a.trackId != b.trackId ? a.trackId < b.trackId : a.recordId > b.recordId;
    });
}

std::optional<qint64> History::updateCheckpoint(const MediaItem &item) {
    if (events.isEmpty() || events.first().trackId != item.id || !music(item))
        return std::nullopt;
    auto &current = events.first();
    const auto at = QDateTime::fromString(item.extra.value("watchedAt").toString(), Qt::ISODateWithMs);
    const auto elapsed = measured(item.extra.value("playedMs").toInteger(-1));
    if (!at.isValid() || current.startedMs != at.toMSecsSinceEpoch() || current.legacy ||
        current.recordId != eventId(item.id, at.toUTC().toString(Qt::ISODateWithMs)) ||
        current.title != label(item.title) || current.artist != label(item.author) ||
        current.album != label(item.album) || current.origin != originFor(item) ||
        current.authenticated != item.extra.value("authenticated").toBool() ||
        current.unlisted != !item.extra.value("isListed").toBool(true) ||
        current.heardUs < 0 || elapsed < current.heardUs)
        return std::nullopt;
    const qint64 delta = elapsed - current.heardUs;
    current.heardUs = elapsed;
    playable.insert(item.id, replaySource(item));
    return delta;
}

MediaItem History::itemFor(int index) const {
    const auto &event = events.at(index);
    const auto current = playable.constFind(event.trackId);
    const auto prior = priorSources.constFind({event.trackId, event.startedMs});
    MediaItem item;
    if (prior != priorSources.cend() || current != playable.cend()) {
        item = prior != priorSources.cend() ? *prior : *current;
    } else {
        item.kind = event.origin == Origin::Device ? Kind::LocalAudio : Kind::Song;
        item.id = event.trackId;
        item.title = event.title;
        item.author = event.artist;
        item.authorId = event.artistId;
        item.album = event.album;
    }
    if (event.authenticated && !item.extra.value("authenticated").toBool())
        item.extra.insert("authenticated", true);
    if (event.unlisted && item.extra.value("isListed").toBool(true))
        item.extra.insert("isListed", false);
    if (event.restricted())
        item.isPublic = false;
    return item;
}

}
