/*
 * Copyright (C) 2025-2026 Flow | A-EDev
 * Copyright (C) 2026 Videre contributors
 * Core fixtures adapted from Flow Android Client's MusicBrainLearnTest,
 * MusicBrainRankerTest, and MusicBrainMixesTest at commit
 * 565d1f7a3da4ca8e54463b029f151ef87415858a.
 * https://github.com/Flow-Tube/Flow
 * SPDX-License-Identifier: GPL-3.0-only
 */
package com.github.dvbeckwitt.videre.recommendations.music

import com.github.dvbeckwitt.videre.recommendations.RecommendationEvaluator
import org.junit.Assert.*
import org.junit.Test

class MusicEvaluatorTest {
    private val now = 1_700_000_000_000L

    private fun track(id: String = "song", artist: String = "Artist", key: String = "UCartist") =
        mapOf<String, Any?>("id" to id, "title" to "Song $id", "artist" to artist, "artistKey" to key)

    private fun event(
        id: String = "listen-1",
        type: String = "listen",
        track: Map<String, Any?> = track(),
        played: Long = 180_000,
        at: Long = now,
    ) = mapOf<String, Any?>(
        "id" to id, "type" to type, "candidate" to track,
        "playedMs" to played, "durationMs" to 180_000L, "timeMs" to at,
    )

    @Suppress("UNCHECKED_CAST")
    private fun state(result: Map<String, Any?>): Map<String, Any?> = result["state"] as Map<String, Any?>

    @Suppress("UNCHECKED_CAST")
    private fun ids(result: Map<String, Any?>): List<String> = (result["ranked"] as List<Map<String, Any?>>).map { it["id"] as String }

    private fun ranked(result: Map<String, Any?>, id: String) =
        (result["ranked"] as List<*>).map { it as Map<*, *> }.single { it["id"] == id }

    private fun score(result: Map<String, Any?>, id: String): Double = ranked(result, id)["score"] as Double

    @Test
    fun retainedMusicRequestsKeepNativeScoresAndSearchHashes() {
        val first = track("first", "Alpha", "alpha")
        val omitted = track("omitted", "Beta", "beta")
        val last = track("last", "Gamma", "gamma")
        val events = listOf(
            event("first-listen", track = first),
            event("beta-listen", track = omitted, at = now + 20_000),
            mapOf("id" to "query", "type" to "search", "query" to "Gamma", "timeMs" to now + 22_000),
            event("gamma-listen", track = last, at = now + 25_000),
            event("beta-rating", type = "like", track = omitted, at = now + 40_000),
        )
        val queryResult = MusicEvaluator.evaluate(emptyMap(), emptyList(), listOf(events[2]), now + 22_000)
        val queryKey = (queryResult["summary"] as Map<*, *>)["searchKey"] as String
        assertTrue(queryKey.matches(Regex("[0-9a-f]{64}")))
        val retained = events.map { if (it["id"] == "query") it - "query" + ("queryHash" to queryKey) else it }
        fun play(sequence: List<Map<String, Any?>>): Map<String, Any?> {
            val learned = sequence.fold(emptyMap<String, Any?>()) { prior, signal ->
                state(MusicEvaluator.evaluate(prior, emptyList(), listOf(signal), (signal["timeMs"] as Long) + 1000))
            }
            return MusicEvaluator.evaluate(learned, listOf(first, omitted, last), emptyList(), now + 60_000)
        }

        val full = play(events)
        assertEquals(full, play(retained))
        val control = play(events.filterNot { it["id"] == "beta-listen" })
        val rebuilt = play(retained.filterNot { it["id"] == "beta-listen" })
        assertEquals(control, rebuilt)
        assertNotEquals(score(full, "omitted"), score(rebuilt, "omitted"))
        assertTrue(MusicStateCodec.decode(state(rebuilt)).artistAffinity["beta"]!!.liked)
    }

    @Test
    fun fullListenMatchesUpstreamMilestoneFixture() {
        val result = MusicEvaluator.evaluate(emptyMap(), listOf(track()), listOf(event()), now)
        val brain = MusicStateCodec.decode(state(result))
        assertEquals(1, brain.totalPlays)
        assertEquals(1, brain.artistAffinity["UCartist"]!!.plays)
        assertEquals(0.27718125, brain.artistAffinity["UCartist"]!!.score, 1e-12)
        assertEquals(0.35, brain.recentRotation["UCartist"]!!, 1e-12)
        assertEquals(listOf(now), brain.trackPlays["song"])
        assertEquals("", brain.trackMeta["song"]!!.thumbnail)
    }

    @Test
    fun fifteenPercentSampleDoesNotCountAPlay() {
        val result = MusicEvaluator.evaluate(emptyMap(), emptyList(), listOf(event(played = 36_000)), now)
        val brain = MusicStateCodec.decode(state(result))
        assertEquals(0, brain.totalPlays)
        assertEquals(0.0525, brain.artistAffinity["UCartist"]!!.score, 1e-12)
        assertTrue(brain.trackPlays.isEmpty())
    }

    @Test
    fun seekingOrCompletionFlagsDoNotCreateListeningTime() {
        val seek = event(played = 1_000) + mapOf("positionMs" to 180_000, "completed" to true)
        val result = MusicEvaluator.evaluate(emptyMap(), emptyList(), listOf(seek), now)
        assertTrue(MusicStateCodec.decode(state(result)).artistAffinity.isEmpty())
    }

    @Test
    fun eventReplayIsIdempotentAndNewOccurrenceRewardsRelistening() {
        val first = MusicEvaluator.evaluate(emptyMap(), emptyList(), listOf(event()), now)
        val retry = MusicEvaluator.evaluate(state(first), emptyList(), listOf(event()), now)
        assertEquals(state(first), state(retry))
        val replay = MusicEvaluator.evaluate(state(retry), emptyList(), listOf(event(id = "listen-2", at = now + 10_000)), now + 10_000)
        assertEquals(2, MusicStateCodec.decode(state(replay)).totalPlays)
    }

    @Test
    fun retryAtEndOfBatchRemainsDeduplicatedAfterRingEviction() {
        val first = MusicEvaluator.evaluate(emptyMap(), emptyList(), listOf(event(id = "old0", type = "like")), now)
        val fullRing = state(first) + ("processedEventIds" to (0 until 1000).map { "old$it" })
        val batch = (0 until 999).map { event(id = "new$it", type = "save") } + event(id = "old0", type = "like")
        val result = MusicEvaluator.evaluate(fullRing, emptyList(), batch, now)
        assertEquals(1, MusicStateCodec.decode(state(result)).totalPlays)
    }

    @Test
    fun explicitLikeUsesUpstreamFloorWithoutPlayedTime() {
        val result = MusicEvaluator.evaluate(emptyMap(), emptyList(), listOf(event(type = "like", played = 0)), now)
        val brain = MusicStateCodec.decode(state(result))
        assertEquals(0.8, brain.artistAffinity["UCartist"]!!.score, 1e-12)
        assertTrue(brain.artistAffinity["UCartist"]!!.liked)
        assertEquals(1, brain.totalPlays)
    }

    @Test
    fun explicitLikeCanExplainBothATrackAndItsArtistWithoutClaimingAListen() {
        val result = MusicEvaluator.evaluate(
            emptyMap(), listOf(track(), track("other")),
            listOf(event(type = "like", played = 0)), now,
        )
        val explanations = (result["ranked"] as List<*>).map { it as Map<*, *> }
            .associate { it["id"] to it["reason"] }
        assertEquals("A song you have listened to or liked", explanations["song"])
        assertEquals("An artist you have listened to or liked", explanations["other"])
    }

    @Test
    fun saveAndPlaylistAddNudgeThisTrackAndArtistWithoutInventingLikesOrPlays() {
        val saved = track()
        val related = track("related")
        val other = track("other", "Different", "UCdifferent")
        val candidates = listOf(other, related, saved)
        val idle = MusicEvaluator.evaluate(emptyMap(), candidates, emptyList(), now)
        for ((type, reason) in listOf("save" to "A song you saved", "playlistAdd" to "A song you added to a playlist")) {
            val signal = event(type = type, played = 0)
            val result = MusicEvaluator.evaluate(emptyMap(), candidates, listOf(signal), now)
            val brain = MusicStateCodec.decode(state(result))
            assertEquals(listOf("song", "related", "other"), ids(result))
            assertEquals(reason, ranked(result, "song")["reason"])
            assertTrue(score(result, "song") > score(result, "related"))
            assertEquals(score(idle, "other"), score(result, "other"), 0.0)
            assertTrue(brain.artistAffinity.isEmpty())
            assertTrue(brain.dislikedArtists.isEmpty())
            assertTrue(brain.trackPlays.isEmpty())
            assertEquals(0, brain.totalPlays)
            val duplicate = MusicEvaluator.evaluate(state(result), candidates, listOf(signal + ("id" to "copy")), now)
            assertEquals(score(result, "song"), score(duplicate, "song"), 0.0)
            val later = now + 35 * 86_400_000L
            val decayed = MusicEvaluator.evaluate(state(result), candidates, emptyList(), later)
            assertTrue(score(decayed, "song") > score(idle, "song"))
            assertTrue(score(decayed, "song") < score(result, "song"))
            val expired = MusicEvaluator.evaluate(state(result), candidates, emptyList(), now + 91 * 86_400_000L)
            assertEquals(ids(idle), ids(expired))
        }
    }

    @Test
    fun repeatedSearchesNudgeExactMetadataWithoutStoringTheRawQuery() {
        fun search(id: String, query: String, at: Long) =
            mapOf("id" to id, "type" to "search", "query" to query, "timeMs" to at)
        val exact = track(artist = "The Artist")
        val partial = track("partial", artist = "The Artist Tribute", key = "UCpartial")
        val candidates = listOf(partial, exact)
        val first = search("search-1", "  THE   ARTIST ", now - 60_000)
        val repeated = search("search-2", "the artist", now)
        val single = MusicEvaluator.evaluate(emptyMap(), candidates, listOf(first), now)
        assertEquals(listOf("partial", "song"), ids(single))
        val replay = MusicEvaluator.evaluate(state(single), candidates, listOf(first), now)
        assertEquals(state(single), state(replay))
        val result = RecommendationEvaluator.evaluate(mapOf(
            "domain" to "music", "nowMs" to now, "state" to state(single),
            "events" to listOf(repeated), "candidates" to candidates,
        ))
        assertEquals(listOf("song", "partial"), ids(result))
        val adjustment = score(result, "song") - score(single, "song")
        assertTrue(adjustment > 0.0 && adjustment < 0.03)
        assertEquals(score(single, "partial"), score(result, "partial"), 0.0)
        assertEquals("Matches your recent Music searches", ranked(result, "song")["reason"])
        assertFalse(state(result).toString().lowercase().contains("the artist"))
        val rows = state(result)["musicSearches"] as Map<*, *>
        assertTrue(MusicActionSignals.digestKey.matches(rows.keys.single() as String))
        val retired = MusicEvaluator.evaluate(state(result), candidates, emptyList(), now + 15 * 86_400_000L)
        assertEquals(ids(single), ids(retired))
        assertFalse("musicSearches" in state(retired))
    }

    @Test
    fun onlyRepeatedIntentionalEarlySelectedSkipsLowerTheSameTrack() {
        val candidates = listOf(track(), track("other"))
        val idle = MusicEvaluator.evaluate(emptyMap(), candidates, emptyList(), now)
        val early = event(id = "first", type = "skip", played = 2_000, at = now - 10_000) +
            mapOf("source" to "selected", "intentional" to true)
        val first = MusicEvaluator.evaluate(emptyMap(), candidates, listOf(early), now)
        assertEquals(ids(idle), ids(first))
        val discarded = listOf(
            early + mapOf("id" to "auto", "source" to "autoplay"),
            early + mapOf("id" to "legacy", "source" to null),
            early + mapOf("id" to "passive", "intentional" to false),
            early + mapOf("id" to "late", "playedMs" to 35_000L),
            early + mapOf("id" to "seek", "playedMs" to 50L, "positionMs" to 2_000L),
            early + mapOf("id" to "unknown", "durationMs" to 0L),
            early + mapOf("id" to "failed", "type" to "listen", "intentional" to false),
        )
        val controls = MusicEvaluator.evaluate(state(first), candidates, discarded, now)
        assertEquals(ids(idle), ids(controls))
        assertEquals(state(first)["earlySkips"], state(controls)["earlySkips"])
        val repeat = early + mapOf("id" to "second", "timeMs" to now)
        val result = MusicEvaluator.evaluate(state(controls), candidates, listOf(repeat), now)
        assertEquals(listOf("other", "song"), ids(result))
        assertEquals("You skipped this song early more than once", ranked(result, "song")["reason"])
        assertEquals(score(idle, "other"), score(result, "other"), 0.0)
        assertTrue(score(idle, "song") - score(result, "song") < 0.04)
        val brain = MusicStateCodec.decode(state(result))
        assertTrue(brain.dislikedArtists.isEmpty())
        assertTrue(brain.blockedArtists.isEmpty())
        val expired = MusicEvaluator.evaluate(state(result), candidates, emptyList(), now + 22 * 86_400_000L)
        assertEquals(ids(idle), ids(expired))
    }

    @Test
    fun incidentalEventsDoNotInventExplicitFeedback() {
        val events = listOf("skip", "search").map { event(id = it, type = it) }
        val result = MusicEvaluator.evaluate(emptyMap(), emptyList(), events, now)
        val brain = MusicStateCodec.decode(state(result))
        assertTrue(brain.artistAffinity.isEmpty())
        assertTrue(brain.dislikedArtists.isEmpty())
        assertEquals(0, brain.totalPlays)
    }

    @Test
    fun autoplayCountsHeardMusicWithLessLearningAndPreservesFeedback() {
        val selected = event() + ("source" to "selected")
        val autoplay = event() + ("source" to "autoplay")
        val selectedResult = MusicEvaluator.evaluate(emptyMap(), listOf(track()), listOf(selected), now)
        val autoplayResult = MusicEvaluator.evaluate(emptyMap(), listOf(track()), listOf(autoplay), now)
        val selectedBrain = MusicStateCodec.decode(state(selectedResult))
        val autoplayBrain = MusicStateCodec.decode(state(autoplayResult))
        assertEquals(1, autoplayBrain.totalPlays)
        assertEquals(selectedBrain.trackPlays, autoplayBrain.trackPlays)
        assertTrue(selectedBrain.artistAffinity["UCartist"]!!.score > autoplayBrain.artistAffinity["UCartist"]!!.score)
        assertTrue(score(selectedResult, "song") > score(autoplayResult, "song"))
        val dislike = event(id = "dislike", type = "dislike", at = now - 10_000)
        val afterDislike = MusicEvaluator.evaluate(emptyMap(), listOf(track()), listOf(dislike, autoplay), now)
        assertEquals("Lower priority after your feedback", ranked(afterDislike, "song")["reason"])
        val liked = MusicEvaluator.evaluate(emptyMap(), listOf(track()), listOf(event(id = "like", type = "like")), now)
        val partial = autoplay + mapOf("id" to "autoplay-part", "playedMs" to 30_000L)
        val afterPartial = MusicEvaluator.evaluate(state(liked), listOf(track()), listOf(partial), now)
        assertTrue(score(afterPartial, "song") >= score(liked, "song"))
        val blocked = MusicEvaluator.evaluate(emptyMap(), listOf(track()), listOf(
            dislike + ("type" to "block"), autoplay, event(id = "save", type = "save"),
        ), now)
        assertTrue(ids(blocked).isEmpty())
    }

    @Test
    fun taggedGenreOnlyLearnsRecognizedGenreFromSustainedPlayback() {
        val tagged = mapOf("id" to "tagged", "type" to "genreListen", "genre" to "Jazz",
            "playedMs" to 90_000L, "durationMs" to 180_000L, "source" to "selected")
        val jazz = track() + ("genre" to "jazz")
        val unknown = track("unknown", "Other", "UCother")
        val candidates = listOf(unknown, jazz)
        val result = RecommendationEvaluator.evaluate(mapOf(
            "domain" to "music", "nowMs" to now, "events" to listOf(tagged), "candidates" to candidates,
        ))
        assertEquals(listOf("song", "unknown"), ids(result))
        assertEquals("A genre from your listens or likes", ranked(result, "song")["reason"])
        val summary = result["summary"] as Map<*, *>
        assertEquals(listOf("jazz"), summary["genrePreferences"])
        assertEquals(0, summary["totalPlays"])
        val controls = MusicEvaluator.evaluate(emptyMap(), candidates, listOf(
            tagged + mapOf("id" to "short", "playedMs" to 2_000L),
            tagged + mapOf("id" to "category", "genre" to "Music"),
            tagged + mapOf("id" to "metadata", "candidate" to jazz),
        ), now)
        assertEquals(listOf("unknown", "song"), ids(controls))
        assertFalse("taggedGenres" in state(controls))
        val expired = MusicEvaluator.evaluate(state(result), candidates, emptyList(), now + 91 * 86_400_000L)
        assertFalse("taggedGenres" in state(expired))
        assertEquals(ids(controls), ids(expired))
    }

    @Test
    fun uploaderIsNotAssumedToBeArtist() {
        val uploaderOnly = mapOf<String, Any?>("id" to "song", "title" to "Music", "author" to "Compilation channel", "authorId" to "UCuploader")
        val result = MusicEvaluator.evaluate(emptyMap(), listOf(uploaderOnly), listOf(event(track = uploaderOnly)), now)
        assertTrue(MusicStateCodec.decode(state(result)).artistAffinity.isEmpty())
        assertEquals(listOf("song"), ids(result))
    }

    @Test
    fun blockedSingletonNeverLeaksThroughRankerShortCircuit() {
        val result = MusicEvaluator.evaluate(emptyMap(), listOf(track()), listOf(event(type = "block")), now)
        assertTrue(ids(result).isEmpty())
        val unblocked = MusicEvaluator.evaluate(state(result), listOf(track()), listOf(event(id = "unblock", type = "unblock", track = mapOf("artistKey" to "UCartist"))), now)
        assertEquals(listOf("song"), ids(unblocked))
    }

    @Test
    fun explicitDislikeCooldownEscalatesAsUpstreamDoes() {
        val result = MusicEvaluator.evaluate(emptyMap(), emptyList(), listOf(event(type = "dislike")), now)
        assertTrue(MusicStateCodec.decode(state(result)).dislikedArtists.containsKey("UCartist"))
        val second = MusicEvaluator.evaluate(state(result), listOf(track()), listOf(event(id = "dislike-2", type = "notInterested")), now)
        assertTrue(MusicStateCodec.decode(state(second)).blockedArtists.contains("UCartist"))
        assertTrue(ids(second).isEmpty())
    }

    @Test
    fun artistSpreadingKeepsCooldownTracksAfterEligibleSongs() {
        val hidden = track("other", "Muted", "UCmuted")
        val result = MusicEvaluator.evaluate(
            emptyMap(), listOf(track("a"), track("b"), track("c"), hidden),
            listOf(event(type = "dislike", track = hidden)), now,
        )
        assertEquals(listOf("a", "b", "c", "other"), ids(result))
    }

    @Test
    fun onRepeatExcludesCooldownTracksBeforeApplyingTheShelfLimit() {
        val hidden = List(16) { track("hidden-$it", "Muted", "UCmuted") }
        val events = listOf(
            event(id = "older", track = track("older"), at = now - 30 * 60_000L),
            event(id = "newer", track = track("newer"), at = now - 20 * 60_000L),
        ) + hidden.mapIndexed { index, song -> event(id = "listen-$index", track = song) } +
            event(id = "dislike", type = "dislike", track = hidden.first())
        val result = MusicEvaluator.evaluate(emptyMap(), emptyList(), events, now)
        val summary = result["summary"] as Map<*, *>
        assertEquals(listOf("newer", "older"), summary["onRepeat"])
    }

    @Test
    fun onlySecondDismissalInsideTheFourteenDayWindowEscalates() {
        val key = "uploader:UCaaaaaaaaaaaaaaaaaaaaaa"
        val song = track("bbbbbbbbbbb", "Neon Paper", key)
        val first = MusicEvaluator.evaluate(
            emptyMap(), listOf(song), listOf(event(track = song, type = "notInterested")), now,
        )
        for (day in listOf(1L, 14L, 100L)) {
            val again = now + day * 86_400_000L
            val result = MusicEvaluator.evaluate(
                state(first), listOf(song),
                listOf(event(id = "second", type = "notInterested", track = song, at = again)), again,
            )
            val brain = MusicStateCodec.decode(state(result))
            assertEquals("day " + day, day < 14L, key in brain.blockedArtists)
            assertEquals(if (day < 14L) null else again, brain.dislikedArtists[key])
        }
    }

    @Test
    fun blockedUploaderAppliesToTheExactKnownSongWithoutMatchingNames() {
        val key = "uploader:UCaaaaaaaaaaaaaaaaaaaaaa"
        val nameKey = "name:neon paper"
        val song = track("bbbbbbbbbbb", "Neon Paper", key)
        val missingUploader = track("bbbbbbbbbbb", "Neon Paper", nameKey)
        val unknown = track("ccccccccccc", "Neon Paper", nameKey)
        val unrelated = track("ddddddddddd", "Neon Paper", "uploader:UCbbbbbbbbbbbbbbbbbbbbbb")
        val result = MusicEvaluator.evaluate(
            emptyMap(), listOf(missingUploader, unknown, unrelated),
            listOf(event(track = song), event(id = "block", track = song, type = "block")),
            now,
        )
        assertEquals(setOf("ccccccccccc", "ddddddddddd"), ids(result).toSet())
        val brain = MusicStateCodec.decode(state(result))
        assertEquals(setOf(key), MusicBrainLearn.hiddenArtistKeys(brain, now))
        val sameSongWithVerifiedUploader = track("bbbbbbbbbbb", "Neon Paper", "uploader:UCbbbbbbbbbbbbbbbbbbbbbb")
        val knownUploader = MusicEvaluator.evaluate(state(result), listOf(sameSongWithVerifiedUploader), emptyList(), now)
        assertEquals(listOf("bbbbbbbbbbb"), ids(knownUploader))
    }

    @Test
    fun creditedPerformersRankIndependentlyOfTheirUploader() {
        val label = "UCaaaaaaaaaaaaaaaaaaaaaa"
        val singerId = "UCbbbbbbbbbbbbbbbbbbbbbb"
        val singer = "artist:$singerId"
        val cover = track("cover", "Cover Singer", singer) + mapOf("authorId" to label, "creditedArtist" to true)
        val sameSinger = cover + ("id" to "another-cover")
        val creditedDirect = track("direct", "Cover Singer", singer) + mapOf("authorId" to singerId, "creditedArtist" to true)
        val labelMate = track("label-mate", "Other Singer", "artist:UCcccccccccccccccccccccc") +
            mapOf("authorId" to label, "creditedArtist" to true)
        val learned = MusicEvaluator.evaluate(emptyMap(), emptyList(), listOf(event(track = cover)), now)
        val learnedState = state(learned)
        val brain = MusicStateCodec.decode(learnedState)
        assertEquals(setOf(singer), brain.artistAffinity.keys)
        assertEquals("Cover Singer", brain.trackMeta["cover"]?.artist)
        assertEquals("uploader:$label", brain.trackMeta["cover"]?.uploaderKey)

        val ranked = MusicEvaluator.evaluate(learnedState, listOf(labelMate, sameSinger, creditedDirect), emptyList(), now)
        assertTrue(score(ranked, "another-cover") > score(ranked, "label-mate"))
        assertEquals(score(ranked, "another-cover"), score(ranked, "direct"), 0.0)

        val second = MusicEvaluator.evaluate(
            learnedState, emptyList(), listOf(event("direct-listen", track = creditedDirect)), now,
        )
        val twice = MusicStateCodec.decode(state(second))
        assertEquals(setOf(singer), twice.artistAffinity.keys)
        assertEquals(2, twice.artistAffinity[singer]?.plays)
        assertEquals(singer, twice.trackMeta["cover"]?.artistKey)
        assertEquals(singer, twice.trackMeta["direct"]?.artistKey)
        val blocked = MusicEvaluator.evaluate(
            learnedState + ("blockedArtists" to listOf("uploader:$label")),
            listOf(labelMate, sameSinger, cover - "authorId"), emptyList(), now,
        )
        assertTrue(ids(blocked).isEmpty())
        val legacyCredit = track("legacy", "Cover Singer", "uploader:$singerId") + ("creditedArtist" to true)
        val artistBlocked = MusicEvaluator.evaluate(
            learnedState + ("blockedArtists" to listOf(singer)),
            listOf(creditedDirect, legacyCredit, labelMate, sameSinger), emptyList(), now,
        )
        assertEquals(listOf("label-mate"), ids(artistBlocked))
    }

    @Test
    fun unlinkedDistributorCreditTakesPrecedenceOverCachedUploader() {
        val uploader = "uploader:UCaaaaaaaaaaaaaaaaaaaaaa"
        val prior = track("stock", "Various Artists - Topic", uploader)
        val first = MusicEvaluator.evaluate(emptyMap(), emptyList(), listOf(event(track = prior)), now)
        val credited = track("stock", "Cover Singer", "name:cover singer") + ("creditedArtist" to true)
        val result = MusicEvaluator.evaluate(
            state(first), emptyList(), listOf(event(id = "credited", track = credited)), now,
        )
        val brain = MusicStateCodec.decode(state(result))
        assertEquals(1, brain.artistAffinity[uploader]?.plays)
        assertEquals(1, brain.artistAffinity["name:cover singer"]?.plays)
        assertEquals("name:cover singer", brain.trackMeta["stock"]?.artistKey)
        assertEquals("Cover Singer", brain.trackMeta["stock"]?.artist)
        assertEquals(uploader, brain.trackMeta["stock"]?.uploaderKey)
        val sparse = MusicEvaluator.evaluate(
            state(result), emptyList(), listOf(event(id = "sparse", track = prior)), now,
        )
        assertEquals(brain.trackMeta["stock"], MusicStateCodec.decode(state(sparse)).trackMeta["stock"])
    }

    @Test
    fun adjacentSessionsCreateMixSeedsWithoutRemoteRequests() {
        val events = listOf(event(track = track("one", "One", "UCone")), event(id = "two", track = track("two", "Two", "UCtwo"), at = now + 10_000))
        val result = MusicEvaluator.evaluate(emptyMap(), emptyList(), events, now + 10_000)
        val brain = MusicStateCodec.decode(state(result))
        assertEquals(1.0, brain.artistCooc[musicPairKey("UCone", "UCtwo")]!!, 0.0)
        val mixes = MusicBrainMixes.dailyMixes(brain, now + 10_000, 3)
        assertEquals(1, mixes.size)
        assertEquals(setOf("one", "two"), mixes.single().seedTrackIds.toSet())
    }

    @Test
    fun expiredAnchorDoesNotInventAListeningSession() {
        val first = MusicEvaluator.evaluate(emptyMap(), emptyList(), listOf(event()), now)
        val later = now + MusicBrainParams.SESSION_GAP_MS + 1
        val second = MusicEvaluator.evaluate(state(first), emptyList(), listOf(event(id = "next", track = track("two", "Two", "UCtwo"), at = later)), later)
        assertTrue(MusicStateCodec.decode(state(second)).artistCooc.isEmpty())
    }

    @Test
    fun quickPicksAndDiscoverRetainUpstreamSurfaceDifference() {
        val brain = MusicBrain()
        brain.artistAffinity["UCfav"] = MusicAffinity(plays = 20, score = 0.9, lastPlayed = now)
        brain.seenArtists.add("UCfav")
        brain.totalPlays = 20
        brain.discoveryAppetite = 0.5
        repeat(6) { brain.artistCooc[musicPairKey("UCfav", "UCnew$it")] = 3.0 }
        val input = (0 until 6).map { MusicRankInput("f$it", "UCfav") } + (0 until 6).map { MusicRankInput("n$it", "UCnew$it") }
        fun novel(surface: String) = MusicBrainRanker.rank(brain, input, surface, now).take(6).count { input[it].artistKey.startsWith("UCnew") }
        assertTrue(novel("discover") > novel("quick_picks"))
    }

    @Test
    fun activationFixtureRewardsFrequencyAndRecency() {
        val brain = MusicBrain()
        brain.trackPlays["hot"] = (0 until 4).map { now - it * 3_600_000L }.toMutableList()
        brain.trackPlays["stale"] = mutableListOf(now - 21L * 86_400_000L)
        assertEquals(listOf("hot"), MusicBrainRanker.heavyRotation(brain, now, 10))
    }

    @Test
    fun stateRoundTripPreservesModelAndContainsNoArtwork() {
        val result = MusicEvaluator.evaluate(emptyMap(), emptyList(), listOf(event()), now)
        val snapshot = state(result)
        val encoded = MusicStateCodec.encode(MusicStateCodec.decode(snapshot))
        assertEquals(snapshot.filterKeys { it != "processedEventIds" && it != "sessionAnchor" }, encoded)
        assertFalse(encoded.toString().contains("thumbnail"))
    }

    @Test(expected = IllegalArgumentException::class)
    fun rejectsVideoStateRatherThanMixingProfiles() {
        MusicEvaluator.evaluate(mapOf("schemaVersion" to 1, "domain" to "video"), emptyList(), emptyList(), now)
    }

    @Test(expected = IllegalArgumentException::class)
    fun rejectsFutureSchema() {
        MusicEvaluator.evaluate(mapOf("schemaVersion" to 2, "domain" to "music"), emptyList(), emptyList(), now)
    }

    @Test(expected = IllegalArgumentException::class)
    fun rejectsNonfinitePersistedAffinity() {
        val snapshot = mapOf("schemaVersion" to 1, "domain" to "music", "genreAffinity" to mapOf("jazz" to Double.NaN))
        MusicEvaluator.evaluate(snapshot, emptyList(), emptyList(), now)
    }
}
