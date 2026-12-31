#include "recommendations/rank.h"
#include "recommendations/learning.h"
#include "recommendations/shelves.h"
#include "ranking_p.h"
#include "words.h"

#include <QDateTime>
#include <QJsonArray>
#include <QTest>
#include <cmath>

using namespace videre;
using videre::ranking::Words;

namespace {

constexpr qint64 minute = 60'000;
constexpr qint64 hour = 60 * minute;
constexpr qint64 day = 24 * hour;
constexpr qint64 now = 1'800'000'000'000;

RecommendationOptions fixedClock() {
    RecommendationOptions options;
    options.nowMs = now;
    return options;
}

MediaItem video(QString id, QString authorId = {}, QString title = {}) {
    MediaItem item;
    item.id = id;
    item.authorId = authorId;
    item.title = title.isEmpty() ? id : title;
    item.durationMs = 100'000;
    return item;
}

MediaItem publicVideo(QString id, QString authorId, QString title) {
    auto item = video(id, authorId, title);
    item.isPublic = true;
    return item;
}

MediaItem song(QString id, QString authorId, QString title = {}) {
    auto item = video(id, authorId, title);
    item.kind = Kind::Song;
    return item;
}

MediaItem played(MediaItem item, qint64 ago = 0, qint64 position = 90'000) {
    item.extra["watchedAt"] = QDateTime::fromMSecsSinceEpoch(now - ago).toUTC().toString(Qt::ISODateWithMs);
    item.extra["positionMs"] = position;
    return item;
}

QStringList ids(const Items &items) {
    QStringList result;
    for (const auto &item : items)
        result.append(item.id);
    return result;
}

QString signal(const MediaItem &item) {
    return item.extra.value("recommendationSignal").toString();
}

double score(const MediaItem &item) {
    return item.extra.value("recommendationScore").toDouble();
}

}

class RankingTest : public QObject {
    Q_OBJECT
private slots:
    void localPeriodsMatchCalendarBoundaries() {
        const auto reference = [](qint64 time) {
            const auto local = QDateTime::fromMSecsSinceEpoch(time);
            return std::pair(local.date().dayOfWeek() >= 6, local.time().hour() / 6);
        };
        for (const QDate date : {QDate(2026, 3, 6), QDate(2026, 10, 30), QDate(2026, 12, 31)}) {
            const auto start = QDateTime(date, QTime(0, 0)).toMSecsSinceEpoch();
            for (int shift = 0; shift < 8; ++shift) {
                const auto anchor = start + shift * 6 * hour;
                const auto expected = reference(anchor);
                const ranking::LocalPeriod period(anchor);
                for (qint64 at = start; at <= start + 4 * day; at += 30 * minute) {
                    QCOMPARE(period.includes(at - 1), reference(at - 1) == expected);
                    QCOMPARE(period.includes(at), reference(at) == expected);
                }
            }
        }
    }

    void filtersPrecedeLimit() {
        const Items feed = {video("blocked", "blocked-channel"), video("watched"), video("followed", "followed"),
                            video("blocked-topic", {}, "An example of car racing"), video("hidden"),
                            video("short"), video("live"), video("upcoming"), video("ok"), video("ok"), video("second")};
        auto candidates = feed;
        candidates[5].extra["isShort"] = true;
        candidates[6].live = true;
        candidates[7].extra["isUpcoming"] = true;
        auto options = fixedClock();
        options.blockedCreators = {"blocked-channel"};
        options.blockedTopics = {"Car Racing"};
        options.hiddenIds = {"hidden"};
        options.hideShorts = true;
        options.hideLive = true;
        auto following = video("followed");
        following.kind = Kind::Channel;
        const auto rows = rankRecommendations(candidates, {video("watched")}, {}, {following}, {"example"}, 2, options);
        QCOMPARE(ids(rows), QStringList({"ok", "second"}));
        QVERIFY(rankRecommendations(candidates, {}, {}, {}, {}, -1).isEmpty());
        QVERIFY(rankRecommendations(candidates, {}, {}, {}, {}, 0).isEmpty());
        QVERIFY(rankRecommendations({}, {}, {}, {}, {}, 1).isEmpty());
    }

    void filteredSingletonsStayHidden() {
        for (const auto *flag : {"hidden", "blocked", "filtered", "filterHide", "notInterested", "isUpcoming"}) {
            auto item = video("single");
            item.extra[flag] = true;
            QVERIFY2(rankRecommendations({item}, {}, {}, {}, {}, 1).isEmpty(), flag);
            QVERIFY2(rankRecommendations({video("single"), item}, {}, {}, {}, {}, 1).isEmpty(), flag);
        }
        const auto privateRow = video("restricted", {}, "[Private video]");
        QVERIFY(rankRecommendations({privateRow}, {}, {}, {}, {}, 1).isEmpty());
        auto channel = video("channel");
        channel.kind = Kind::Channel;
        QVERIFY(rankRecommendations({video(""), video("id", {}, "   "), channel}, {}, {}, {}, {}, 2).isEmpty());
    }

    void domainsAreIndependent() {
        const auto watched = played(video("same", "same-channel", "astronomy"));
        const auto track = song("same", "same-channel", "astronomy");
        const Items songs{song("other", "other-channel"), track};
        const auto original = rankRecommendations(songs, {}, {}, {}, {}, 3, fixedClock());
        const auto mixed = rankRecommendations({watched, songs[0], track}, {watched}, {watched}, {}, {}, 3, fixedClock());
        QCOMPARE(ids(original), ids(mixed));
        QCOMPARE(mixed.size(), 2);
        QCOMPARE(score(mixed[1]), score(original[1]));
        QCOMPARE(rankRecommendations({watched}, {track}, {}, {}, {}, 1).size(), 1);
        QCOMPARE(rankRecommendations({watched, track}, {}, {}, {}, {}, 2).size(), 2);
    }

    void explicitPhrasesAreBoundedAndLiteral() {
        auto tagged = video("tagged");
        tagged.extra["keywords"] = QJsonArray{"c++ development"};
        const Items feed{video("partial", {}, "cart"), video("unrelated"), video("art", {}, "Ａｒｔ   History"), tagged};
        auto options = fixedClock();
        options.subscriptionInterests = {"C++"};
        const auto rows = rankRecommendations(feed, {}, {}, {}, {"art", "Art History"}, 5, options);
        QCOMPARE(ids(rows), QStringList({"art", "tagged", "partial", "unrelated"}));
        QCOMPARE(rows.first().extra.value("recommendationReason").toString(), "Related to Art History");
        QCOMPARE(score(rows[0]) - score(rows[2]), 0.15);
        QCOMPARE(score(rows[1]) - score(rows[2]), 0.075);
        QVERIFY(!feed[2].extra.contains("recommendationScore"));
        auto acrossFields = song("one", "A", "Future");
        acrossFields.author = "Garage";
        const auto result = rankRecommendations({acrossFields, song("two", "B", "Future garage")},
                                                {}, {}, {}, {"future garage"}, 2, fixedClock());
        QCOMPARE(ids(result), QStringList({"two", "one"}));
        QCOMPARE(score(result[0]) - score(result[1]), 0.4);
    }

    void recencyAndEngagement() {
        auto oldVideo = video("old", "A");
        oldVideo.extra["published"] = (now - 3 * 365 * day) / 1000;
        auto fresh = video("new", "B");
        fresh.extra["publishedMs"] = now - hour;
        auto weak = video("weak", "C");
        weak.extra["viewCount"] = 100'000;
        weak.extra["likeCount"] = 100;
        weak.extra["published"] = (now - 2 * day) / 1000;
        auto unknownLikes = weak;
        unknownLikes.id = "unknown";
        unknownLikes.extra["likeCount"] = 0;
        const auto rows = rankRecommendations({oldVideo, fresh}, {}, {}, {}, {}, 2, fixedClock());
        QCOMPARE(ids(rows), QStringList({"new", "old"}));
        const auto engagement = rankRecommendations({weak, unknownLikes}, {}, {}, {}, {}, 2, fixedClock());
        QCOMPARE(ids(engagement), QStringList({"unknown", "weak"}));
    }

    void videoTopicsAndElapsedTime() {
        auto watch = played(video("history", "watch", "Orbital mechanics for beginners"));
        auto bounced = played(video("skip", "skip", "Painting"));
        bounced.extra["playedMs"] = 5'000;
        bounced.extra["skipped"] = true;
        const Items candidates{video("paint", "skip", "Painting"), video("space", "other", "Orbital mechanics explained")};
        const auto rows = rankRecommendations(candidates, {watch, bounced}, {}, {}, {}, 2, fixedClock());
        QCOMPARE(ids(rows), QStringList({"space", "paint"}));
        QCOMPARE(signal(rows.first()), "topic");
        const auto withoutBounce = rankRecommendations(candidates, {watch}, {}, {}, {}, 2, fixedClock());
        QCOMPARE(score(rows[1]), score(withoutBounce[1]));
    }

    void videoSpacing() {
        const Items candidates{video("one", "A"), video("two", "A"), video("three", "A"), video("four", "B")};
        const auto rows = rankRecommendations(candidates, {}, {}, {}, {}, 4, fixedClock());
        QCOMPARE(rows.size(), 4);
        QCOMPARE(rows[0].authorId, "A");
        QCOMPARE(rows[1].authorId, "B");
        QCOMPARE(ids(rankRecommendations(candidates, {}, {}, {}, {}, 2, fixedClock())), ids(rows.mid(0, 2)));
    }

    void disabledLearning() {
        auto options = fixedClock();
        options.learningEnabled = false;
        options.impressions = {{"a", now}};
        options.dislikedArtists = {{"A", now}};
        const Items feed{song("a", "A"), song("b", "B")};
        const auto rows = rankRecommendations(feed, {played(feed[1])}, {feed[1]}, {}, {}, 2, options);
        QCOMPARE(ids(rows), QStringList({"a", "b"}));
        QCOMPARE(score(rows[0]), score(rows[1]));
        const auto explicitOnly = rankRecommendations(feed, {}, {}, {}, {"b"}, 2, options);
        QCOMPARE(ids(explicitOnly), QStringList({"b", "a"}));
    }

    void resetPausesAndIgnoredSongsDoNotHideCandidates() {
        const Items tracks{song("other", "A"), song("match", "B")};
        auto item = played(tracks.last(), minute);
        auto options = fixedClock();
        const auto rank = [&] {
            return rankRecommendations(tracks, {item}, {}, {}, {}, 2, options);
        };
        QCOMPARE(rank().first().id, "match");
        options.ignoredSongs.insert(item.id);
        QCOMPARE(ids(rank()), QStringList({"other", "match"}));
        options.ignoredSongs.clear();
        options.learnedAfterMs = now - minute;
        QCOMPARE(ids(rank()), QStringList({"other", "match"}));
        options.learnedAfterMs = -1;
        options.pausedLearning.insert(now - 2 * minute, now);
        QCOMPARE(ids(rank()), QStringList({"other", "match"}));
        item.extra["musicPlays"] = QJsonArray{QJsonObject{
            {"timeMs", now - 3 * minute}, {"durationMs", 100'000}, {"playedMs", 90'000},
            {"playlistId", "local:exercise"}}};
        QCOMPARE(rank().first().id, "match");
        options.excludedPlaylists.insert(preferences::playlistKey("local:exercise"));
        QCOMPARE(ids(rank()), QStringList({"other", "match"}));
        options.pausedLearning.clear();
        QCOMPARE(rank().first().id, "match");
        item.extra["playlistId"] = "local:exercise";
        QCOMPARE(ids(rank()), QStringList({"other", "match"}));
    }

    void starterArtistsUseExactIdentitiesOrFoldedNames() {
        auto similar = song("similar", "channel1");
        similar.author = "Café live";
        auto match = song("match", "channel2");
        match.author = "Cafe";
        auto options = fixedClock();
        options.starterArtists = {StarterArtist{"Café", {}}};
        const auto rank = [&] {
            return rankRecommendations({similar, match}, {}, {}, {}, {}, 2, options);
        };
        QCOMPARE(rank().first().id, "match");
        options.starterArtists = {StarterArtist{"Cafe", "channel3"}};
        QCOMPARE(rank().first().id, "similar");
        match.extra["artistCredits"] = QJsonArray{QJsonObject{{"id", "channel3"}, {"name", "Cafe"}}};
        QCOMPARE(rank().first().id, "match");
        options.hiddenIds.insert("match");
        QCOMPARE(ids(rank()), QStringList({"similar"}));
    }

    void filtersOnlyKeepOriginalOrderWithoutPersonalSignals() {
        auto options = fixedClock();
        options.hideLive = true;
        options.hideShorts = true;
        options.hiddenIds = {"hidden"};
        options.blockedCreators = {"blocked"};
        options.blockedTopics = {"code"};
        options.impressions = {{"first", now}};
        options.impressionCounts = {{"first", 4}};
        options.dislikedArtists = {{"artist", now}};
        options.subscriptionInterests = {"last"};
        auto first = video("first", "subscribed");
        first.extra = {{"isSubscribed", true}, {"recommendationReason", "Prior topic"},
                       {"recommendationScore", 0.9}, {"recommendationSignal", "topic"}};
        auto shortVideo = video("short");
        shortVideo.extra["isShort"] = true;
        auto live = video("live");
        live.live = true;
        const Items feed{first, video("duplicate"), song("song", "artist"), live,
                         video("hidden"), video("duplicate", {}, "Coding exercises"), shortVideo,
                         song("blockedSong", "blocked"), first, video("last")};
        for (const bool learning : {false, true}) {
            options.learningEnabled = learning;
            const auto visible = filterRecommendations(feed, options);
            QCOMPARE(ids(visible), QStringList({"first", "song", "last"}));
            QCOMPARE(visible.first().extra, QJsonObject({{"isSubscribed", true}}));
            QVERIFY(visible[1].extra.isEmpty());
            QVERIFY(visible[2].extra.isEmpty());
        }
        QVERIFY(first.extra.contains("recommendationReason"));
        QVERIFY(filterRecommendations({}, options).isEmpty());
    }

    void seenGateAndScarcity() {
        auto options = fixedClock();
        options.impressions = {{"often", now - 58 * hour}, {"once", now - hour}, {"old", now - 61 * hour}};
        options.impressionCounts = {{"often", 2}, {"old", 2}};
        Items feed{video("once"), video("often"), video("old")};
        QCOMPARE(ids(rankRecommendations(feed, {}, {}, {}, {}, 4, options)), QStringList({"old", "once"}));
        for (int index = 0; index < 24; ++index)
            feed.append(video(QString::number(index)));
        const auto full = rankRecommendations(feed, {}, {}, {}, {}, 30, options);
        QVERIFY(!ids(full).contains("once"));
        QVERIFY(!ids(full).contains("often"));
        QCOMPARE(full.size(), 25);
    }

    void countedListenMatchesFlow() {
        auto track = song("track", "artist");
        track.extra["genre"] = "Jazz";
        const auto rows = rankRecommendations({track}, {played(track)}, {}, {}, {}, 1, fixedClock());
        QCOMPARE(rows.size(), 1);
        const double affinity = ((0.35 * 0.15) * 0.85 + 0.7 * 0.15) * 0.85 + 0.15;
        const double activation = std::log(1.0 / std::sqrt(0.05));
        const double expected = 0.35 * affinity + 0.20 * activation / (1.0 + activation)
            + 0.20 * 0.35 + 0.15 * 0.15 + 0.12 / 9.0;
        QCOMPARE(score(rows.first()), expected);
        QCOMPARE(signal(rows.first()), "repeat");
        auto autoplay = played(track);
        autoplay.extra["source"] = "autoplay";
        const auto automatic = rankRecommendations({track}, {autoplay}, {}, {}, {}, 1, fixedClock());
        QVERIFY(score(automatic.first()) < score(rows.first()));
    }

    void musicFollowsAreTemporary() {
        const auto unknown = song("unknown", "other");
        auto credited = song("artist", "publisher");
        credited.extra["artistKey"] = "artist:official";
        credited.extra["artist"] = "Artist";
        credited.extra["creditedArtist"] = true;
        auto artist = video("official");
        artist.kind = Kind::Artist;
        const Items candidates{unknown, credited};
        auto options = fixedClock();
        const auto followed = rankRecommendations(candidates, {}, {}, {artist}, {}, 2, options);
        QCOMPARE(ids(followed), QStringList({"artist", "unknown"}));
        QCOMPARE(signal(followed.first()), "subscription");
        const auto reset = rankRecommendations(candidates, {}, {}, {}, {}, 2, options);
        QCOMPARE(ids(reset), QStringList({"unknown", "artist"}));
        options.blockedCreators = {"official"};
        QCOMPARE(ids(rankRecommendations(candidates, {}, {}, {artist}, {}, 2, options)), QStringList({"unknown"}));
        options.blockedCreators = {"publisher"};
        QCOMPARE(ids(rankRecommendations(candidates, {}, {}, {artist}, {}, 2, options)), QStringList({"unknown"}));
    }

    void radioAndDiscovery() {
        auto options = fixedClock();
        options.musicSurface = MusicSurface::Radio;
        const Items tracks{song("A1", "A"), song("A2", "A"), song("B1", "B"), song("B2", "B")};
        QCOMPARE(ids(rankRecommendations(tracks, {}, {}, {}, {}, 4, options)), QStringList({"A1", "B1", "A2", "B2"}));
        options.musicSurface = MusicSurface::Discover;
        const auto familiar = played(tracks[0]);
        const auto rows = rankRecommendations(tracks, {familiar}, {}, {}, {}, 4, options);
        QCOMPARE(rows.first().authorId, "B");
        options.musicSurface = MusicSurface::QuickPicks;
        QCOMPARE(rankRecommendations(tracks, {familiar}, {}, {}, {}, 4, options).first().authorId, "A");
    }

    void discoveryAndCooldown() {
        auto options = fixedClock();
        options.dislikedArtists = {{"D", now - 2 * day}};
        options.impressions = {{"seen", now - 3 * hour}};
        options.currentIds = {"current"};
        const Items tracks{song("disliked", "D"), song("current", "C"), song("seen", "B"), song("fresh", "A")};
        const auto rows = rankRecommendations(tracks, {}, {}, {}, {"disliked"}, 6, options);
        QCOMPARE(ids(rows), QStringList({"fresh", "seen", "current", "disliked"}));
        QCOMPARE(signal(rows.last()), "feedback");
        options.dislikedArtists["D"] = now - 14 * day;
        QCOMPARE(rankRecommendations(tracks, {}, {}, {}, {"disliked"}, 1, options).first().id, "disliked");
    }

    void normalizedTopicsAndNativeDictionaries() {
        Words words("en");
        QCOMPARE(words.parse("ᴄᴏᴅɪɴɢ").words, QStringList({"code"}));
        QCOMPARE(words.parse("ＡＲＴＩＳＴＳ").words, words.parse("artists").words);
        QCOMPARE(words.parse("lo-fi hip-hop").words, words.parse("lofi hip hop").words);
        QCOMPARE(words.parse("音樂").words, words.parse("音乐").words);
        QCOMPARE(words.parse("電腦").words, words.parse("电脑").words);
        QVERIFY(words.parse("中文歌曲推荐").words.size() >= 2);
        QCOMPARE(words.parse("C++ and C#").words, QStringList({"c++", "c#"}));
        const Items feed{video("other"), video("related", {}, "Coding exercises")};
        auto options = fixedClock();
        options.videoLanguage = "en";
        const auto rows = rankRecommendations(feed, {}, {}, {}, {"code"}, 2, options);
        QCOMPARE(rows.first().id, "related");
        QCOMPARE(signal(rows.first()), "interest");
    }

    void learnedTopicSuppression() {
        const Items feed{video("other"), video("matched", {}, "Coding exercises")};
        auto options = fixedClock();
        options.blockedTopics = {"code"};
        QCOMPARE(ids(rankRecommendations(feed, {}, {}, {}, {"coding"}, 2, options)), QStringList({"other"}));
        const Items duplicates{video("matched", {}, "Travel"), feed[1], feed[0]};
        QCOMPARE(ids(rankRecommendations(duplicates, {}, {}, {}, {}, 3, options)), QStringList({"other"}));
        const auto event = played(video("prior", "A", "Coding exercises"));
        const Items candidates{video("first", "B"), video("second", "A")};
        const auto neutral = rankRecommendations(candidates, {event}, {}, {}, {}, 2, options);
        QCOMPARE(score(neutral[0]), score(neutral[1]));
    }

    void favoriteAndDiscoveryBalance() {
        auto options = fixedClock();
        options.musicVariety = MusicVariety::Familiar;
        const Items tracks{song("A", "A"), song("B", "B"), song("C", "C"), song("D", "D")};
        const auto familiar = rankRecommendations(tracks, {}, {tracks[2], tracks[3]}, {}, {}, 4, options);
        QCOMPARE(ids(familiar).mid(0, 2), QStringList({"C", "D"}));
        options.musicVariety = MusicVariety::Discovery;
        const auto novel = rankRecommendations(tracks, {}, {tracks[2], tracks[3]}, {}, {}, 4, options);
        QCOMPARE(ids(novel).mid(0, 2), QStringList({"A", "B"}));
        QVERIFY(score(familiar.first()) > score(novel.first()));
    }

    void actionLifetimes() {
        auto options = fixedClock();
        const Items tracks{song("one", "A"), song("two", "B", "night sky")};
        options.musicActions = {{MusicAction::Type::Search, now - 2 * minute, {}, {}, "Night sky"},
                                {MusicAction::Type::Search, now - minute, {}, {}, "night sky"}};
        const auto recent = rankRecommendations(tracks, {}, {}, {}, {}, 2, options);
        QCOMPARE(recent.first().id, "two");
        QCOMPARE(signal(recent.first()), "search");
        QVERIFY(!recent.first().extra.value("recommendationReason").toString().contains("night sky"));
        options.musicActions.last().timeMs = now - minute - 1;
        QCOMPARE(rankRecommendations(tracks, {}, {}, {}, {}, 2, options).first().id, "one");
        options.musicActions = {{MusicAction::Type::Save, now - 90 * day, "two", "B", {}}};
        QCOMPARE(rankRecommendations(tracks, {}, {}, {}, {}, 2, options).first().id, "one");
        options.musicActions = {{MusicAction::Type::PlaylistAdd, now, "other", "B", {}}};
        const auto added = rankRecommendations(tracks, {}, {}, {}, {}, 2, options);
        QCOMPARE(added.first().id, "two");
        QCOMPARE(signal(added.first()), "playlistArtist");
        options.learningEnabled = false;
        QCOMPARE(rankRecommendations(tracks, {}, {}, {}, {}, 2, options).first().id, "one");
    }

    void occurrenceIdentityAndSkips() {
        const auto item = song("A1", "A");
        auto occurrence = played(item);
        occurrence.extra["eventId"] = "unique";
        const auto once = rankRecommendations({item}, {occurrence}, {}, {}, {}, 1, fixedClock());
        const auto twice = rankRecommendations({item}, {occurrence, occurrence}, {}, {}, {}, 1, fixedClock());
        QCOMPARE(score(once.first()), score(twice.first()));
        auto skip = played(item, hour, 5'000);
        skip.extra["skipped"] = true;
        auto earlier = skip;
        earlier.extra["watchedAt"] = now - 2 * hour;
        const Items tracks{item, song("B1", "B")};
        const auto negative = rankRecommendations(tracks, {skip, earlier}, {}, {}, {}, 2, fixedClock());
        QCOMPARE(negative.last().id, "A1");
        QCOMPARE(signal(negative.last()), "skip");
        skip.extra["source"] = "autoplay";
        const auto automatic = rankRecommendations(tracks, {skip, earlier}, {}, {}, {}, 2, fixedClock());
        QCOMPARE(automatic.first().id, "A1");
    }

    void zeroElapsedNeverTeachesMusic() {
        auto incomplete = played(song("first", "artist"), 0, 0);
        incomplete.durationMs = 0;
        const Items tracks{song("A", "other"), song("B", "artist")};
        const auto rows = rankRecommendations(tracks, {incomplete}, {}, {}, {}, 2, fixedClock());
        QCOMPARE(ids(rows), QStringList({"A", "B"}));
        QCOMPARE(score(rows[0]), score(rows[1]));
    }

    void coWatchNeedsTwoSources() {
        auto first = played(video("source1", "A"));
        first.extra["relatedChannels"] = QJsonArray{"C", "C"};
        auto second = first;
        second.id = "source2";
        const Items candidates{video("B", "B"), video("C", "C")};
        const auto once = rankRecommendations(candidates, {first}, {}, {}, {}, 2, fixedClock());
        QCOMPARE(score(once[0]), score(once[1]));
        const auto confirmed = rankRecommendations(candidates, {first, second}, {}, {}, {}, 2, fixedClock());
        QCOMPARE(confirmed.first().id, "C");
        QCOMPARE(score(confirmed[0]) - score(confirmed[1]), 0.04 * 0.85);
    }

    void denseMusicShelf() {
        Items rows;
        for (int i = 0; i < 5000; ++i)
            rows.append(song(QString::number(i), "same"));
        rows.append(song("break", "other"));
        auto options = fixedClock();
        options.musicSurface = MusicSurface::Radio;
        const auto result = rankRecommendations(rows, {}, {}, {}, {}, 30, options);
        QCOMPARE(result.size(), 30);
        QCOMPARE(result[0].id, "0");
        QCOMPARE(result[1].id, "break");
        QCOMPARE(result[2].id, "1");
        QCOMPARE(result[29].id, "28");
    }

    void privacyAndExplicitSuppression() {
        auto options = fixedClock();
        options.learningEnabled = false;
        const auto watch = played(video("seen", "A"));
        QCOMPARE(ids(rankRecommendations({watch}, {watch}, {}, {}, {}, 1, options)), QStringList({"seen"}));
        options.learningEnabled = true;
        options.blockedTopics = {"blocked"};
        const auto fromBlocked = played(song("prior", "A", "Blocked theme"));
        auto artist = video("A");
        artist.kind = Kind::Artist;
        artist.extra["filtered"] = true;
        const Items tracks{song("first", "B"), song("second", "A")};
        const auto neutral = rankRecommendations(tracks, {fromBlocked}, {}, {artist}, {}, 2, options);
        QCOMPARE(ids(neutral), QStringList({"first", "second"}));
        QCOMPARE(score(neutral[0]), score(neutral[1]));
        for (int i = 0; i < 999; ++i)
            options.blockedTopics.append(QString(480, QChar('v')) + QString::number(i));
        const auto hidden = song("hidden", "C", options.blockedTopics.last());
        QVERIFY(rankRecommendations({hidden}, {}, {}, {}, {}, 1, options).isEmpty());
    }

    void varietyPreservesRadioSpacing() {
        const Items tracks{song("A1", "A"), song("A2", "A"), song("B1", "B"), song("B2", "B")};
        auto options = fixedClock();
        options.musicSurface = MusicSurface::Radio;
        options.musicVariety = MusicVariety::Familiar;
        const auto rows = rankRecommendations(tracks, {}, {tracks[0], tracks[1]}, {}, {}, 4, options);
        QCOMPARE(ids(rows), QStringList({"A1", "B1", "A2", "B2"}));
    }

    void favoriteIsSeparateFromListen() {
        auto playedItem = played(song("A1", "A"));
        playedItem.extra["eventId"] = "play";
        const auto otherSong = song("A2", "A");
        const auto listened = rankRecommendations({otherSong}, {playedItem}, {}, {}, {}, 1, fixedClock());
        const auto liked = rankRecommendations({otherSong}, {playedItem}, {playedItem}, {}, {}, 1, fixedClock());
        QVERIFY(score(liked.first()) > score(listened.first()));
    }

    void recentsFromStoredPlayRing() {
        auto options = fixedClock();
        options.nowMs += 35 * minute;
        auto track = song("track", "A");
        track.extra["watchedAt"] = options.nowMs - minute;
        track.extra["playlistId"] = "local:previous";
        track.extra["playlistTitle"] = "Old playlist";
        track.extra["playedMs"] = 0;
        track.extra["musicPlays"] = QJsonArray{
            QJsonObject{{"timeMs", options.nowMs - 7 * day}, {"durationMs", 100'000}, {"playedMs", 85'000}},
            QJsonObject{{"timeMs", options.nowMs - 5 * minute}, {"durationMs", 100'000}, {"playedMs", 55'000}}};
        const auto shelves = musicShelves({track}, {}, options);
        QCOMPARE(ids(shelves.onRepeat), QStringList({"track"}));
        QCOMPARE(ids(shelves.timeOfDay), QStringList({"track"}));
        QVERIFY(shelves.rediscover.isEmpty());
        QVERIFY(shelves.dailyMixes.isEmpty());
        QVERIFY(!shelves.onRepeat.first().extra.contains("musicPlays"));
        QVERIFY(!shelves.onRepeat.first().extra.contains("watchedAt"));
        QVERIFY(!shelves.onRepeat.first().extra.contains("playlistId"));
        QVERIFY(!shelves.onRepeat.first().extra.contains("playlistTitle"));
        QVERIFY(!shelves.timeOfDay.first().extra.contains("playlistId"));
        QVERIFY(track.extra.contains("musicPlays"));
        const auto ranked = rankRecommendations({track}, {track}, {}, {}, {}, 1, options);
        QCOMPARE(signal(ranked.first()), "repeat");
        options.learningEnabled = false;
        QVERIFY(musicShelves({track}, {track}, options).onRepeat.isEmpty());
        const auto neutral = rankRecommendations({track}, {track}, {}, {}, {}, 1, options);
        QCOMPARE(signal(neutral.first()), "discovery");
    }

    void privateRingPlaysNeverPromoteAPublicTrack() {
        auto track = played(song("track", "A"), minute, 0);
        track.isPublic = true;
        track.extra["musicPlays"] = QJsonArray{
            QJsonObject{{"timeMs", now - 7 * day}, {"durationMs", 100'000}, {"playedMs", 85'000},
                        {"authenticated", true}},
            QJsonObject{{"timeMs", now - 5 * minute}, {"durationMs", 100'000}, {"playedMs", 55'000},
                        {"isListed", false}}};
        const auto shelves = musicShelves({track}, {}, fixedClock());
        QVERIFY(shelves.onRepeat.isEmpty());
        auto plain = track;
        plain.extra.remove("musicPlays");
        const auto ranked = rankRecommendations({plain}, {track}, {}, {}, {}, 1, fixedClock());
        const auto baseline = rankRecommendations({plain}, {plain}, {}, {}, {}, 1, fixedClock());
        QCOMPARE(score(ranked.first()), score(baseline.first()));
    }

    void invalidRingRowsDoNotCount() {
        auto empty = played(song("A", "artist"), minute, 0);
        const QJsonObject valid{{"timeMs", now - 5 * minute}, {"durationMs", 100'000}, {"playedMs", 75'000}};
        empty.extra["musicPlays"] = QJsonArray{
            QJsonObject{{"timeMs", now}, {"durationMs", 100'000}, {"playedMs", 90'000}},
            QJsonObject{{"timeMs", now - hour}, {"durationMs", 0}, {"playedMs", 90'000}},
            QJsonObject{{"timeMs", now - 3 * minute}, {"durationMs", 100'000}, {"playedMs", 1}},
            QJsonObject{{"timeMs", now + 1}, {"durationMs", 100'000}, {"playedMs", 100'000}}};
        QVERIFY(musicShelves({empty}, {}, fixedClock()).onRepeat.isEmpty());
        empty.extra["musicPlays"] = QJsonArray{valid, valid};
        const auto once = musicShelves({empty}, {}, fixedClock());
        QCOMPARE(once.onRepeat.size(), 1);
        QVERIFY(once.timeOfDay.isEmpty());
    }

    void rediscoverHasOneSongPerStaleArtist() {
        const auto options = fixedClock();
        const Items history{
            played(song("new", "recent"), 20 * day), played(song("new", "recent"), 21 * day),
            played(song("new", "recent"), 22 * day), played(song("other", "quiet"), 23 * day),
            played(song("best", "quiet"), 24 * day), played(song("best", "quiet"), 25 * day),
            played(song("rare", "rare"), 26 * day), played(song("rare", "rare"), 27 * day)};
        const auto shelves = musicShelves(history, {}, options);
        QCOMPARE(ids(shelves.rediscover), QStringList({"best"}));
        QVERIFY(shelves.onRepeat.isEmpty());
    }

    void dailyMixRequiresRealCoListening() {
        auto a = played(song("one", "A"), 7 * minute);
        a.author = "Pianist";
        a.extra["playlistId"] = "local:previous";
        a.extra["playlistTitle"] = "Earlier playlist";
        auto b = played(song("two", "B"), minute);
        b.author = "Drummer";
        const auto options = fixedClock();
        const auto shelves = musicShelves({b, a}, {}, options);
        QCOMPARE(shelves.dailyMixes.size(), 1);
        QCOMPARE(shelves.dailyMixes.first().artists, QStringList({"Pianist", "Drummer"}));
        QCOMPARE(ids(shelves.dailyMixes.first().tracks), QStringList({"one", "two"}));
        const auto &mixed = shelves.dailyMixes.first().tracks.first();
        QVERIFY(!mixed.extra.contains("playlistId"));
        QVERIFY(!mixed.extra.contains("playlistTitle"));
        auto automatic = b;
        automatic.extra["source"] = "autoplay";
        QVERIFY(musicShelves({automatic, a}, {}, options).dailyMixes.isEmpty());
        QVERIFY(musicShelves({b, played(a, 31 * minute)}, {}, options).dailyMixes.isEmpty());
        QVERIFY(musicShelves({}, {a, b}, options).dailyMixes.isEmpty());
    }

    void shelvesRespectFeedback() {
        const auto a = played(song("a", "A"), 5 * minute);
        const auto b = played(song("b", "B"), 4 * minute);
        auto options = fixedClock();
        options.dislikedArtists = {{"B", now}};
        const auto shelves = musicShelves({b, a}, {}, options);
        QCOMPARE(ids(shelves.onRepeat), QStringList({"a"}));
        QVERIFY(shelves.dailyMixes.isEmpty());
        options.blockedCreators.insert("A");
        QVERIFY(musicShelves({a, b}, {}, options).onRepeat.isEmpty());
        options.dislikedArtists.clear();
        options.hiddenIds.insert("b");
        QVERIFY(musicShelves({a, b}, {}, options).onRepeat.isEmpty());
    }

    void topicDiscoveryUsesPositiveEvidence() {
        auto options = fixedClock();
        options.videoLanguage = "en";
        const auto topic = publicVideo("one", "A", "Astronomy");
        const auto related = publicVideo("two", "B", "Astronomy");
        const Items history{played(topic, hour, 35'000), played(related, 2 * hour, 35'000)};
        QVERIFY(videoDiscoveryQueries({history[0]}, {}, {}, {}, options).isEmpty());
        QCOMPARE(videoDiscoveryQueries(history, {}, {}, {}, options), QStringList({"astronomy"}));
        QCOMPARE(videoDiscoveryQueries({}, {topic}, {}, {}, options), QStringList({"astronomy"}));
        options.blockedCreators = {"A"};
        QVERIFY(videoDiscoveryQueries(history, {}, {}, {}, options).isEmpty());
        options.blockedCreators.clear();
        options.blockedTopics = {"Astronomy"};
        QVERIFY(videoDiscoveryQueries(history, {}, {}, {"Astronomy"}, options).isEmpty());
        options.learningEnabled = false;
        QVERIFY(videoDiscoveryQueries(history, {}, {}, {"Nature"}, options).isEmpty());
    }

    void localFilesNeverBecomeRemoteSuggestions() {
        auto local = publicVideo("one", "A", "Family holiday");
        local.kind = Kind::LocalVideo;
        auto fileUrl = publicVideo("two", "B", "Private footage");
        fileUrl.url = QUrl::fromLocalFile("/example/footage.mp4");
        auto path = publicVideo("three", "C", "/example/private.mp4");
        auto privateVideo = video("four", "D", "Friends and family");
        auto unlisted = publicVideo("five", "E", "Conference project");
        unlisted.extra["isListed"] = false;
        auto contact = publicVideo("six", "F", "name＠example.org");
        auto restricted = publicVideo("seven", "G", "Astronomy");
        restricted.extra["authenticated"] = true;
        QVERIFY(videoDiscoveryQueries({}, {restricted}, {}, {}, fixedClock()).isEmpty());
        const Items events{played(local), played(fileUrl), played(path), played(privateVideo), played(unlisted), played(contact)};
        const auto queries = videoDiscoveryQueries(events, {}, {}, {"user＠site.org", "file:///folder/file"}, fixedClock());
        QVERIFY(queries.isEmpty());
        QCOMPARE(videoDiscoveryQueries({}, {}, {}, {"AC/DC"}, fixedClock()), QStringList({"AC/DC"}));
    }

    void onlyPublicSubscriptionsCanSeedRemoteTopics() {
        auto channel = video("UC" + QString(22, 'A'), {}, "Astronomy");
        channel.kind = Kind::Channel;
        auto options = fixedClock();
        options.videoLanguage = "en";
        QVERIFY(videoDiscoveryQueries({}, {}, {channel}, {}, options).isEmpty());
        channel.isPublic = true;
        QCOMPARE(videoDiscoveryQueries({}, {}, {channel}, {}, options), QStringList{"astronomy"});
        channel.extra["authenticated"] = true;
        QVERIFY(videoDiscoveryQueries({}, {}, {channel}, {}, options).isEmpty());
        channel.extra = {{"isListed", false}};
        QVERIFY(videoDiscoveryQueries({}, {}, {channel}, {}, options).isEmpty());
    }

    void subscriptionSourcesUseIdsAndRespectAllSuppressionRules() {
        auto options = fixedClock();
        auto channel = publicVideo("UC" + QString(22, 'X'), {}, "Night sky");
        channel.kind = Kind::Channel;
        auto renamed = channel;
        renamed.title = "Stargazing";
        QCOMPARE(ids(eligibleVideoSubscriptions({channel, renamed}, options)), QStringList{channel.id});
        auto unknown = channel;
        unknown.title.clear();
        QCOMPARE(ids(eligibleVideoSubscriptions({unknown}, options)), QStringList{channel.id});
        unknown.id = "not-a-channel";
        QVERIFY(eligibleVideoSubscriptions({unknown}, options).isEmpty());
        for (const auto key : {"hidden", "blocked", "notInterested", "filtered", "filterHide",
                               "isUpcoming", "authenticated", "isUnlisted", "private", "openedFile"}) {
            auto restricted = channel;
            restricted.extra[key] = true;
            QVERIFY(eligibleVideoSubscriptions({restricted}, options).isEmpty());
        }
        options.blockedCreators.insert(channel.id);
        QVERIFY(eligibleVideoSubscriptions({renamed}, options).isEmpty());
        options.blockedCreators.clear();
        options.hiddenIds.insert(channel.id);
        QVERIFY(eligibleVideoSubscriptions({renamed}, options).isEmpty());
        options.hiddenIds.clear();
        options.blockedTopics = {"night"};
        QVERIFY(eligibleVideoSubscriptions({channel}, options).isEmpty());
        options.blockedTopics.clear();
        options.learningEnabled = false;
        QVERIFY(eligibleVideoSubscriptions({channel}, options).isEmpty());
    }

    void querySourcesRotateAndStayBounded() {
        auto options = fixedClock();
        options.subscriptionInterests = {"Ceramics"};
        const QStringList chosen{"Algebra", "Geometry", "astronomy", "nature", "graphics", "engines", "watercolor"};
        const auto learned = played(publicVideo("id", "A", "Landscapes"));
        const auto first = videoDiscoveryQueries({learned}, {}, {}, chosen, options);
        QCOMPARE(first.size(), 6);
        QCOMPARE(first[1], "Ceramics");
        QCOMPARE(first[2], "landscapes");
        options.nowMs += hour;
        const auto next = videoDiscoveryQueries({learned}, {}, {}, chosen, options);
        QVERIFY(first[0] != next[0]);
        const auto safe = videoDiscoveryQueries({played(video("private", "A", "user@example.org"))}, {}, {},
                                                 {"https://example.test", "person@example.org"}, options);
        QCOMPARE(safe, QStringList({"Ceramics"}));
    }
};

QTEST_GUILESS_MAIN(RankingTest)
#include "rank_test.moc"
