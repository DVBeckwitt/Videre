#include "recommendations.h"
#include "profiles_p.h"
#include "core/models.h"
#include "recommendations/learning.h"

#include <QJsonDocument>
#include <QRegularExpression>
#include <QSet>

namespace videre::transfer {
namespace {

struct Domain {
    QString key;
    QString enabled;
    QString explicitTerms;
    QString importedTerms;
    Kind kind;
};

const Domain watch{"recommendations-video-v1", "watchLearningEnabled", "interests",
                   "watchSubscriptionInterests", Kind::Video};
const Domain music{"recommendations-music-v1", "musicLearningEnabled", "musicInterests",
                   "musicSubscriptionInterests", Kind::Song};
constexpr qsizetype maxBytes = 2 * 1024 * 1024;
constexpr int maxExclusions = 2000;
constexpr int maxDismissals = 5000;
constexpr int maxCreatorLabels = 160;
constexpr int maxIgnored = 500;
constexpr int maxLabel = 200;
const QRegularExpression recordingId(R"(\A[A-Za-z0-9_-]{11}\z)");

void require(bool valid) {
    if (!valid)
        throw Invalid{QObject::tr("Recommendation settings are invalid or too large.")};
}

void warn(QStringList &notices, const QString &message) {
    if (!notices.contains(message))
        notices.append(message);
}

QString label(QString text, int limit = maxLabel) {
    static const QRegularExpression link(R"((?:[A-Za-z][A-Za-z0-9+.-]*://|www\.)\S+)",
                                         QRegularExpression::CaseInsensitiveOption);
    text.remove(link);
    text = text.trimmed();
    if (text.size() <= limit)
        return text;
    const auto points = text.toStdU32String();
    return QString::fromUcs4(points.data(), std::min<qsizetype>(limit, points.size())).trimmed();
}

QJsonArray rows(const QJsonValue &value, int limit) {
    require(value.isUndefined() || (value.isArray() && value.toArray().size() <= limit));
    return value.toArray();
}

void readTerms(const QJsonValue &value, QJsonObject &settings, const QString &key) {
    if (value.isUndefined())
        return;
    const auto terms = rows(value, preferences::keywordCount);
    for (const auto &term : terms)
        require(!term.toString().trimmed().isEmpty() && term.toString().size() <= preferences::keywordLength);
    settings.insert(key, terms);
}

void writeTerms(const QJsonValue &value, QJsonObject &snapshot, const QString &key, QStringList &notices) {
    if (value.isUndefined())
        return;
    QJsonArray terms;
    for (const auto &entry : value.toArray()) {
        const auto text = entry.toString().trimmed();
        if (text.isEmpty() || text.size() > preferences::keywordLength ||
            terms.size() >= preferences::keywordCount) {
            warn(notices, QObject::tr("Some keywords exceed Android’s length or count limits."));
            continue;
        }
        terms.append(text);
    }
    snapshot.insert(key, terms);
}

QJsonArray readIgnored(const QJsonValue &value, QStringList &notices) {
    QJsonArray result;
    QSet<QString> known;
    for (const auto &entry : rows(value, maxIgnored)) {
        const auto fields = entry.toArray();
        require(fields.size() == 4 && fields.at(1).isString() && fields.at(2).isString() &&
                fields.at(3).toInteger(-1) >= 0);
        const auto identity = fields.first().toArray();
        require(identity.size() == 4);
        if (!identity.at(1).isNull() || !identity.at(2).isNull())
            warn(notices, QObject::tr("Linux ignores each selected song by ID. Related alternate recordings "
                                      "may still be recommended."));
        MediaItem song;
        song.kind = Kind::Song;
        song.id = identity.first().toString();
        if (song.id.startsWith("device:")) {
            warn(notices, QObject::tr("Ignored local recordings stay on the original device."));
            continue;
        }
        require(recordingId.match(song.id).hasMatch() && !known.contains(song.id));
        known.insert(song.id);
        song.title = label(fields.at(1).toString());
        song.author = label(fields.at(2).toString());
        result.append(song.toJson());
    }
    return result;
}

QJsonArray writeIgnored(const QJsonArray &songs, QStringList &notices) {
    QJsonArray result;
    QSet<QString> known;
    for (const auto &entry : songs) {
        const auto item = entry.toObject();
        const auto id = item.value("id").toString();
        if (!recordingId.match(id).hasMatch() || known.contains(id) || result.size() >= maxIgnored) {
            warn(notices, QObject::tr("Android supports up to 500 unique ignored catalog songs."));
            continue;
        }
        known.insert(id);
        result.append(QJsonArray{QJsonArray{id, QJsonValue::Null, QJsonValue::Null, QJsonValue::Null},
                                 label(item.value("title").toString()),
                                 label(item.value("author").toString()), 0});
    }
    return result;
}

void readBlocks(const QJsonObject &snapshot, const Domain &domain, QJsonObject &collections,
                QStringList &notices) {
    auto hidden = collections.value("hidden").toArray();
    QSet<QString> known;
    for (const auto &row : hidden)
        known.insert(row.toObject().value("id").toString());
    const auto state = snapshot.value("state").toObject();
    auto ids = rows(snapshot.value("blockedIds"), maxExclusions);
    const bool forMusic = domain.kind == Kind::Song;
    const auto suppressed =
        forMusic ? snapshot.value("blockedMusicRecordings") : state.value("suppressedVideoIds");
    require(suppressed.isUndefined() ||
            (suppressed.isObject() &&
             suppressed.toObject().size() <= (forMusic ? maxExclusions : maxDismissals)));
    const auto related = suppressed.toObject();
    for (auto it = related.constBegin(); it != related.constEnd(); ++it)
        ids.append(it.key());
    for (const auto &entry : std::as_const(ids)) {
        MediaItem item;
        require(entry.isString());
        item.id = entry.toString();
        if (!recordingId.match(item.id).hasMatch()) {
            warn(notices, QObject::tr("Only hidden items with catalog IDs can be transferred."));
            continue;
        }
        if (known.contains(item.id))
            continue;
        known.insert(item.id);
        item.kind = domain.kind;
        item.title = item.id;
        hidden.append(item.toJson());
    }
    if (!hidden.isEmpty())
        collections.insert("hidden", hidden);
    auto blocked = collections.value("blockedChannels").toArray();
    known.clear();
    for (const auto &row : blocked)
        known.insert(row.toObject().value("id").toString());
    const auto labels = snapshot.value("blockedCreatorLabels").toObject();
    auto creators = rows(snapshot.value("blockedCreators"), maxExclusions);
    const auto field = domain.kind == Kind::Song ? "blockedArtists" : "blockedChannels";
    for (const auto &creator : rows(state.value(field), maxExclusions))
        creators.append(creator);
    for (const auto &entry : std::as_const(creators)) {
        require(entry.isString());
        const auto creator = entry.toString();
        auto id = creator;
        if (creator.startsWith("artist:") || creator.startsWith("uploader:"))
            id = creator.section(':', 1);
        if (!preferences::validChannel(id)) {
            warn(notices, QObject::tr("Creator blocks without a channel ID cannot be restored on Linux."));
            continue;
        }
        if (known.contains(id))
            continue;
        known.insert(id);
        MediaItem item;
        item.kind = Kind::Channel;
        item.id = id;
        item.title = label(labels.value(creator).toString(id));
        blocked.append(item.toJson());
    }
    if (!blocked.isEmpty())
        collections.insert("blockedChannels", blocked);
    if (!creators.isEmpty() || !hidden.isEmpty())
        warn(notices,
             QObject::tr("On Linux, hidden videos and blocked channels apply to both Watch and Music."));
}

void writeBlocks(const QJsonObject &collections, const Domain &domain, QJsonObject &snapshot,
                 QStringList &notices) {
    QJsonArray hidden;
    QSet<QString> seen;
    for (const auto &entry : collections.value("hidden").toArray()) {
        const auto item = entry.toObject();
        const auto kind = item.value("kind").toInt(-1);
        if (kind != static_cast<int>(Kind::Song) && kind != static_cast<int>(Kind::Video)) {
            warn(notices, QObject::tr("Only hidden videos and songs can be transferred to Android."));
            continue;
        }
        const auto id = item.value("id").toString();
        if (seen.contains(id))
            continue;
        if (!recordingId.match(id).hasMatch() || hidden.size() >= maxExclusions) {
            warn(notices, QObject::tr("Some hidden items cannot be transferred to Android."));
            continue;
        }
        seen.insert(id);
        hidden.append(id);
    }
    QJsonArray creators;
    QJsonObject labels;
    for (const auto &entry : collections.value("blockedChannels").toArray()) {
        const auto item = entry.toObject();
        const auto id = item.value("id").toString();
        if (!preferences::validChannel(id)) {
            warn(notices, QObject::tr("Some blocked channels cannot be transferred to Android."));
            continue;
        }
        const QStringList keys =
            domain.kind == Kind::Song ? QStringList{"uploader:" + id, "artist:" + id} : QStringList{id};
        for (const auto &key : keys) {
            if (labels.contains(key))
                continue;
            if (creators.size() >= maxExclusions) {
                warn(notices, QObject::tr("Some blocked channels exceed Android’s limits."));
                break;
            }
            labels.insert(key, label(item.value("title").toString(id), maxCreatorLabels));
            creators.append(key);
        }
    }
    if (!hidden.isEmpty())
        snapshot.insert("blockedIds", hidden);
    if (!creators.isEmpty())
        snapshot.insert("blockedCreators", creators);
    if (!labels.isEmpty())
        snapshot.insert("blockedCreatorLabels", labels);
}

}

QJsonArray portableStarterArtists(const QJsonValue &value) {
    QJsonArray artists;
    QSet<QString> seen;
    require(value.isArray());
    for (const auto &entry : rows(value, preferences::starterCount)) {
        const auto artist = entry.toObject();
        const auto name =
            (entry.isString() ? entry.toString() : artist.value("name").toString()).simplified();
        const auto id = artist.value("id").toString();
        const auto key = id.isEmpty() ? "name:" + preferences::artistKey(name) : id;
        require(preferences::validArtistName(name) &&
                (!artist.contains("id") || preferences::validChannel(id)) && !seen.contains(key));
        seen.insert(key);
        if (id.isEmpty())
            artists.append(name);
        else
            artists.append(QJsonObject{{"id", id}, {"name", name}});
    }
    return artists;
}

bool readRecommendationSetting(const QString &key, const QString &text, QJsonObject &settings,
                               QJsonObject &collections, QStringList &notices) {
    if (key != watch.key && key != music.key)
        return false;
    const auto &domain = key == watch.key ? watch : music;
    const auto bytes = text.toUtf8();
    require(bytes.size() <= maxBytes && !settings.contains(domain.enabled));
    const auto snapshot = QJsonDocument::fromJson(bytes).object();
    require(snapshot.value("version") == 1 && snapshot.value("enabled").isBool() &&
            snapshot.value("revision").toInteger(-1) >= 0 && snapshot.value("state").isObject() &&
            snapshot.value("eventIds").isArray() && snapshot.value("blockedIds").isArray() &&
            snapshot.value("blockedCreators").isArray());
    settings.insert(domain.enabled, snapshot.value("enabled"));
    readTerms(snapshot.value("explicitInterests"), settings, domain.explicitTerms);
    readTerms(snapshot.value("subscriptionInterests"), settings, domain.importedTerms);
    readBlocks(snapshot, domain, collections, notices);
    if (domain.kind == Kind::Song) {
        const auto variety = snapshot.value("musicDiscoveryVariety");
        if (!variety.isUndefined()) {
            require(variety == "familiar" || variety == "balanced" || variety == "newArtists");
            settings.insert("musicVariety", variety);
        }
        const auto ignored = readIgnored(snapshot.value("ignoredMusicSongs"), notices);
        if (!ignored.isEmpty())
            collections.insert("ignoredMusic", ignored);
    }
    if (!snapshot.value("state").toObject().isEmpty() || snapshot.contains("musicReplay"))
        warn(notices,
             QObject::tr(
                 "Recommendation models stay on Android. Linux learns from local history when enabled."));
    return true;
}

void writeRecommendationSettings(const QJsonObject &profile, QJsonArray &settings, QStringList &notices) {
    const auto prefs = profile.value("settings").toObject();
    const auto collections = profile.value("collections").toObject();
    const bool global =
        prefs.value("recommendations").toBool(true) && prefs.value("rememberHistory").toBool(true);
    for (const auto &domain : {watch, music}) {
        QJsonObject snapshot;
        writeTerms(prefs.value(domain.explicitTerms), snapshot, "explicitInterests", notices);
        writeTerms(prefs.value(domain.importedTerms), snapshot, "subscriptionInterests", notices);
        writeBlocks(collections, domain, snapshot, notices);
        if (domain.kind == Kind::Song) {
            if (prefs.contains("musicVariety"))
                snapshot.insert("musicDiscoveryVariety", prefs.value("musicVariety"));
            const auto ignored = writeIgnored(collections.value("ignoredMusic").toArray(), notices);
            if (!ignored.isEmpty())
                snapshot.insert("ignoredMusicSongs", ignored);
        }
        if (global && !prefs.contains(domain.enabled) && snapshot.isEmpty())
            continue;
        for (const auto &key : {"blockedIds", "blockedCreators", "eventIds"})
            if (!snapshot.contains(key))
                snapshot.insert(key, QJsonArray{});
        snapshot.insert("version", 1);
        snapshot.insert("enabled", global && prefs.value(domain.enabled).toBool(true));
        snapshot.insert("revision", 0);
        snapshot.insert("state", QJsonObject{});
        const auto json = QJsonDocument(snapshot).toJson(QJsonDocument::Compact);
        require(json.size() <= maxBytes);
        settings.append(QJsonObject{{"name", domain.key}, {"value", QString::fromUtf8(json)}});
    }
}

}
