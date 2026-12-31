// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Videre contributors

#include "core/discovery.h"
#include "recommendations/profile_signals.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QTemporaryDir>
#include <QTest>

using namespace videre;

namespace {

constexpr qint64 minute = 60'000;
constexpr qint64 day = 24 * 60 * minute;
constexpr qint64 now = 1'800'000'000'000;

MediaItem track(const QString &id, Kind kind = Kind::Song) {
    MediaItem item;
    item.id = id;
    item.kind = kind;
    item.title = id;
    item.authorId = "artist-" + id;
    item.isPublic = true;
    item.durationMs = 100'000;
    return item;
}

MediaItem search(Store &store, const QString &term, qint64 time) {
    MediaItem item;
    item.title = term;
    item.id = "music:" + term;
    item.extra["music"] = true;
    recordMusicSearch(store, item, time);
    store.save("searchHistory", item);
    return item;
}

RecommendationOptions optionsFor(const Store &store, bool music, qint64 time = now) {
    auto options = profileOptions(store, music);
    options.nowMs = time;
    loadProfileSignals(store, music, options);
    return options;
}

}

class ProfileSignalsTest : public QObject {
    Q_OBJECT
private slots:
    void visibleRowsHaveSeparateCooldowns() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto song = track("same");
        const auto video = track("same", Kind::Video);
        auto unlisted = track("unlisted");
        unlisted.extra["isListed"] = false;
        auto local = track("local");
        local.url = QUrl::fromLocalFile("/example/audio.flac");
        auto privateSong = track("private");
        privateSong.isPublic = false;
        recordRecommendationImpressions(store, true, {song, song, unlisted, local, privateSong, video}, now);
        recordRecommendationImpressions(store, false, {video, song, track("local", Kind::LocalVideo)}, now);
        recordRecommendationImpressions(store, true, {song}, now + 29 * minute);
        auto music = optionsFor(store, true, now + 29 * minute);
        QCOMPARE(music.impressions.size(), 1);
        QCOMPARE(music.impressions.value("same"), now);
        QCOMPARE(music.impressionCounts.value("same"), 1);
        recordRecommendationImpressions(store, true, {song}, now + 30 * minute);
        music = optionsFor(store, true, now + 30 * minute);
        QCOMPARE(music.impressionCounts.value("same"), 2);
        const auto watch = optionsFor(store, false, now + 30 * minute);
        QCOMPARE(watch.impressions.size(), 1);
        QCOMPARE(watch.impressionCounts.value("same"), 1);
        QVERIFY(optionsFor(store, true, now + 2 * day + 30 * minute).impressions.isEmpty());
        QCOMPARE(optionsFor(store, false, now + 2 * day).impressions.size(), 1);
        QVERIFY(optionsFor(store, false, now + 14 * day).impressions.isEmpty());
    }

    void ignoredAndPausedMusicImpressionsStayOutOfTheLedger() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto hidden = track("track123456");
        const auto saved = track("album123456");
        const auto video = track(hidden.id, Kind::Video);
        recordRecommendationImpressions(store, true, {hidden, saved}, now);
        recordRecommendationImpressions(store, false, {video}, now);
        QCOMPARE(optionsFor(store, true).impressions.size(), 2);
        QVERIFY(setMusicIgnored(store, hidden, true));
        recordRecommendationImpressions(store, true, {hidden, saved}, now + 31 * minute);
        auto views = store.setting(profile_signals::musicViews.name).toMap();
        QVERIFY(!views.contains(hidden.id));
        QVERIFY(views.contains(saved.id));
        QVERIFY(setMusicIgnored(store, hidden, false));
        QCOMPARE(optionsFor(store, true, now + 31 * minute).impressions.size(), 1);
        store.setSetting("musicHistoryRecordingPaused", true);
        recordRecommendationImpressions(store, true, {hidden, saved}, now + 62 * minute);
        QCOMPARE(store.setting(profile_signals::musicViews.name).toMap(), views);
        QVERIFY(optionsFor(store, true, now + 62 * minute).impressions.isEmpty());
        QCOMPARE(optionsFor(store, false, now + 62 * minute).impressions.value(video.id), now);
        store.setSetting("musicHistoryRecordingPaused", false);
        const auto resumed = optionsFor(store, true, now + 62 * minute);
        QCOMPARE(resumed.impressions.size(), 1);
        QCOMPARE(resumed.impressionCounts.value(saved.id), 2);
    }

    void excludedSourcesAndPlaylistDestinationsDoNotAddSignals() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        MediaItem list;
        list.id = "playlist:Evening";
        list.kind = Kind::Playlist;
        list.extra["portablePlaylistId"] = "local:imported";
        store.save("playlists", list);
        store.setSetting(preferences::excluded, QStringList{
            preferences::playlistKey("local:imported"), preferences::playlistKey("PLhidden")});
        auto song = track("recording");
        recordMusicPlaylistAdd(store, song, list.id, now);
        song.extra["playlistId"] = "PLhidden";
        recordMusicPlaylistAdd(store, song, "playlist:Public", now);
        recordMusicSave(store, song, false, now);
        QVERIFY(optionsFor(store, true).musicActions.isEmpty());
        song.extra.remove("playlistId");
        recordMusicPlaylistAdd(store, song, "playlist:Public", now);
        QCOMPARE(optionsFor(store, true).musicActions.size(), 1);
        QCOMPARE(optionsFor(store, true).musicActions.first().type, MusicAction::Type::PlaylistAdd);
    }

    void importedTimelineGatesOlderSearchAndExposureEvidence() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto earlier = track("earlier");
        const auto paused = track("paused");
        const auto recent = track("recent");
        recordRecommendationImpressions(store, true, {earlier}, now - 4 * minute);
        recordRecommendationImpressions(store, true, {paused}, now - 2 * minute);
        recordRecommendationImpressions(store, true, {recent}, now);
        for (const int minutes : {4, 2, 0})
            search(store, "Night sky", now - minutes * minute);
        store.setSetting(preferences::timelineKey(true),
                         QVariantMap{{"reset", now - 4 * minute},
                                     {"ranges", QVariantList{QVariant{QVariantList{now - 3 * minute, now}}}}});
        const auto options = optionsFor(store, true);
        QCOMPARE(options.musicActions.size(), 1);
        QCOMPARE(options.musicActions.first().timeMs, now);
        QCOMPARE(options.impressions.size(), 1);
        QCOMPARE(options.impressions.value(recent.id), now);
    }

    void discoveryUsesTheLatestRowsOfEachDomain() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        const auto time = QDateTime::currentMSecsSinceEpoch() - minute;
        auto heard = track("older-music");
        heard.extra["watchedAt"] = time;
        heard.extra["playedMs"] = 90'000;
        auto watched = track("older-watch", Kind::Video);
        watched.title = "Astronomy physics";
        watched.extra = heard.extra;
        Items songs, videos;
        for (int i = 0; i < 500; ++i) {
            songs.append(track("song" + QString::number(i)));
            videos.append(track("video" + QString::number(i), Kind::Video));
        }
        store.replace("history", songs + Items{watched});
        auto other = track("unseen", Kind::Video);
        const auto ranked = app.recommend({watched, other});
        QCOMPARE(ranked.size(), 1);
        QCOMPARE(ranked.first().id, other.id);
        QVERIFY(videoDiscoveryQueriesFor(app).contains("astronomy"));
        store.replace("history", videos + Items{heard});
        const auto shelves = musicShelvesFor(app);
        QCOMPARE(shelves.onRepeat.size(), 1);
        QCOMPARE(shelves.onRepeat.first().id, heard.id);
        const auto music = app.recommend({track("unrelated"), heard});
        QCOMPARE(music.first().id, heard.id);
    }

    void exposureLimitsRetainRecentRows() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        for (const bool music : {false, true}) {
            const int limit = music ? 256 : 500;
            const Kind kind = music ? Kind::Song : Kind::Video;
            recordRecommendationImpressions(store, music, {track("old", kind)}, now - minute);
            Items batch;
            for (int i = 0; i < limit; ++i)
                batch.append(track(QString::number(i), kind));
            recordRecommendationImpressions(store, music, batch, now);
            const auto options = optionsFor(store, music);
            QCOMPARE(options.impressions.size(), limit);
            QVERIFY(!options.impressions.contains("old"));
        }
    }

    void repeatedSearchNeedsRetainedHistory() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto first = search(store, "Night sky", now - 2 * minute);
        search(store, "Night sky", now - 2 * minute + 1);
        QCOMPARE(optionsFor(store, true).musicActions.size(), 1);
        const auto second = search(store, "night SKY", now - minute);
        const auto music = optionsFor(store, true);
        QCOMPARE(music.musicActions.size(), 2);
        const auto data = QJsonDocument::fromVariant(store.setting("ranking/musicSearches")).toJson();
        QVERIFY(!data.toLower().contains("night"));
        auto matched = track("two");
        matched.title = "night sky";
        const auto rows = rankRecommendations({track("one"), matched}, {}, {}, {}, {}, 2, music);
        QCOMPARE(rows.first().id, "two");
        QCOMPARE(rows.first().extra.value("recommendationSignal").toString(), "search");
        QVERIFY(optionsFor(store, false).musicActions.isEmpty());
        store.remove("searchHistory", first);
        store.remove("searchHistory", second);
        QVERIFY(optionsFor(store, true).musicActions.isEmpty());
        search(store, first.title, now);
        QCOMPARE(optionsFor(store, true).musicActions.size(), 1);
        QVERIFY(optionsFor(store, true, now + 14 * day).musicActions.isEmpty());
    }

    void shelvesConsumeOnlyEligibleDislikes() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto hidden = track("hidden");
        const auto song = track("saved");
        recordRecommendationHide(store, hidden, now);
        store.save("hidden", hidden);
        recordMusicSave(store, song, false, now);
        recordRecommendationImpressions(store, true, {song}, now);
        search(store, "Ocean floor", now);
        const auto full = optionsFor(store, true);
        QVERIFY(!full.musicActions.isEmpty());
        QVERIFY(!full.impressions.isEmpty());
        QCOMPARE(full.dislikedArtists.value(hidden.authorId), now);
        auto options = profileOptions(store, true);
        options.nowMs = now;
        loadMusicShelfSignals(store, options);
        QCOMPARE(options.dislikedArtists, full.dislikedArtists);
        QVERIFY(options.impressions.isEmpty());
        QVERIFY(options.musicActions.isEmpty());
        options.dislikedArtists.clear();
        options.ignoredSongs.insert(hidden.id);
        loadMusicShelfSignals(store, options);
        QVERIFY(options.dislikedArtists.isEmpty());
        options.ignoredSongs.clear();
        options.nowMs += 14 * day;
        loadMusicShelfSignals(store, options);
        QVERIFY(options.dislikedArtists.isEmpty());
        options.nowMs = now;
        store.setSetting("incognito", true);
        loadMusicShelfSignals(store, options);
        QVERIFY(options.dislikedArtists.isEmpty());
    }

    void feedbackIsReversible() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto song = track("one");
        recordMusicSave(store, song, false, now - day);
        recordMusicSave(store, song, false, now);
        recordMusicSave(store, song, true, now);
        auto music = optionsFor(store, true);
        QCOMPARE(music.musicActions.size(), 2);
        QCOMPARE(music.musicActions[0].timeMs, now - day);
        QCOMPARE(music.musicActions[1].type, MusicAction::Type::PlaylistAdd);
        recordRecommendationHide(store, song, now);
        store.save("hidden", song);
        music = optionsFor(store, true);
        QVERIFY(music.musicActions.isEmpty());
        QCOMPARE(music.dislikedArtists.value(song.authorId), now);
        store.remove("hidden", song);
        QVERIFY(optionsFor(store, true).dislikedArtists.isEmpty());
        recordRecommendationHide(store, song, now + day);
        store.save("hidden", song);
        QCOMPARE(optionsFor(store, true, now + day).dislikedArtists.value(song.authorId), now + day);
        QVERIFY(optionsFor(store, true, now + 15 * day).dislikedArtists.isEmpty());
        store.remove("hidden", song);
        QVERIFY(optionsFor(store, true, now + 90 * day).musicActions.isEmpty());
    }

    void deletingOneQueryErasesItsTimingOnly() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        const auto first = search(store, "Night sky", now - minute);
        const auto second = search(store, "New artist", now);
        QCOMPARE(store.setting("ranking/musicSearches").toMap().size(), 2);
        store.remove("searchHistory", first);
        const auto retained = store.setting("ranking/musicSearches").toMap();
        QCOMPARE(retained.size(), 1);
        QVERIFY(!retained.contains(profile_signals::searchKey(first)));
        QVERIFY(retained.contains(profile_signals::searchKey(second)));
        store.remove("searchHistory", second);
        QVERIFY(!store.setting("ranking/musicSearches").isValid());
    }

    void trimmingHistoryRemovesOnlyUnrepresentedTerms() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        const auto first = search(store, "Night sky", now - 2 * minute);
        search(store, "NIGHT SKY", now - minute);
        store.setSetting("searchHistoryLimit", 1);
        QCOMPARE(store.count("searchHistory"), 1);
        QCOMPARE(optionsFor(store, true).musicActions.size(), 2);
        const auto next = search(store, "New artist", now);
        const auto retained = store.setting("ranking/musicSearches").toMap();
        QCOMPARE(retained.size(), 1);
        QVERIFY(!retained.contains(profile_signals::searchKey(first)));
        QVERIFY(retained.contains(profile_signals::searchKey(next)));
    }

    void personalSignalsStayInTheActiveProfile() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto song = track("one");
        {
            Store store(dir.path());
            const auto original = store.profileId();
            recordMusicSave(store, song, false, now);
            recordRecommendationImpressions(store, true, {song}, now);
            search(store, "Night sky", now);
            for (const auto &key : store.exportProfile().value("settings").toObject().keys())
                QVERIFY(!key.startsWith("ranking/"));
            const auto other = store.addProfile("Other");
            QVERIFY(store.switchProfile(other));
            QVERIFY(optionsFor(store, true).musicActions.isEmpty());
            QVERIFY(optionsFor(store, true).impressions.isEmpty());
            QVERIFY(store.switchProfile(original));
        }
        Store store(dir.path());
        QCOMPARE(optionsFor(store, true).musicActions.size(), 2);
        QCOMPARE(optionsFor(store, true).impressions.size(), 1);
        clearProfileSignals(store, true);
        QCOMPARE(optionsFor(store, true).musicActions.size(), 1);
        clearProfileSignals(store);
        QVERIFY(optionsFor(store, true).musicActions.isEmpty());
        QVERIFY(optionsFor(store, true).impressions.isEmpty());
    }

    void onlyReplacingAProfileRetiresAllOfItsSignalLedgers() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        const auto original = store.profileId();
        const auto other = store.addProfile("Other");
        const auto song = track("recording");
        const auto video = track("video", Kind::Video);
        recordRecommendationImpressions(store, true, {song}, now);
        recordRecommendationImpressions(store, false, {video}, now);
        recordMusicSave(store, song, false, now);
        recordMusicPlaylistAdd(store, song, "playlist:Saved", now);
        recordRecommendationHide(store, song, now);
        search(store, "Night sky", now);
        QVERIFY(setRecordingRating(store, "private_123", 4, true));
        QVERIFY(store.switchProfile(other));
        store.save("history", track("other"));
        store.setSetting("musicInterests", QStringList{"Guitar"});
        recordRecommendationImpressions(store, false, {video}, now);
        const auto replacement = store.exportProfile();
        QVERIFY(store.switchProfile(original));
        for (const auto *ledger : profile_signals::ledgers)
            QVERIFY2(!store.setting(ledger->name).toMap().isEmpty(), ledger->name);
        QString error;
        QVERIFY2(store.importProfile(replacement, false, &error), qPrintable(error));
        for (const auto *ledger : profile_signals::ledgers)
            QVERIFY2(!store.setting(ledger->name).toMap().isEmpty(), ledger->name);
        auto invalid = replacement;
        invalid["settings"] = QJsonObject{{"volume", 5.0}};
        QVERIFY(!store.importProfile(invalid, true, &error));
        for (const auto *ledger : profile_signals::ledgers)
            QVERIFY2(!store.setting(ledger->name).toMap().isEmpty(), ledger->name);
        QVERIFY2(store.importProfile(replacement, true, &error), qPrintable(error));
        for (const auto *ledger : profile_signals::ledgers)
            QVERIFY2(!store.setting(ledger->name).isValid(), ledger->name);
        QCOMPARE(store.setting("musicInterests").toStringList(), QStringList{"Guitar"});
        QCOMPARE(recordingRatings(store).value("private_123"), 4);
        QVERIFY(store.switchProfile(other));
        QCOMPARE(optionsFor(store, false).impressions.value(video.id), now);
    }

    void explanationsStayOnTheCurrentFeed() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        store.setSetting("musicInterests", QStringList{"Astronomy"});
        auto song = track("track");
        song.title = "Astronomy";
        song.extra["genre"] = "classical";
        const auto ranked = app.recommend({song});
        QCOMPARE(ranked.size(), 1);
        QCOMPARE(ranked.first().extra.value("recommendationSignal").toString(), "interest");
        QVERIFY(ranked.first().extra.value("recommendationReason").toString().contains("Astronomy"));
        const auto before = QDateTime::currentMSecsSinceEpoch();
        store.save("favorites", ranked.first());
        const auto after = QDateTime::currentMSecsSinceEpoch();
        store.replace("playlist:Stars", ranked);
        store.setSetting("recommendations", false);
        for (const auto *collection : {"favorites", "playlist:Stars"}) {
            const auto entries = store.items(collection);
            QCOMPARE(entries.size(), 1);
            auto expected = song.extra;
            if (QLatin1String(collection) == "favorites") {
                const auto stamp = entries.first().extra.value("savedAt").toInteger();
                QVERIFY(stamp >= before && stamp <= after);
                expected["savedAt"] = stamp;
            }
            QCOMPARE(entries.first().extra, expected);
        }
        QVERIFY(ranked.first().extra.contains("recommendationReason"));
    }

    void privacyControlsStopRecordingAndResetEvidence() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        const auto song = track("one");
        recordMusicSave(store, song, false, now);
        store.setSetting("incognito", true);
        recordMusicSave(store, track("two"), false, now);
        recordRecommendationImpressions(store, true, {song}, now);
        QVERIFY(optionsFor(store, true).musicActions.isEmpty());
        store.setSetting("incognito", false);
        QVERIFY(optionsFor(store, true).impressions.isEmpty());
        QCOMPARE(optionsFor(store, true).musicActions.size(), 1);
        search(store, "Night sky", now);
        store.setSetting("rememberSearch", false);
        store.setSetting("rememberSearch", true);
        QCOMPARE(optionsFor(store, true).musicActions.size(), 1);
        for (const auto *key : {"rememberHistory", "recommendations"}) {
            recordMusicSave(store, song, false, now);
            store.setSetting(key, false);
            recordMusicSave(store, track("two"), false, now);
            store.setSetting(key, true);
            QVERIFY(optionsFor(store, true).musicActions.isEmpty());
        }
        recordMusicSave(store, song, false, now);
        store.clear("history");
        QVERIFY(optionsFor(store, true).musicActions.isEmpty());
    }

    void repeatedListensSurviveRestart() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        auto song = track("song");
        const auto time = QDateTime::currentDateTimeUtc();
        {
            Store store(dir.path());
            for (int i = 10; i > 0; --i) {
                song.extra["watchedAt"] = time.addSecs(-i * 120).toString(Qt::ISODateWithMs);
                song.extra["playedMs"] = 45'000;
                store.save("history", song);
                song.extra["playedMs"] = 85'000;
                store.save("history", song);
            }
            auto video = track("video", Kind::Video);
            video.title = "Astronomy";
            store.save("favorites", video);
        }
        Store store(dir.path());
        App app(store);
        QCOMPARE(store.count("history"), 1);
        const auto plays = store.items("history").first().extra.value("musicPlays").toArray();
        QCOMPARE(plays.size(), 8);
        QCOMPARE(plays.first().toObject().value("timeMs").toInteger(), time.addSecs(-9 * 120).toMSecsSinceEpoch());
        QCOMPARE(plays.last().toObject().value("playedMs").toInteger(), 85'000);
        const auto shelves = musicShelvesFor(app);
        QCOMPARE(shelves.onRepeat.size(), 1);
        QCOMPARE(shelves.onRepeat.first().id, song.id);
        QCOMPARE(videoDiscoveryQueriesFor(app), QStringList({"astronomy"}));
        store.setSetting("incognito", true);
        QVERIFY(musicShelvesFor(app).onRepeat.isEmpty());
        QVERIFY(videoDiscoveryQueriesFor(app).isEmpty());
        store.setSetting("incognito", false);
        store.save("hidden", song);
        QVERIFY(musicShelvesFor(app).onRepeat.isEmpty());
    }

    void manualSkipSurvivesAPlaybackCheckpoint() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        Store store(dir.path());
        App app(store);
        const auto first = track("first"), second = track("second");
        connect(&app, &App::resolveRequested, &app, [&](quint64 id, const MediaItem &item) {
            Source source;
            source.item = item;
            source.url = QUrl("https://fixture.invalid/" + item.id);
            emit app.resolved(id, source);
        });
        connect(&app, &App::playRequested, &app, [&](const Source &source) {
            auto current = app.state();
            current.item = source.item;
            current.status = PlaybackStatus::Playing;
            app.updateState(current);
        });
        app.playQueue({first, second});
        QTRY_COMPARE(app.state().status, PlaybackStatus::Playing);
        app.next();
        QTRY_COMPARE(app.state().status, PlaybackStatus::Playing);
        QCOMPARE(app.state().item.id, second.id);
        app.finished();
        const auto history = store.items("history");
        QCOMPARE(history.size(), 2);
        QCOMPARE(history.last().id, first.id);
        QVERIFY(history.last().extra.value("skipped").toBool());
        QVERIFY(!history.first().extra.value("skipped").toBool());
    }

    void repeatedEarlySkipsSurviveRestart() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const auto first = track("first"), second = track("second");
        const auto time = QDateTime::currentDateTimeUtc();
        {
            Store store(dir.path());
            auto skipped = first;
            skipped.extra["playedMs"] = 5'000;
            skipped.extra["skipped"] = true;
            for (int i : {2, 1}) {
                skipped.extra["watchedAt"] = time.addSecs(-i * 60).toString(Qt::ISODateWithMs);
                store.save("history", skipped);
            }
        }
        Store store(dir.path());
        App app(store);
        const auto previous = store.items("history").first().extra.value("musicPlays").toArray();
        QCOMPARE(previous.size(), 1);
        QVERIFY(previous.first().toObject().value("skipped").toBool());
        const auto ranked = app.recommend({first, second});
        QCOMPARE(ranked.size(), 2);
        QCOMPARE(ranked.last().id, first.id);
        QCOMPARE(ranked.last().extra.value("recommendationSignal").toString(), "skip");
        store.setSetting("incognito", true);
        QCOMPARE(app.recommend({first, second}).first().id, first.id);
    }
};

QTEST_GUILESS_MAIN(ProfileSignalsTest)
#include "profile_signals_test.moc"
