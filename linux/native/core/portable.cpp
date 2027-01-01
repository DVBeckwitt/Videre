#include "core/portable.h"
#include "core/community_rules.h"
#include "core/durable.h"
#include "core/music_rule.h"
#include "core/seek_step.h"
#include "recommendations/learning.h"
#include "recommendations/ratings.h"

#include <QDateTime>
#include <QJsonArray>
#include <QRegularExpression>
#include <QSet>

namespace videre::profile {
namespace {

bool learningTimeline(const QJsonValue &value) {
    if (!value.isObject())
        return false;
    const auto state = value.toObject();
    for (auto it = state.begin(); it != state.end(); ++it) {
        if (it.key() == "reset" || it.key() == "pause") {
            if (it.value().toInteger() <= 0)
                return false;
        } else if (it.key() == "ranges") {
            if (!it.value().isArray() || it.value().toArray().size() > 500)
                return false;
            for (const auto &range : it.value().toArray()) {
                const auto interval = range.toArray();
                if (interval.size() != 2 || interval.first().toInteger() <= 0 ||
                    interval.last().toInteger() <= interval.first().toInteger())
                    return false;
            }
        } else {
            return false;
        }
    }
    return true;
}

bool starterArtistList(const QJsonValue &value) {
    if (!value.isArray() || value.toArray().size() > preferences::starterCount)
        return false;
    for (const auto &entry : value.toArray()) {
        if (entry.isString()) {
            if (!preferences::validArtistName(entry.toString()))
                return false;
        } else {
            const auto artist = entry.toObject();
            if (!preferences::validArtistName(artist.value("name").toString()) ||
                (artist.contains("id") && !preferences::validChannel(artist.value("id").toString())) ||
                artist.size() != (artist.contains("id") ? 2 : 1))
                return false;
        }
    }
    return true;
}

bool playbackResources(const QJsonValue &value) {
    const auto options = value.toObject();
    auto within = [&](const char *key, int min, int max) {
        const auto amount = options.value(key).toInt(-1);
        return amount >= min && amount <= max;
    };
    static const QSet<int> prefetch{0, 1, 3, 5};
    return options.size() == 6 && within("cacheSeconds", 5, 120) &&
           within("cacheMiB", 4, 128) && within("decoderThreads", 0, 16) &&
           options.value("hardwareDecoding").isBool() && options.value("resumeAfterReconnect").isBool() &&
           prefetch.contains(options.value("localPrefetch").toInt(-1));
}

bool soundOptions(const QJsonValue &value) {
    if (!value.isObject())
        return false;
    const auto options = value.toObject();
    static const QMap<QString, QPair<int, int>> ranges{
        {"pitch", {-12, 12}}, {"replayGain", {0, 3}}, {"transition", {0, 4}}, {"transitionSeconds", {1, 10}}};
    for (auto it = options.begin(); it != options.end(); ++it) {
        const auto name = it.key();
        if (ranges.contains(name)) {
            const auto bounds = ranges.value(name);
            const int level = it.value().toInt(bounds.first - 1);
            if (level < bounds.first || level > bounds.second)
                return false;
        } else if (name == "enableEq" || name == "skipSilence") {
            if (!it.value().isBool())
                return false;
        } else if (name == "preamp" || name == "untagged") {
            if (!it.value().isDouble() || qAbs(it.value().toDouble()) > 12)
                return false;
        } else if (name == "subtitleScale") {
            if (it.value().toDouble() < .25 || it.value().toDouble() > 4.)
                return false;
        } else if (name == "bands") {
            if (it.value().toArray().size() != 10)
                return false;
            for (const auto &band : it.value().toArray())
                if (band.toInt(13) < -12 || band.toInt(13) > 12)
                    return false;
        } else {
            return false;
        }
    }
    return true;
}

}

bool playlistContext(const QJsonValue &id) {
    static const QRegularExpression playlist(R"(\A(?:local:|PL|UU|LL|FL|RD|OLAK5uy_)[A-Za-z0-9_-]{1,240}\z)");
    return playlist.match(id.toString()).hasMatch();
}

void copyPlaylistContext(const QJsonObject &source, QJsonObject &target) {
    const auto id = source.value("playlistId");
    if (!playlistContext(id)) {
        target.remove("playlistId");
        target.remove("playlistOccurrence");
        return;
    }
    target.insert("playlistId", id);
    const int occurrence = source.value("playlistOccurrence").toInt(-1);
    if (occurrence >= 0)
        target.insert("playlistOccurrence", occurrence);
    else
        target.remove("playlistOccurrence");
}

bool portableBucket(const QString &name) {
    static const QSet<QString> supported{"history", "subscriptions", "watchLater", "favorites",
        "playlists", "searchHistory", "notes", "watchHistory", "musicHistory", "savedPlaylists",
        "musicListeningEvents", "filters", "watchState", "blockedChannels", "hidden", "subscriptionGroups", "musicRules", "ignoredMusic"};
    return supported.contains(name) || (name.startsWith("playlist:") &&
            !name.mid(9).trimmed().isEmpty() && name.size() <= 265);
}

bool portableSetting(const QString &key, const QJsonValue &value) {
    static const QSet<QString> switches{"rememberHistory", "rememberSearch", "resumePlayback",
        "autoplayNext", "autoplayRecommendations", "sponsorBlock", "muted", "shuffle", "pauseAtZero", "resumeOnRise",
        "compactSidebar", "blackBackground", "closeToTray", "showThumbnails", "showComments", "showRelated", "reduceMotion",
        "hideCommentsByDefault", "skipExponentially",
        "rememberQueue", "recommendations", "watchLearningEnabled", "musicLearningEnabled", "hideLive", "hideShorts",
        "music-lyrics-multiline", "music-lyrics-trim", "miniPlayerLyrics",
        "localMusicArtwork", "downloadWifiOnly",
        "feedNotifications", "podcastNotifications", "downloadNotifications", "musicHistoryRecordingPaused"};
    if (switches.contains(key))
        return value.isBool();
    if (key == "skipStep")
        return validVideoSkipStep(value.toInt());
    if (key == "music-lyrics-text-size")
        return QStringList{"small", "medium", "large"}.contains(value.toString());
    if (key == "music-lyrics-text-alignment")
        return QStringList{"start", "center"}.contains(value.toString());
    if (key == "downloadMusicFormat")
        return QStringList{"original", "mp3", "opus", "m4a"}.contains(value.toString());
    if (key == "community-exceptions-aislist" || key == "community-exceptions-aimusic")
        return value.isArray() && community::parseExceptions(value.toArray()).has_value();
    if (key == "playbackPerformance")
        return playbackResources(value);
    if (key == "playbackSound")
        return soundOptions(value);
    if (key == "ranking/musicTimeline" || key == "ranking/watchTimeline")
        return learningTimeline(value);
    if (key == "music-starter-artists-v1")
        return starterArtistList(value);
    if (key == "ranking/excludedPlaylists") {
        static const QRegularExpression hash(R"(\A[a-f0-9]{64}\z)");
        if (!value.isArray() || value.toArray().size() > 10000)
            return false;
        for (const auto &id : value.toArray())
            if (!hash.match(id.toString()).hasMatch())
                return false;
        return true;
    }
    if (key == "watchSubscriptionInterests" || key == "musicSubscriptionInterests") {
        if (!value.isArray() || value.toArray().size() > preferences::keywordCount)
            return false;
        for (const auto &word : value.toArray())
            if (word.toString().trimmed().isEmpty() || word.toString().toUcs4().size() > preferences::keywordLength)
                return false;
        return true;
    }
    if (key == recordingRatingsKey) {
        const auto json = value.toObject();
        if (json.size() != 2 || json.value("version").toInt() != 1 || !json.value("ratings").isObject())
            return false;
        const auto ratings = json.value("ratings").toObject();
        if (ratings.size() > recordingRatingsLimit)
            return false;
        for (auto it = ratings.begin(); it != ratings.end(); ++it)
            if (!validRecordingId(it.key()) || it.value().toInt() < 1 || it.value().toInt() > 5)
                return false;
        return true;
    }
    if (key == "sponsorBlockPolicies") {
        static const QSet<QString> categories{"sponsor", "selfpromo", "interaction", "intro",
                                               "outro", "preview", "music_offtopic", "filler"};
        static const QSet<QString> policies{"off", "skip", "prompt"};
        if (!value.isObject())
            return false;
        const auto selected = value.toObject();
        for (auto it = selected.begin(); it != selected.end(); ++it)
            if (!categories.contains(it.key()) || !policies.contains(it.value().toString()))
                return false;
        return true;
    }
    if (key == "network/videoHeight") {
        static const QSet<int> heights{-1, 0, 144, 240, 360, 480, 720, 1080, 1440, 2160, 4320};
        return heights.contains(value.toInt(-2));
    }
    if (key == "network/audioKbps") {
        static const QSet<int> rates{-1, 0, 48, 64, 96, 128, 160, 192, 256, 320};
        return rates.contains(value.toInt(-2));
    }
    if (key == "theme")
        return QStringList{"dark", "light", "system"}.contains(value.toString());
    if (key == "startupPage") {
        static const QRegularExpression route("^[a-zA-Z][a-zA-Z0-9_-]{0,63}$");
        return route.match(value.toString()).hasMatch();
    }
    if (key == "catalogDensity")
        return QStringList{"standard", "compact", "large"}.contains(value.toString());
    if (key == "catalogLayout")
        return QStringList{"auto", "list", "grid"}.contains(value.toString());
    if (key == "palette")
        return QStringList{"purple", "neutral", "gruvbox", "dynamic"}.contains(value.toString());
    if (key == "musicVariety")
        return QStringList{"balanced", "familiar", "newArtists"}.contains(value.toString());
    if (key == "musicSurface")
        return QStringList{"balanced", "quickPicks", "heavyRotation", "radio", "similar",
                           "discover", "dailyDiscover"}.contains(value.toString());
    if (key == "volume")
        return value.isDouble() && value.toDouble() >= 0 && value.toDouble() <= 1;
    if (key == "searchHistoryLimit")
        return value.isDouble() && value.toInt() >= 1 && value.toInt() <= searchMaximum;
    if (key == "rate")
        return value.isDouble() && value.toDouble() >= 0.1 && value.toDouble() <= 6;
    if (key == "country" || key == "language" || key == "repeat")
        return value.isString() && value.toString().size() <= 32;
    if (key == "repeatMode")
        return value.isDouble() && value.toInt(-1) >= 0 && value.toInt() <= 2;
    if (key == "interests" || key == "musicInterests" || key == "blockedTopics" ||
        key == "homeSections" || key == "musicSections" || key == "sidebarOrder" ||
        key == "hiddenSidebarItems" || key == "musicPlaylistShortcuts") {
        if (!value.isArray() || value.toArray().size() > 1000)
            return false;
        for (const auto v : value.toArray())
            if (!v.isString() || v.toString().size() > 512)
                return false;
        return true;
    }
    return false;
}

bool portableOrigin(const MediaItem &item) {
    if (item.id.isEmpty() || item.id.size() > 1024 || item.kind == Kind::LocalAudio ||
        item.kind == Kind::LocalVideo || item.kind == Kind::Episode || item.kind == Kind::Podcast ||
        item.id.startsWith("device:") || item.id.startsWith("file:"))
        return false;
    return !restrictedPlaybackOrigin(item) && !editedTimeline(item.extra);
}

bool portableMedia(MediaItem &item, const QString &bucket) {
    if (!portableOrigin(item))
        return false;
    if (bucket == "musicRules") {
        auto rule = mixes::Rule::fromRow(item);
        if (!rule)
            return false;
        item = rule->toRow(item.id);
        return true;
    }
    if (bucket == "ignoredMusic" && (item.kind != Kind::Song || !validRecordingId(item.id)))
        return false;
    item.url.clear();
    item.thumbnail.clear();
    item.instanceId.clear();
    QJsonObject meta;
    if (bucket == "playlists" && item.kind == Kind::Playlist && item.id.startsWith("playlist:")) {
        const auto directory = item.extra.value("folder").toString();
        if (!directory.isEmpty() && mixes::validFolder(directory))
            meta.insert("folder", directory);
    }
    if (bucket == "subscriptionGroups") {
        const auto ids = item.extra.value("channelIds");
        static const QRegularExpression groupId(R"(\A[A-Za-z0-9_-]{1,128}\z)");
        if (item.kind != Kind::Playlist || item.id == "ungrouped" || !groupId.match(item.id).hasMatch() ||
            item.title.trimmed().isEmpty() || !ids.isArray() || ids.toArray().size() > 50000)
            return false;
        for (const auto &id : ids.toArray())
            if (!groupId.match(id.toString()).hasMatch())
                return false;
        meta.insert("channelIds", ids);
    }
    for (const auto key : {"watchedAt", "published", "positionMs", "playedMs", "note", "savedAt",
                           "text", "portablePlaylistId", "videoId"}) {
        const auto value = item.extra.value(key);
        if (value.isString() || value.isDouble())
            meta.insert(key, value);
    }
    for (const auto key : {"music", "isMusic", "skipped"}) {
        if (item.extra.value(key).isBool())
            meta.insert(key, item.extra.value(key));
    }
    if (item.kind == Kind::Song || (item.kind == Kind::Video && bucket == "history"))
        copyPlaylistContext(item.extra, meta);
    if (item.kind == Kind::Song) {
        const auto records = item.extra.value("musicPlays").toArray();
        QJsonArray plays;
        for (qsizetype index = qMax<qsizetype>(0, records.size() - 8); index < records.size(); ++index) {
            const auto play = records.at(index).toObject();
            const auto at = play.value("timeMs").toInteger(-1);
            const auto heard = play.value("playedMs").toInteger(-1);
            const auto length = play.value("durationMs").toInteger(-1);
            if (restrictedPlaybackOrigin(play) || editedTimeline(play) || at <= 0 || heard <= 0 || length < 0 ||
                !QDateTime::fromMSecsSinceEpoch(at).isValid())
                continue;
            QJsonObject clean{{"timeMs", at}, {"playedMs", heard}, {"durationMs", length}};
            copyPlaylistContext(play, clean);
            if (play.value("source") == "autoplay")
                clean["source"] = "autoplay";
            if (play.value("skipped").toBool())
                clean["skipped"] = true;
            plays.append(clean);
        }
        if (!plays.isEmpty())
            meta.insert("musicPlays", plays);
    }
    item.extra = meta;
    return true;
}

QJsonObject archiveItem(const MediaItem &item) {
    QJsonObject row{{"id", item.id}, {"kind", static_cast<int>(item.kind)}};
    if (!item.title.isEmpty())
        row.insert("title", item.title);
    if (!item.author.isEmpty())
        row.insert("author", item.author);
    if (!item.authorId.isEmpty())
        row.insert("authorId", item.authorId);
    if (!item.album.isEmpty())
        row.insert("album", item.album);
    if (!item.description.isEmpty())
        row.insert("description", item.description);
    if (item.durationMs > 0)
        row.insert("durationMs", item.durationMs);
    if (item.live)
        row.insert("live", true);
    if (item.isPublic)
        row.insert("isPublic", true);
    if (!item.extra.isEmpty())
        row.insert("extra", item.extra);
    return row;
}

}
