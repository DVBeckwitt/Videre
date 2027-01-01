#include "portable.h"
#include "profiles_p.h"
#include "navigation.h"
#include "records.h"
#include "recommendations.h"
#include "files.h"
#include "core/models.h"
#include "core/community_rules.h"
#include "core/portable.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLocale>
#include <QRegularExpression>
#include <QSet>
#include <QTimeZone>
#include <QUuid>
#include <algorithm>
#include <limits>

namespace videre::transfer {
namespace {
QString tr(const char *text) {
    return QCoreApplication::translate("DataTransfer", text);
}
constexpr qsizetype sectionLimit = 50000;
constexpr auto nativeFormat = "videre-linux";
const QRegularExpression videoId(R"(\A[A-Za-z0-9_-]{11}\z)");
const QRegularExpression channelId(R"(\AUC[A-Za-z0-9_-]{22}\z)");
const QRegularExpression musicId(R"(\A[A-Za-z0-9_-]{1,128}\z)");
const QRegularExpression deviceId(R"(\Adevice:[0-9a-f]{64}\z)");
const QRegularExpression playlistId(R"(\Alocal:[A-Za-z0-9_-]{1,94}\z)");
const QMap<Kind, QString> musicKinds{
    {Kind::Song, "song"}, {Kind::Artist, "artist"}, {Kind::Album, "album"}, {Kind::Playlist, "playlist"}};
struct Toggle {
    QString key;
    bool inverted = false;
};
const QMap<QString, Toggle> switches{{"player-shuffle", {"shuffle"}},
                                     {"player-autoplay-queue", {"autoplayNext"}},
                                     {"play-recommended-next", {"autoplayRecommendations"}},
                                     {"music-remember-queue-after-restart", {"rememberQueue"}},
                                     {"music-pause-at-zero-volume", {"pauseAtZero"}},
                                     {"music-resume-on-volume-rise", {"resumeOnRise"}},
                                     {"device-music-artwork-loading", {"localMusicArtwork"}},
                                     {"downloads-wifi-only", {"downloadWifiOnly"}},
                                     {"hide-suggested-videos", {"showRelated", true}},
                                     {"hide-comments-by-default", {"hideCommentsByDefault"}},
                                     {"skip-exponentially", {"skipExponentially"}},
                                     {"use-sponsor-block", {"sponsorBlock"}},
                                     {"black-background", {"blackBackground"}},
                                     {"use-search-history", {"rememberSearch"}}};
const QMap<QString, QString> sponsors{{"sponsor-block-sponsor", "sponsor"},
                                      {"sponsor-block-selfpromo", "selfpromo"},
                                      {"sponsor-block-interaction", "interaction"},
                                      {"sponsor-block-intro", "intro"},
                                      {"sponsor-block-outro", "outro"},
                                      {"sponsor-block-preview", "preview"},
                                      {"sponsor-block-musicOffTopic", "music_offtopic"},
                                      {"sponsor-block-filler", "filler"}};
const QStringList exceptionLists{"community-exceptions-aislist", "community-exceptions-aimusic"};
const QStringList musicFormats{"mp3", "m4a", "opus"};
const QStringList transitions{"seamless", "pause", "fade", "crossfade"};
const QSet<int> videoHeights{144, 240, 360, 480, 720, 1080, 1440, 2160, 4320};
const QMap<QString, QString> palettes{{"classicPurple", "purple"},
                                      {"neutral", "neutral"},
                                      {"dynamicColors", "dynamic"},
                                      {"gruvbox", "gruvbox"}};
constexpr int searchLimit = 30;
constexpr int androidSkipStepLimit = 600;
constexpr double androidSubtitleDefault = 14.;
const QRegularExpression localeCode(R"(\A[a-z]{2,3}(?:[_-][A-Za-z0-9]{2,8})*\z)");
const QRegularExpression countryCode(R"(\A[A-Z]{2}\z)");
const QStringList requiredSections{"settings", "subscriptions", "filters",
                                   "history",  "playlists",     "progress"};
const QStringList optionalSections{"watchState", "savedPlaylists", "musicListeningEvents", "musicHistory",
                                   "videoHistory"};
const QStringList recordSections{"filters", "watchState", "musicListeningEvents"};

void check(bool valid, const QString &section) {
    if (!valid)
        throw Invalid{tr("The %1 section is invalid or too large.").arg(section)};
}

QJsonArray rows(const QJsonObject &data, const QString &name, qsizetype limit = sectionLimit) {
    const auto value = data.value(name);
    check(value.isArray() && value.toArray().size() <= limit, name);
    return value.toArray();
}

void warn(QStringList &warnings, const QString &message) {
    if (!warnings.contains(message))
        warnings.append(message);
}

bool validChannel(const QString &id) {
    return channelId.match(id).hasMatch();
}

bool validVideo(const QString &id) {
    return videoId.match(id).hasMatch();
}

bool validPlaylist(const QString &id) {
    return !id.startsWith("IVP") && musicId.match(id).hasMatch();
}

QString cleanTitle(const QString &text) {
    static const QRegularExpression control(R"([\x00-\x1f\x7f])");
    auto title = QString(text).replace(control, " ").trimmed().left(1000);
    if (!title.isEmpty() && title.back().isHighSurrogate())
        title.chop(1);
    return title;
}

QJsonArray subscriptions(const QJsonArray &records, bool newPipe) {
    QSet<QString> seen;
    QJsonArray items;
    for (const auto &entry : records) {
        auto row = entry.toObject();
        QString id = row.value("channelId").toString();
        auto label = row.value(newPipe ? "name" : "channelName");
        if (newPipe) {
            const QUrl url(row.value("url").toString(), QUrl::StrictMode);
            const auto path = url.path().split('/');
            check(row.value("service_id").toInt(-1) == 0 && url.isValid() &&
                      (url.scheme() == "https" || url.scheme() == "http") &&
                      (url.host() == "www.youtube.com" || url.host() == "youtube.com" ||
                       url.host() == "m.youtube.com") &&
                      url.userInfo().isEmpty() && path.size() == 3 && path.at(1) == "channel",
                  "NewPipe");
            id = path.last();
        }
        check(validChannel(id) && label.isString() && label.toString().size() <= 1000, "subscriptions");
        if (seen.contains(id))
            continue;
        seen.insert(id);
        MediaItem item;
        item.kind = Kind::Channel;
        item.id = id;
        item.title = label.toString().trimmed();
        if (item.title.isEmpty())
            item.title = id;
        item.isPublic = true;
        items.append(item.toJson());
    }
    return items;
}

MediaItem readVideo(const QJsonObject &row, bool music) {
    MediaItem item;
    const auto meta = row.value("musicMetadata").toObject();
    item.id = row.value("videoId").toString();
    item.kind = (music || !meta.isEmpty()) ? Kind::Song : Kind::Video;
    item.title = meta.value("title").toString(row.value("title").toString());
    item.author = meta.value("artist").toString(row.value("author").toString());
    item.album = meta.value("album").toString();
    const auto authorId = row.value("authorId").toString();
    if (validChannel(authorId))
        item.authorId = authorId;
    check(validVideo(item.id) && item.title.size() <= 1000 && item.author.size() <= 1000 &&
              item.album.size() <= 1000,
          "video");
    if (item.title.trimmed().isEmpty())
        item.title = item.id;
    const auto seconds = row.value("lengthSeconds").toInteger(0);
    check(seconds >= 0 && seconds <= std::numeric_limits<qint64>::max() / 1000, "video");
    item.durationMs = seconds * 1000;
    return item;
}

void readPlaylists(const QJsonArray &lists, QJsonObject &collections, QStringList &warnings) {
    QJsonArray index;
    QSet<QString> ids;
    QSet<QString> names;
    QHash<QString, int> suffixes;
    for (const auto &value : lists) {
        const auto row = value.toObject();
        const auto id = row.value("playlistId").toString();
        const auto name = row.value("title").toString().trimmed();
        check(playlistId.match(id).hasMatch() && !ids.contains(id) && !name.isEmpty() && name.size() <= 256,
              "playlists");
        ids.insert(id);
        const bool later = id == "local:watch-later";
        QString title = name;
        const auto folded = name.toCaseFolded();
        auto suffix = suffixes.value(folded, 1);
        while (!later && names.contains(title.toCaseFolded())) {
            const auto tail = QString(" (%1)").arg(++suffix);
            title = name.left(256 - tail.size()) + tail;
        }
        QJsonArray videos;
        for (const auto &entry : rows(row, "videos", playlistLimit)) {
            const auto video = entry.toObject();
            if (deviceId.match(video.value("videoId").toString()).hasMatch()) {
                warn(warnings, tr("Device-only tracks require the original local library."));
                continue;
            }
            videos.append(readVideo(video, false).toJson());
        }
        collections.insert(later ? "watchLater" : "playlist:" + title, videos);
        if (!later) {
            names.insert(title.toCaseFolded());
            suffixes.insert(folded, suffix);
            MediaItem list;
            list.kind = Kind::Playlist;
            list.id = "playlist:" + title;
            list.title = title;
            list.extra.insert("portablePlaylistId", id);
            index.append(list.toJson());
        }
    }
    if (!index.isEmpty())
        collections.insert("playlists", index);
}

void readHistory(const QJsonObject &data, QJsonObject &collections, QStringList &warnings) {
    QHash<QString, MediaItem> entries;
    auto add = [&](const QJsonObject &row, bool music, qint64 elapsedMicros = -1) {
        const auto timestamp = QDateTime::fromString(row.value("created").toString(), Qt::ISODate);
        check(timestamp.isValid() && row.value("title").isString(), "history");
        auto item = readVideo(row, music);
        const auto time = timestamp.toUTC().toString(Qt::ISODateWithMs);
        auto existing = entries.constFind(item.key());
        if (existing != entries.constEnd() && existing->extra.value("watchedAt").toString() >= time)
            return;
        item.extra.insert("watchedAt", time);
        if (elapsedMicros >= 0)
            item.extra.insert("playedMs", elapsedMicros / 1000);
        entries.insert(item.key(), item);
    };
    for (const auto &event : data.value("musicListeningEvents").toArray()) {
        auto record = event.toObject();
        auto row = record.value("entry").toObject();
        check(row.value("videoId") == record.value("trackId") &&
                  row.value("created") == record.value("playedAt"),
              "musicListeningEvents");
        if (deviceId.match(row.value("videoId").toString()).hasMatch()) {
            warn(warnings, tr("Device-only tracks require the original local library."));
            continue;
        }
        add(row, true, record.value("elapsedMicroseconds").toInteger(-1));
    }
    for (const auto &key : {"videoHistory", "musicHistory", "history"})
        for (const auto &entry : data.value(key).toArray())
            add(entry.toObject(), QStringView(u"musicHistory") == QLatin1String(key));
    auto history = entries.values();
    std::sort(history.begin(), history.end(), [](const MediaItem &a, const MediaItem &b) {
        const auto left = a.extra.value("watchedAt").toString();
        const auto right = b.extra.value("watchedAt").toString();
        return left != right ? left > right : a.key() < b.key();
    });
    QJsonArray result;
    for (const auto &item : std::as_const(history))
        result.append(item.toJson());
    collections.insert("history", result);
}

QJsonObject readProgress(const QJsonArray &records, QStringList &warnings) {
    QJsonObject progress;
    for (const auto &entry : records) {
        const auto row = entry.toObject();
        MediaItem item;
        item.id = row.value("videoId").toString();
        const auto ratio = row.value("progress").toDouble(-1);
        constexpr qint64 maxSeconds = std::numeric_limits<qint64>::max() / 1000000;
        check(validVideo(item.id) && ratio >= 0 && ratio <= 1, "progress");
        for (const auto &field : {"positionSeconds", "durationSeconds"}) {
            const auto seconds = row.value(field);
            check(seconds.isUndefined() || seconds.isNull() ||
                      (seconds.toInteger(-1) >= 0 && seconds.toInteger() <= maxSeconds),
                  "progress");
        }
        auto seconds = row.value("positionSeconds").toInteger(-1);
        if (seconds < 0) {
            auto duration = row.value("durationSeconds").toInteger();
            if (!duration && ratio > 0) {
                warn(warnings, tr("Some playback percentages have no duration or position."));
                continue;
            }
            seconds = qRound64(duration * ratio);
        }
        progress.insert(item.key(), seconds * 1000);
        item.kind = Kind::Song;
        progress.insert(item.key(), seconds * 1000);
    }
    return progress;
}

QJsonObject readSettings(const QJsonArray &settings, QJsonObject &collections, QStringList &warnings) {
    QJsonObject preferences;
    QJsonArray favorites;
    QMap<QString, double> speeds;
    QJsonObject policies;
    QJsonObject sound;
    QSet<int> pitches;
    QMap<QString, QString> navigation;
    bool rememberVideo = true;
    int videoHeight = 0;
    QSet<QString> saved;
    for (const auto &entry : settings) {
        const auto row = entry.toObject();
        const auto key = row.value("name").toString();
        const auto text = row.value("value").toString();
        check(!key.isEmpty() && row.value("value").isString(), "settings");
        if (readRecommendationSetting(key, text, preferences, collections, warnings))
            continue;
        if (switches.contains(key)) {
            check(text == "true" || text == "false", key);
            const auto toggle = switches.value(key);
            preferences.insert(toggle.key, (text == "true") != toggle.inverted);
        } else if (key == "skip-step") {
            bool ok = false;
            const int seconds = text.toInt(&ok);
            check(ok && seconds > 0 && seconds <= androidSkipStepLimit, key);
            if (profile::portableSetting("skipStep", seconds))
                preferences.insert("skipStep", seconds);
            else
                warn(warnings, tr("An unsupported video seek interval was skipped."));
        } else if (exceptionLists.contains(key)) {
            check(text.size() <= community::maxExceptionText, key);
            const auto exceptions = QJsonDocument::fromJson(text.toUtf8());
            check(exceptions.isArray() && community::parseExceptions(exceptions.array()).has_value(), key);
            preferences.insert(key, exceptions.array());
        } else if (key == "music-download-output-format") {
            check(musicFormats.contains(text), key);
            preferences.insert("downloadMusicFormat", text);
        } else if (sponsors.contains(key)) {
            check(text == "true" || text == "false", key);
            policies.insert(sponsors.value(key), text == "true" ? "skip" : "off");
        } else if (key == "remember-video-quality") {
            check(text == "true" || text == "false", key);
            rememberVideo = text == "true";
        } else if (key == "last-video-quality") {
            bool ok = false;
            videoHeight = text.toInt(&ok);
            check(ok && videoHeight >= 0 && videoHeight <= 16384, key);
        } else if (key == "phone-navigation" || key == "app-layout" || key == "on-open" ||
                   key == "home-tabs-layout") {
            navigation.insert(key, text);
        } else if (key == "video-playback-pitch" || key == "music-playback-pitch") {
            bool ok = false;
            const int semitones = text.toInt(&ok);
            check(ok && semitones >= -12 && semitones <= 12, key);
            pitches.insert(semitones);
        } else if (key == "subtitles-size") {
            bool ok = false;
            const auto size = text.toDouble(&ok);
            check(ok && size > 0 && size <= 200, key);
            const auto scale = size / androidSubtitleDefault;
            if (scale >= 0.25 && scale <= 4)
                sound.insert("subtitleScale", scale);
            else
                warn(warnings, tr("A subtitle size outside the Linux range was skipped."));
        } else if (key == "music-song-transition") {
            const auto mode = transitions.indexOf(text);
            check(mode >= 0, key);
            sound.insert("transition", mode);
        } else if (key == "music-song-transition-seconds") {
            bool ok = false;
            const auto seconds = text.toInt(&ok);
            check(ok && seconds >= 1 && seconds <= 10, key);
            sound.insert("transitionSeconds", seconds);
        } else if (key == "music-streaming-quality") {
            check(text == "auto" || text == "dataSaver" || text == "highest", key);
            if (text == "auto")
                warn(warnings, tr("Automatic music quality uses your Linux playback preference."));
            else
                preferences.insert("network/audioKbps", text == "dataSaver" ? -1 : 0);
        } else if (key == "player-repeat" || key == "search-history-limit") {
            bool ok = false;
            const int number = text.toInt(&ok);
            if (key == "player-repeat") {
                check(ok && number >= 0 && number <= 2, key);
                preferences.insert("repeatMode", number);
            } else {
                check(ok && number > 0 && number <= 100000, key);
                if (number <= searchLimit)
                    preferences.insert("searchHistoryLimit", number);
                else
                    warn(warnings,
                         tr("This search history limit exceeds the Linux maximum of %1.").arg(searchLimit));
            }
        } else if (key == "last-speed" || key == "video-playback-speed" || key == "music-playback-speed") {
            bool ok = false;
            const auto rate = text.toDouble(&ok);
            check(ok && rate > 0 && rate <= 10, key);
            if (rate < 0.1 || rate > 6)
                warn(warnings, tr("A playback speed outside the Linux range was skipped."));
            else
                speeds.insert(key, rate);
        } else if (key == "locale") {
            check(localeCode.match(text).hasMatch(), key);
            if (text.size() <= 32)
                preferences.insert("language", text);
            warn(warnings, tr("The app language is set separately on this computer."));
        } else if (key == "motion-preference") {
            check(text == "system" || text == "reduced" || text == "off", key);
            preferences.insert("reduceMotion", text != "system");
            if (text == "off")
                warn(warnings, tr("Disabled animations are stored as reduced motion on Linux."));
        } else if (key == "browsing-country") {
            check(countryCode.match(text).hasMatch(), key);
            preferences.insert("country", text);
        } else if (key == "theme-mode") {
            check(text == "dark" || text == "light" || text == "system", key);
            preferences.insert("theme", text);
        } else if (key == "theme-palette") {
            check(palettes.contains(text), key);
            preferences.insert("palette", palettes.value(text));
            if (text == "dynamicColors")
                warn(warnings, tr("Android dynamic colors use the default palette on this computer."));
        } else if (key == "music-library-v1") {
            const auto bytes = text.toUtf8();
            const auto library = QJsonDocument::fromJson(bytes).object();
            check(bytes.size() <= musicLimit && library.value("version").toInt() == 1, key);
            for (const auto &section : {"entries", "likes"}) {
                if (!library.contains(section) && QLatin1String(section) == "likes")
                    continue;
                for (const auto &value : rows(library, section, playlistLimit)) {
                    const auto bookmark = value.toObject();
                    const auto kind = bookmark.value("kind").toString();
                    MediaItem item;
                    item.id = bookmark.value("id").toString();
                    if (deviceId.match(item.id).hasMatch()) {
                        warn(warnings, tr("Device-only tracks require the original local library."));
                        continue;
                    }
                    item.title = bookmark.value("savedTitle").toString(bookmark.value("title").toString());
                    item.author = bookmark.value("subtitle").toString();
                    item.album = bookmark.value("album").toString();
                    item.kind = musicKinds.key(kind, Kind::Comment);
                    check(item.kind != Kind::Comment && musicId.match(item.id).hasMatch() &&
                              !item.title.trimmed().isEmpty() && item.title.size() <= 1024,
                          key);
                    auto duration = bookmark.value("durationSeconds").toInteger();
                    check(duration >= 0 && duration <= 604800, key);
                    item.durationMs = duration * 1000;
                    if (!saved.contains(item.key())) {
                        saved.insert(item.key());
                        favorites.append(item.toJson());
                    }
                }
            }
        } else {
            warn(warnings, tr("Other Android preferences stay on the original device."));
        }
    }
    if (!favorites.isEmpty())
        collections.insert("favorites", favorites);
    if (!policies.isEmpty())
        preferences.insert("sponsorBlockPolicies", policies);
    readNavigation(navigation, preferences, warnings);
    if (pitches.size() == 1)
        sound.insert("pitch", *pitches.constBegin());
    else if (!pitches.isEmpty())
        warn(warnings, tr("Different Music and video pitch settings cannot be combined on Linux."));
    if (!sound.isEmpty())
        preferences.insert("playbackSound", sound);
    if (rememberVideo && videoHeight > 0) {
        if (videoHeights.contains(videoHeight))
            preferences.insert("network/videoHeight", videoHeight);
        else
            warn(warnings, tr("An unsupported video resolution was skipped."));
    }
    if (!speeds.isEmpty()) {
        const auto rate = speeds.first();
        if (std::all_of(speeds.constBegin(), speeds.constEnd(),
                        [rate](double value) { return value == rate; }))
            preferences.insert("rate", rate);
        else
            warn(warnings, tr("Different Music and video playback speeds cannot be combined on Linux."));
    }
    return preferences;
}

Import readAndroid(const QJsonObject &root) {
    for (const auto &key : requiredSections)
        rows(root, key);
    for (const auto &key : optionalSections)
        if (root.contains(key))
            rows(root, key);
    Import result;
    result.format = Format::Android;
    QJsonObject collections;
    collections.insert("subscriptions", subscriptions(root.value("subscriptions").toArray(), false));
    readPlaylists(root.value("playlists").toArray(), collections, result.skipped);
    readHistory(root, collections, result.skipped);
    const auto settings = readSettings(root.value("settings").toArray(), collections, result.skipped);
    auto savedLists = collections.value("playlists").toArray();
    for (const auto &value : root.value("savedPlaylists").toArray()) {
        const auto row = value.toObject();
        MediaItem item;
        item.kind = Kind::Playlist;
        item.id = row.value("playlistId").toString();
        item.title = row.value("title").toString();
        item.author = row.value("author").toString();
        check(validPlaylist(item.id) && !item.title.trimmed().isEmpty(), "savedPlaylists");
        item.isPublic = true;
        item.extra.insert("portablePlaylistId", item.id);
        savedLists.append(item.toJson());
    }
    if (!savedLists.isEmpty())
        collections.insert("playlists", savedLists);
    for (const auto &section : recordSections) {
        const auto records = root.value(section).toArray();
        if (records.isEmpty())
            continue;
        const auto items = convertRecords(section, records, true);
        check(items.size() == records.size(), section);
        collections.insert(section, items);
    }
    if (collections.contains("filters") || collections.contains("watchState"))
        warn(result.skipped, tr("Android filter rules and watched flags are preserved for export."));
    result.profile = {{"version", 1},
                      {"collections", collections},
                      {"settings", settings},
                      {"progress", readProgress(root.value("progress").toArray(), result.skipped)}};
    return result;
}

QJsonObject videoRow(const MediaItem &item) {
    QJsonObject result{{"videoId", item.id},
                       {"title", cleanTitle(item.title)},
                       {"author", cleanTitle(item.author)},
                       {"lengthSeconds", item.durationMs / 1000}};
    if (validChannel(item.authorId))
        result.insert("authorId", item.authorId);
    if (item.kind == Kind::Song) {
        result.insert("musicMetadata", QJsonObject{{"title", cleanTitle(item.title)},
                                                   {"artist", cleanTitle(item.author)},
                                                   {"album", cleanTitle(item.album)},
                                                   {"thumbnails", QJsonArray{}}});
    }
    return result;
}

QJsonArray writeSubscriptions(const QJsonArray &items, bool newPipe, QStringList &warnings) {
    QJsonArray result;
    for (const auto &entry : items) {
        const auto item = MediaItem::fromJson(entry.toObject());
        if (!validChannel(item.id)) {
            warn(warnings, tr("Subscriptions without a channel ID are skipped."));
            continue;
        }
        if (newPipe) {
            result.append(QJsonObject{{"url", "https://www.youtube.com/channel/" + item.id},
                                      {"name", cleanTitle(item.title)},
                                      {"service_id", 0}});
        } else {
            result.append(QJsonObject{{"channelId", item.id}, {"channelName", cleanTitle(item.title)}});
        }
    }
    return result;
}

void addLinuxPlays(QJsonArray &events, const QJsonArray &history, QHash<QString, int> *repeats = nullptr) {
    auto eventCount = events.size();
    QSet<QPair<QString, qint64>> starts;
    for (const auto &value : std::as_const(events)) {
        const auto event = value.toObject();
        const auto playedAt = QDateTime::fromString(event.value("playedAt").toString(), Qt::ISODate);
        starts.insert({event.value("trackId").toString(), playedAt.toMSecsSinceEpoch()});
    }
    for (const auto &value : history) {
        const auto item = MediaItem::fromJson(value.toObject());
        if (item.kind != Kind::Song || !validVideo(item.id))
            continue;
        QDateTime latest;
        auto add = [&](const QDateTime &date, qint64 playedMs, qint64 durationMs) {
            if (!date.isValid() || date.date().year() < 1 || date.date().year() > 9999)
                return;
            const auto start = date.toMSecsSinceEpoch();
            const auto key = qMakePair(item.id, start);
            if (starts.contains(key))
                return;
            check(eventCount < sectionLimit, "musicListeningEvents");
            ++eventCount;
            starts.insert(key);
            if (repeats) {
                if (latest.isValid())
                    ++(*repeats)[item.id];
                if (!latest.isValid() || date > latest)
                    latest = date;
                return;
            }
            const auto timestamp = date.toUTC().toString(Qt::ISODateWithMs);
            auto row = videoRow(item);
            row.insert("created", timestamp);
            row.insert("thumbnail", "");
            row.insert("lengthSeconds", qMax<qint64>(durationMs, 0) / 1000);
            const auto id = "legacy:" + item.id + ":" + QString::number(start * 1000);
            QJsonObject event{{"entry", row},          {"trackId", item.id}, {"source", "catalog"},
                              {"playedAt", timestamp}, {"id", id},           {"isLegacy", true}};
            if (playedMs >= 0 && playedMs <= std::numeric_limits<qint64>::max() / 1000)
                event.insert("elapsedMicroseconds", playedMs * 1000);
            events.append(event);
        };
        const auto current = QDateTime::fromString(item.extra.value("watchedAt").toString(), Qt::ISODate);
        add(current, item.extra.value("playedMs").toInteger(-1), item.durationMs);
        for (const auto &previous : item.extra.value("musicPlays").toArray()) {
            const auto record = previous.toObject();
            const auto start = record.value("timeMs").toInteger(-1);
            const auto played = record.value("playedMs").toInteger(-1);
            if (start <= 0 || played <= 0)
                continue;
            add(QDateTime::fromMSecsSinceEpoch(start, QTimeZone::utc()), played,
                record.value("durationMs").toInteger());
        }
        if (repeats && latest.isValid()) {
            events.append(QJsonObject{{"entry", videoRow(item)},
                                      {"trackId", item.id},
                                      {"playedAt", latest.toUTC().toString(Qt::ISODateWithMs)}});
        }
    }
}

QJsonObject writeAndroid(const QJsonObject &profile, QStringList &warnings, bool allowEmpty = false) {
    const auto collections = profile.value("collections").toObject();
    const auto preferences = profile.value("settings").toObject();
    QJsonObject result{
        {"format", "videre"},
        {"version", 1},
        {"filters", QJsonArray{}},
        {"subscriptions", writeSubscriptions(collections.value("subscriptions").toArray(), false, warnings)}};
    for (const auto &section : recordSections) {
        const auto items = collections.value(section).toArray();
        auto records = convertRecords(section, items, false);
        check(records.size() == items.size(), section);
        if (section == "musicListeningEvents")
            addLinuxPlays(records, collections.value("history").toArray());
        if (!records.isEmpty())
            result.insert(section, records);
    }
    QJsonArray settings;
    writeRecommendationSettings(profile, settings, warnings);
    writeNavigation(preferences, settings, warnings);
    auto addSetting = [&settings](const QString &key, const QString &value) {
        settings.append(QJsonObject{{"name", key}, {"value", value}});
    };
    for (auto it = switches.constBegin(); it != switches.constEnd(); ++it) {
        auto pref = preferences.value(it.value().key);
        if (it.key() == "hide-comments-by-default" && preferences.contains("showComments"))
            pref = !preferences.value("showComments").toBool() || pref.toBool();
        if (pref.isBool())
            addSetting(it.key(), pref.toBool() != it.value().inverted ? "true" : "false");
    }
    const auto step = preferences.value("skipStep");
    if (profile::portableSetting("skipStep", step))
        addSetting("skip-step", QString::number(step.toInt()));
    for (const auto &key : exceptionLists) {
        if (!preferences.contains(key))
            continue;
        const auto value = preferences.value(key);
        check(value.isArray() && community::parseExceptions(value.toArray()).has_value(), key);
        addSetting(key, QString::fromUtf8(QJsonDocument(value.toArray()).toJson(QJsonDocument::Compact)));
    }
    if (preferences.contains("downloadMusicFormat")) {
        const auto format = preferences.value("downloadMusicFormat").toString();
        if (musicFormats.contains(format))
            addSetting("music-download-output-format", format);
        else
            warn(warnings,
                 tr("Android will keep its download format. Original audio is available on Linux."));
    }
    const auto sound = preferences.value("playbackSound").toObject();
    if (sound.contains("pitch")) {
        const auto pitch = QString::number(sound.value("pitch").toInt());
        addSetting("music-playback-pitch", pitch);
        addSetting("video-playback-pitch", pitch);
    }
    if (sound.contains("subtitleScale"))
        addSetting("subtitles-size",
                   QString::number(sound.value("subtitleScale").toDouble() * androidSubtitleDefault, 'g',
                                   QLocale::FloatingPointShortest));
    if (sound.contains("transition")) {
        const auto mode = sound.value("transition").toInt(-1);
        if (mode >= 0 && mode < transitions.size())
            addSetting("music-song-transition", transitions.at(mode));
        else
            warn(warnings, tr("Gapless album playback stays on Linux."));
    }
    if (sound.contains("transitionSeconds"))
        addSetting("music-song-transition-seconds",
                   QString::number(sound.value("transitionSeconds").toInt()));
    const auto policies = preferences.value("sponsorBlockPolicies").toObject();
    for (auto it = sponsors.constBegin(); it != sponsors.constEnd(); ++it) {
        const auto policy = policies.value(it.value());
        if (policy.isUndefined())
            continue;
        if (policy == "prompt")
            warn(warnings, tr("Android turns off SponsorBlock categories that require a prompt on Linux."));
        addSetting(it.key(), policy == "skip" ? "true" : "false");
    }
    if (preferences.contains("network/videoHeight")) {
        const auto height = preferences.value("network/videoHeight").toInt();
        if (videoHeights.contains(height)) {
            addSetting("last-video-quality", QString::number(height));
            addSetting("remember-video-quality", "true");
        } else {
            warn(warnings, tr("Automatic video quality choices stay on Linux."));
        }
    }
    if (preferences.contains("network/audioKbps")) {
        const auto kbps = preferences.value("network/audioKbps").toInt();
        if (kbps == -1 || kbps == 0)
            addSetting("music-streaming-quality", kbps == -1 ? "dataSaver" : "highest");
        else
            warn(warnings, tr("Fixed audio bitrates stay on Linux."));
    }
    const auto repeat = preferences.value("repeatMode").toInt(-1);
    if (repeat >= 0 && repeat <= 2)
        addSetting("player-repeat", QString::number(repeat));
    const auto searches = preferences.value("searchHistoryLimit").toInt();
    if (searches > 0 && searches <= searchLimit)
        addSetting("search-history-limit", QString::number(searches));
    const auto rate = preferences.value("rate").toDouble();
    if (rate >= .1 && rate <= 6)
        for (const auto &key : {"last-speed", "video-playback-speed", "music-playback-speed"})
            addSetting(key, QString::number(rate, 'g', QLocale::FloatingPointShortest));
    const auto language = preferences.value("language").toString();
    if (localeCode.match(language).hasMatch())
        addSetting("locale", language);
    if (preferences.value("reduceMotion").isBool())
        addSetting("motion-preference", preferences.value("reduceMotion").toBool() ? "reduced" : "system");
    const auto country = preferences.value("country").toString().toUpper();
    if (countryCode.match(country).hasMatch())
        addSetting("browsing-country", country);
    const auto theme = preferences.value("theme").toString();
    if (theme == "system" || theme == "light" || theme == "dark")
        addSetting("theme-mode", theme);
    const auto palette = palettes.key(preferences.value("palette").toString());
    if (!palette.isEmpty())
        addSetting("theme-palette", palette);

    QHash<QString, qint64> durations;
    QJsonArray playlists;
    auto writeList = [&](const QString &id, const QString &title, const QJsonArray &items) {
        QJsonArray videos;
        for (const auto &entry : items) {
            const auto item = MediaItem::fromJson(entry.toObject());
            if ((item.kind != Kind::Song && item.kind != Kind::Video) || !validVideo(item.id)) {
                warn(warnings, tr("Local files and non-catalog entries cannot travel in Android playlists."));
                continue;
            }
            videos.append(videoRow(item));
            if (item.durationMs > 0)
                durations.insert(item.id, item.durationMs / 1000);
        }
        check(videos.size() <= playlistLimit, "playlists");
        playlists.append(QJsonObject{{"playlistId", id},
                                     {"title", title},
                                     {"author", ""},
                                     {"type", "local"},
                                     {"videoCount", videos.size()},
                                     {"videos", videos}});
    };
    if (collections.contains("watchLater"))
        writeList("local:watch-later", tr("Watch later"), collections.value("watchLater").toArray());

    QJsonArray savedPlaylists;
    QSet<QString> listTitles;
    for (const auto &record : collections.value("playlists").toArray()) {
        const auto list = MediaItem::fromJson(record.toObject());
        if (!list.id.startsWith("playlist:")) {
            const bool publicList =
                list.isPublic || list.extra.value("portablePlaylistId").toString() == list.id;
            if (publicList && validPlaylist(list.id) && !list.title.trimmed().isEmpty()) {
                savedPlaylists.append(QJsonObject{{"playlistId", list.id},
                                                  {"title", cleanTitle(list.title)},
                                                  {"author", cleanTitle(list.author)},
                                                  {"videoCount", 0},
                                                  {"previews", QJsonArray{}}});
            } else {
                warn(warnings, tr("Private and account playlists stay on this device."));
            }
            continue;
        }
        const auto title = list.id.sliced(9);
        listTitles.insert(title);
        auto id = list.extra.value("portablePlaylistId").toString();
        if (!playlistId.match(id).hasMatch() || id == "local:watch-later") {
            const auto uuid = QUuid::createUuidV5(QUuid(), ("videre:" + title).toUtf8());
            id = "local:" + uuid.toString(QUuid::WithoutBraces);
        }
        writeList(id, title, collections.value(list.id).toArray());
    }
    if (!savedPlaylists.isEmpty())
        result.insert("savedPlaylists", savedPlaylists);
    for (auto it = collections.begin(); it != collections.end(); ++it) {
        if (it.key().startsWith("playlist:")) {
            const auto title = it.key().sliced(9);
            if (listTitles.contains(title))
                continue;
            const auto uuid = QUuid::createUuidV5(QUuid(), ("videre:" + title).toUtf8());
            writeList("local:" + uuid.toString(QUuid::WithoutBraces), title, it.value().toArray());
        } else if (!recordSections.contains(it.key()) && it.key() != "history" &&
                   it.key() != "subscriptions" && it.key() != "favorites" && it.key() != "watchLater" &&
                   it.key() != "playlists" && !it.value().toArray().isEmpty()) {
            warn(warnings, tr("Other Linux collections are omitted. Use a Linux backup to keep them."));
        }
    }

    QJsonArray music;
    QJsonArray favoriteVideos;
    for (const auto &record : collections.value("favorites").toArray()) {
        const auto item = MediaItem::fromJson(record.toObject());
        if (item.kind == Kind::Video && validVideo(item.id)) {
            favoriteVideos.append(record);
            continue;
        }
        if (!musicKinds.contains(item.kind) || !musicId.match(item.id).hasMatch() ||
            (item.kind == Kind::Playlist && !validPlaylist(item.id)) || item.title.trimmed().isEmpty()) {
            warn(warnings, tr("Some favorites have no portable Music bookmark."));
            continue;
        }
        QJsonObject entry{{"kind", musicKinds.value(item.kind)},
                          {"title", cleanTitle(item.title)},
                          {"subtitle", cleanTitle(item.author)},
                          {"id", item.id},
                          {"thumbnails", QJsonArray{}}};
        if (!item.album.trimmed().isEmpty())
            entry.insert("album", cleanTitle(item.album));
        if (item.durationMs > 0 && item.durationMs / 1000 <= 604800)
            entry.insert("durationSeconds", item.durationMs / 1000);
        music.append(entry);
    }
    if (!favoriteVideos.isEmpty()) {
        writeList("local:videre-video-favorites", tr("Favorite videos"), favoriteVideos);
        warn(warnings, tr("Favorite videos are exported as a local playlist."));
    }
    if (!music.isEmpty()) {
        QJsonObject library{{"version", 1}, {"entries", music}, {"playlists", QJsonArray{}}};
        const auto json = QJsonDocument(library).toJson(QJsonDocument::Compact);
        check(music.size() <= playlistLimit && json.size() <= musicLimit, "music-library-v1");
        addSetting("music-library-v1", QString::fromUtf8(json));
    }
    result.insert("playlists", playlists);
    result.insert("settings", settings);

    QJsonArray history, videoHistory, songHistory;
    QSet<QString> historyIds;
    for (const auto &record : collections.value("history").toArray()) {
        const auto item = MediaItem::fromJson(record.toObject());
        const auto date = QDateTime::fromString(item.extra.value("watchedAt").toString(), Qt::ISODate);
        if ((item.kind != Kind::Video && item.kind != Kind::Song) || !date.isValid() ||
            !validVideo(item.id)) {
            warn(warnings, tr("History requires a catalog ID and playback date."));
            continue;
        }
        auto row = videoRow(item);
        row.insert("created", date.toUTC().toString(Qt::ISODateWithMs));
        row.insert("thumbnail", "");
        if (!historyIds.contains(item.id))
            history.append(row);
        historyIds.insert(item.id);
        if (item.kind == Kind::Song)
            songHistory.append(row);
        else
            videoHistory.append(row);
        if (item.durationMs > 0)
            durations.insert(item.id, item.durationMs / 1000);
    }
    result.insert("history", history);
    result.insert("musicHistory", songHistory);
    result.insert("videoHistory", videoHistory);

    QJsonArray progress;
    const auto positions = profile.value("progress").toObject();
    QSet<QString> videoIds;
    for (auto it = positions.begin(); it != positions.end(); ++it) {
        const auto key = it.key();
        const auto id = key.mid(2);
        if ((!key.startsWith("0:") && !key.startsWith("1:")) || !validVideo(id)) {
            warn(warnings, tr("Playback positions for local files are excluded."));
            continue;
        }
        if (videoIds.contains(id))
            continue;
        videoIds.insert(id);
        const auto seconds = it.value().toInteger() / 1000;
        const auto duration = durations.value(id);
        const auto ratio = duration ? std::min(1.0, double(seconds) / duration) : 0.0;
        QJsonObject row{{"videoId", id}, {"progress", ratio}, {"positionSeconds", seconds}};
        if (duration)
            row.insert("durationSeconds", duration);
        progress.append(row);
    }
    result.insert("progress", progress);
    if (!allowEmpty && std::none_of(result.constBegin(), result.constEnd(), [](const QJsonValue &value) {
            return value.isArray() && !value.toArray().isEmpty();
        }))
        throw Invalid{tr(
            "No entries can be exported to Android. Choose Videre for Linux to keep this profile’s data.")};
    return result;
}

QJsonObject musicHistory(const QJsonObject &collections, bool countsOnly) {
    const auto records = collections.value("musicListeningEvents").toArray();
    auto events = convertRecords("musicListeningEvents", records, false);
    check(records.size() == events.size(), "musicListeningEvents");
    QHash<QString, int> repeats;
    addLinuxPlays(events, collections.value("history").toArray(), countsOnly ? &repeats : nullptr);
    if (events.isEmpty())
        throw Invalid{tr("There are no dated Music plays to export.")};
    check(events.size() <= sectionLimit, "musicListeningEvents");
    QHash<QString, int> indexes;
    QJsonArray counts;
    QList<QJsonObject> ordered;
    ordered.reserve(events.size());
    for (const auto &value : std::as_const(events))
        ordered.append(value.toObject());
    std::stable_sort(ordered.begin(), ordered.end(), [](const auto &left, const auto &right) {
        return left.value("playedAt").toString() > right.value("playedAt").toString();
    });
    events = {};
    for (const auto &event : std::as_const(ordered)) {
        if (!countsOnly)
            events.append(event);
        const auto id = event.value("trackId").toString();
        if (!indexes.contains(id)) {
            const auto entry = event.value("entry").toObject();
            const auto meta = entry.value("musicMetadata").toObject();
            indexes.insert(id, counts.size());
            counts.append(
                QJsonObject{{"trackId", id},
                            {"playCount", 1 + repeats.value(id)},
                            {"title", meta.value("title").toString(entry.value("title").toString())},
                            {"artist", meta.value("artist").toString(entry.value("author").toString())}});
        } else {
            const auto index = indexes.value(id);
            auto row = counts.at(index).toObject();
            row.insert("playCount", row.value("playCount").toInt() + 1);
            counts.replace(index, row);
        }
    }
    return {{"format", "videre-music-history"}, {"version", 1}, {"events", events}, {"playCounts", counts}};
}

QByteArray playCounts(const QJsonArray &rows) {
    QByteArray bytes("trackId,title,artist,playCount\r\n");
    for (const auto &value : rows) {
        const auto row = value.toObject();
        for (const auto key : {"trackId", "title", "artist"}) {
            auto field = row.value(key).toString().toUtf8();
            field.replace("\"", "\"\"");
            if (!field.isEmpty() && QByteArray("=+-@\t\r").contains(field.front()))
                field.prepend('\'');
            bytes += '"' + field + "\",";
        }
        bytes += QByteArray::number(row.value("playCount").toInt()) + "\r\n";
    }
    return bytes;
}

qsizetype countRecords(const QJsonObject &profile) {
    const auto collections = profile.value("collections");
    const auto settings = profile.value("settings");
    const auto progress = profile.value("progress");
    check(collections.isObject() && settings.isObject() && progress.isObject(), "profile");
    qsizetype count = settings.toObject().size() + progress.toObject().size();
    const auto groups = collections.toObject();
    for (auto it = groups.begin(); it != groups.end(); ++it) {
        check(it.value().isArray() && it.value().toArray().size() <= sectionLimit, "collections");
        count += it.value().toArray().size();
    }
    return count;
}
}

QJsonObject androidProfile(const QJsonObject &profile, QStringList &warnings) {
    return writeAndroid(profile, warnings, true);
}

QJsonObject linuxProfile(const QJsonObject &android, QStringList &warnings) {
    auto imported = readAndroid(android);
    warnings.append(imported.skipped);
    return imported.profile;
}

Import decode(const QByteArray &data) {
    Import result;
    try {
        if (data.size() > documentLimit)
            throw Invalid{tr("Backups must be 10 MiB or smaller.")};
        const auto root = QJsonDocument::fromJson(data).object();
        const auto format = root.value("format").toString();
        if (format == "videre-full-backup")
            throw Invalid{tr("Open this file with Restore encrypted profiles.")};
        if (!root.contains("format") && root.contains("subscriptions")) {
            const auto subs = subscriptions(rows(root, "subscriptions"), true);
            if (subs.isEmpty())
                throw Invalid{tr("The subscription list is empty.")};
            result.format = Format::NewPipe;
            result.profile = {{"version", 1},
                              {"settings", QJsonObject{}},
                              {"progress", QJsonObject{}},
                              {"collections", QJsonObject{{"subscriptions", subs}}}};
        } else if (root.value("version").toInt() == 1 && format == nativeFormat) {
            result.profile = root;
            result.profile.remove("format");
        } else if (root.value("version").toInt() == 1 && format == "videre") {
            result = readAndroid(root);
        } else if (root.value("version").toInt() == 1 && format == "videre-music-history") {
            QJsonObject library{{"musicListeningEvents", rows(root, "events")}};
            for (const auto &name : requiredSections)
                library.insert(name, QJsonArray{});
            result = readAndroid(library);
            result.format = Format::MusicHistory;
        } else {
            throw Invalid{tr("Choose a supported Videre library or NewPipe subscriptions JSON file.")};
        }
        result.count = countRecords(result.profile);
        if (!result.count)
            throw Invalid{tr("No supported library entries were found.")};
    } catch (const Invalid &failure) {
        result.profile = {};
        result.error = failure.message;
    }
    return result;
}

QByteArray encode(const QJsonObject &profile, Format format, QString &error, QStringList &skipped) {
    error.clear();
    skipped.clear();
    try {
        if (profile.value("version").toInt() != 1 || !countRecords(profile))
            throw Invalid{tr("There is no library data to export in this profile.")};
        QJsonObject result;
        switch (format) {
        case Format::Native:
            result = profile;
            result.insert("format", nativeFormat);
            break;
        case Format::Android:
            result = writeAndroid(profile, skipped);
            break;
        case Format::MusicHistory:
        case Format::PlayCounts:
            result = musicHistory(profile.value("collections").toObject(), format == Format::PlayCounts);
            break;
        case Format::NewPipe: {
            const auto collections = profile.value("collections").toObject();
            const auto subs = writeSubscriptions(collections.value("subscriptions").toArray(), true, skipped);
            if (subs.isEmpty())
                throw Invalid{tr("There are no channel subscriptions to export.")};
            result.insert("subscriptions", subs);
            break;
        }
        }
        auto bytes = format == Format::PlayCounts ? playCounts(result.value("playCounts").toArray())
                                                  : QJsonDocument(result).toJson(QJsonDocument::Compact);
        if (bytes.size() > documentLimit)
            throw Invalid{tr("The backup exceeds 10 MiB. Export a smaller selection instead.")};
        return bytes;
    } catch (const Invalid &failure) {
        error = failure.message;
        return {};
    }
}

}
