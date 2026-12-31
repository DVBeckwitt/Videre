#include "similar.h"

#include "recommendations/preferences.h"
#include <QJsonArray>
#include <QJsonDocument>
#include <QRegularExpression>
#include <utility>

namespace videre::charts {
namespace {
constexpr int maxResults = 20;
constexpr int maxCandidates = 256;

bool validLabel(const QString &text) {
    static const QRegularExpression invalid(R"([\x00-\x1f\x7f-\x9f\x{202a}-\x{202e}\x{2066}-\x{2069}]|://)");
    return !text.trimmed().isEmpty() && text.size() <= 512 && !invalid.match(text).hasMatch();
}

QString normalized(const QString &name) {
    static const QRegularExpression accents(R"(\p{Mn}+)");
    return name.normalized(QString::NormalizationForm_D).remove(accents).toCaseFolded().simplified();
}

QString identity(const QString &artist, const QString &song) {
    return normalized(artist) + QChar::Null + normalized(song);
}

bool validId(const QString &id) {
    static const QRegularExpression uuid(R"(\A[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\z)",
                                         QRegularExpression::CaseInsensitiveOption);
    return uuid.match(id).hasMatch();
}

QJsonArray candidates(const QByteArray &body) {
    if (body.size() > byteLimit(Feed::ListenBrainz))
        return {};
    return QJsonDocument::fromJson(body).array();
}

}

std::optional<Seed> seedFor(App &app, const MediaItem &item) {
    auto &store = app.store();
    if (store.setting("incognito").toBool() || item.kind != Kind::Song || !item.isPublic ||
        item.id.size() != 11 || !validRecordingId(item.id) || item.live || !item.url.isEmpty() ||
        preferences::restrictedSuggestion(item) || item.extra["isUpcoming"].toBool() ||
        !validLabel(item.author) || !validLabel(item.title) || musicIgnored(store, item) ||
        store.contains("hidden", item))
        return {};
    Seed seed{item.title.simplified(), item.author.simplified(), {}, {}};
    for (const auto &blocked : store.items("blockedChannels")) {
        if (!item.authorId.isEmpty() && blocked.id == item.authorId)
            return {};
        seed.blockedArtists.insert(normalized(blocked.title));
        seed.blockedArtists.insert(normalized(blocked.author));
    }
    if (seed.blockedArtists.contains(normalized(seed.artist)))
        return {};
    const auto anchor = identity(seed.artist, seed.title);
    for (const auto &name : {"hidden", "ignoredMusic"}) {
        for (const auto &row : store.items(name)) {
            if (row.kind != Kind::Song && row.kind != Kind::Video)
                continue;
            if (row.id == item.id)
                return {};
            seed.excludedRecordings.insert(identity(row.author, row.title));
        }
    }
    if (seed.excludedRecordings.contains(anchor))
        return {};
    seed.excludedRecordings.insert(anchor);
    return seed;
}

QList<Entry> outsideQueue(const QList<Entry> &songs, const Items &queue) {
    if (queue.isEmpty() || songs.isEmpty())
        return songs.mid(0, maxResults);
    QSet<QString> available;
    for (const auto &song : songs)
        available.insert(identity(song.artist, song.title));
    for (const auto &track : queue) {
        if (track.kind == Kind::Song || track.kind == Kind::LocalAudio)
            available.remove(identity(track.author, track.title));
        if (available.isEmpty())
            return {};
    }
    QList<Entry> result;
    for (const auto &song : songs) {
        if (available.contains(identity(song.artist, song.title)))
            result.append({int(result.size()) + 1, song.title, song.artist});
        if (result.size() == maxResults)
            break;
    }
    return result;
}

QUrl lookupUrl(const Seed &seed) {
    return QUrl::fromEncoded("https://labs.api.listenbrainz.org/recording-search/json?query=" +
                                 QUrl::toPercentEncoding(seed.artist + ' ' + seed.title),
                             QUrl::StrictMode);
}

QByteArray recommendationBody(const QString &recording) {
    if (!validId(recording))
        return {};
    const QJsonObject query{{"recording_mbids", QJsonArray{recording}},
                            {"algorithm", "session_based_days_7500_session_300_contribution_5_threshold_15_"
                                          "limit_50_skip_30_top_n_listeners_1000"}};
    return QJsonDocument(QJsonArray{query}).toJson(QJsonDocument::Compact);
}

QString exactRecording(const Seed &seed, const QByteArray &body) {
    const auto rows = candidates(body);
    const auto wanted = identity(seed.artist, seed.title);
    for (qsizetype i = 0; i < rows.size() && i < maxCandidates; ++i) {
        const auto row = rows.at(i).toObject();
        const auto id = row["recording_mbid"].toString();
        const auto artist = row["artist_credit_name"].toString();
        const auto title = row["recording_name"].toString();
        if (validId(id) && validLabel(artist) && validLabel(title) && identity(artist, title) == wanted)
            return id;
    }
    return {};
}

Snapshot suggestions(const Seed &seed, const QString &recording, const QByteArray &body) {
    if (!validId(recording))
        return {};
    const auto rows = candidates(body);
    auto seen = seed.excludedRecordings;
    QList<QString> order;
    QHash<QString, QList<Entry>> groups;
    for (qsizetype i = 0; i < rows.size() && i < maxCandidates; ++i) {
        const auto row = rows.at(i).toObject();
        const auto id = row["recording_mbid"].toString();
        const auto artist = row["artist_credit_name"].toString();
        const auto title = row["recording_name"].toString();
        if (id == recording || !validLabel(artist) || !validLabel(title))
            continue;
        const auto name = normalized(artist);
        const auto key = identity(artist, title);
        if (seed.blockedArtists.contains(name) || seen.contains(key))
            continue;
        seen.insert(key);
        auto &entries = groups[name];
        if (entries.isEmpty())
            order.append(name);
        entries.append({0, title.simplified(), artist.simplified()});
    }
    Snapshot result;
    for (int round = 0; round < maxCandidates; ++round) {
        const auto before = result.rows.size();
        for (const auto &artist : std::as_const(order)) {
            const auto &entries = groups[artist];
            if (entries.size() <= round)
                continue;
            auto entry = entries.at(round);
            entry.rank = int(result.rows.size()) + 1;
            result.rows.append(entry);
        }
        if (result.rows.size() == before)
            break;
    }
    return result;
}
}
