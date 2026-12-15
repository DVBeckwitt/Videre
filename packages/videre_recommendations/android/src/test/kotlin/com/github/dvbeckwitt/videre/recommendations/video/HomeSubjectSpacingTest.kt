/*
 * Copyright (C) 2025-2026 Flow | A-EDev
 * Copyright (C) 2026 Videre contributors
 * Fixtures adapted from Flow Android Client, HomeSubjectSpacingTest.kt
 * at 80a3ee129d3cf5d5430fe126bce706181b06736b (https://github.com/Flow-Tube/Flow).
 * SPDX-License-Identifier: GPL-3.0-only
 */
package com.github.dvbeckwitt.videre.recommendations.video

import com.github.dvbeckwitt.videre.recommendations.RecommendationEvaluator
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class HomeSubjectSpacingTest {
    private fun video(id: String, channel: String = id) = Video(id, id, channelId = channel)

    private fun order(ids: List<String>): List<String> {
        val keys = ids.associateWith { homeSubjectKeys(null, null, it.first().toString()) }
        return spaceHomeSubjects(ids.map { video(it) }, keys).map { it.id }
    }

    @Test fun twoPlacesPerSubjectWhileAnotherWaits() {
        val ids = (1..6).map { "a$it" } + (1..4).map { "b$it" }
        assertEquals(listOf("a1", "a2", "b1", "a3", "a4", "b2", "a5", "a6", "b3", "b4"), order(ids))
        val only = (1..10).map { "a$it" }
        assertEquals(only, order(only))
    }

    @Test fun twelveCardLookaheadPreservesMembershipAndRankWithinSubject() {
        val ids = (1..15).map { "a$it" } + "b1"
        val placed = order(ids)
        assertEquals(listOf("a1", "a2", "a3", "a4", "b1"), placed.take(5))
        assertEquals(ids.dropLast(1), placed.filter { it.startsWith("a") })
        assertEquals(ids.sorted(), placed.sorted())
    }

    @Test fun aSharedOriginCountsEvenWhenPrimaryTopicsDiffer() {
        val keys = mapOf(
            "v1" to homeSubjectKeys("windows update", null, "windows"),
            "v2" to homeSubjectKeys("windows update", null, "microsoft"),
            "v3" to homeSubjectKeys("windows update", null, "patch"),
            "v4" to homeSubjectKeys(null, "windows update", "synth"),
        )
        assertEquals(listOf("v1", "v2", "v4", "v3"),
            spaceHomeSubjects(keys.keys.map { video(it) }, keys).map { it.id })
        assertEquals(emptySet<String>(), homeSubjectKeys("", null, " "))
    }

    @Test fun channelSpacingStillAppliesAndNoCandidateIsLost() {
        val page = listOf(video("a1", "one"), video("b1", "one"), video("a2", "two"), video("b2", "three"))
        val keys = page.associate { it.id to homeSubjectKeys(null, null, it.id.first().toString()) }
        assertEquals(listOf("a1", "a2", "b2", "b1"), spaceHomeSubjects(page, keys).map { it.id })
        val missing = page.map { it.copy(channelId = "") }
        assertEquals(missing, spaceHomeSubjects(missing, emptyMap()))
    }

    @Test fun homeUsesTransientOriginKeysWithoutChangingWatchRankingOrScores() {
        val rows = listOf("Pottery", "Football", "Sculpture", "Swimming", "Parrots", "Satellites").mapIndexed { index, title ->
            mapOf("id" to "video-$index", "title" to title, "authorId" to "channel-$index")
        }
        fun run(inputs: List<Map<String, String>>, surface: String, prefix: List<String> = emptyList()) = RecommendationEvaluator.evaluate(mapOf(
            "domain" to "video", "surface" to surface, "nowMs" to 1_800_000_000_000L,
            "seed" to 17L, "candidates" to inputs, "homePrefixIds" to prefix,
        ))
        fun ranked(output: Map<String, Any?>) = (output["ranked"] as List<*>).map(VideoStateCodec::map)
        val baseline = run(rows, "related")
        val raw = ranked(baseline)
        val ids = raw.map { it["id"] as String }
        assertEquals(rows.size, ids.size)
        for (field in listOf("searchSubject", "relatedSubject")) {
            val candidates = rows.map { row ->
                if (row["id"] in ids.take(3)) row + (field to "shared origin") else row
            }
            val home = run(candidates, "home")
            assertEquals(listOf(ids[0], ids[1], ids[3], ids[2]) + ids.drop(4), ranked(home).map { it["id"] })
            assertEquals(raw.associateBy { it["id"] }, ranked(home).associateBy { it["id"] })
            assertEquals(baseline["state"], home["state"])
            assertEquals(raw, ranked(run(candidates, "related")))
            // Keep the rendered prefix in its existing order and continue the run across the boundary.
            val prefix = listOf(ids[1], "removed-from-pool", ids[0], ids[0])
            val appended = ranked(run(candidates, "home", prefix))
            assertEquals(listOf(ids[1], ids[0], ids[3], ids[2]) + ids.drop(4), appended.map { it["id"] })
        }
    }

    @Test fun appendKeepsAnAlreadyDisplayedCardUnlessAdmissionNowExcludesIt() {
        val rows = listOf("Pottery", "Football", "Sculpture", "Swimming", "Parrots").mapIndexed { index, title ->
            mapOf("id" to "video-$index", "title" to title, "authorId" to "same-channel")
        }
        fun run(prefix: List<String> = emptyList(), state: Map<String, Any?> = emptyMap()): List<String> {
            val result = RecommendationEvaluator.evaluate(mapOf(
                "domain" to "video", "surface" to "home", "nowMs" to 1_800_000_000_000L,
                "candidates" to rows, "homePrefixIds" to prefix, "state" to state,
            ))
            return (result["ranked"] as List<*>).map { VideoStateCodec.map(it)["id"] as String }
        }
        val newlyRanked = run()
        val retained = rows.first { it["id"] !in newlyRanked }.getValue("id")
        assertEquals(retained, run(listOf(retained)).first())
        val hidden = run(listOf(retained), mapOf("suppressedVideoIds" to mapOf(retained to 1_800_000_000_000L)))
        assertFalse(retained in hidden)
    }

    @Test fun displayedCardsDoNotConsumeTheDiversityQuotaForNewCards() {
        val rows = listOf("Astronomy", "Astronomy galaxies", "Sculpture", "Swimming", "Parrots", "Satellites")
            .mapIndexed { index, title -> mapOf("id" to "v${index + 1}", "title" to title, "authorId" to "shared") }
        fun rank(candidates: List<Map<String, String>>, prefix: List<String> = emptyList()): List<String> {
            val result = RecommendationEvaluator.evaluate(mapOf(
                "domain" to "video", "surface" to "home", "nowMs" to 1_800_000_000_000L,
                "candidates" to candidates, "homePrefixIds" to prefix, "explicitInterests" to listOf("astronomy"),
            ))
            return (result["ranked"] as List<*>).map { VideoStateCodec.map(it)["id"] as String }
        }
        val prefix = rank(rows.take(2))
        assertEquals(listOf("v1", "v2"), prefix)
        assertEquals(prefix.take(1), rank(rows.take(1), prefix.take(1)))
        val appended = rank(rows, prefix)
        assertEquals(prefix, appended.take(prefix.size))
        assertEquals(2, appended.drop(prefix.size).size)
        assertEquals(appended, appended.distinct())
    }

    @Test fun viewportImpressionsRetainTheCurrentPrefixOnlyWhileAppending() {
        val now = 1_800_000_000_000L
        val seen = mapOf("lastShown" to now, "showCount" to 1)
        val rows = (1..30).map { index ->
            mapOf("id" to "v$index", "title" to "Title $index", "authorId" to "creator-$index")
        }
        fun rank(prefix: List<String>): List<String> {
            val result = RecommendationEvaluator.evaluate(mapOf(
                "domain" to "video", "surface" to "home", "nowMs" to now,
                "candidates" to rows, "homePrefixIds" to prefix,
                "state" to mapOf("feedHistory" to mapOf("v1" to seen, "v2" to seen)),
            ))
            return (result["ranked"] as List<*>).map { VideoStateCodec.map(it)["id"] as String }
        }
        val appended = rank(listOf("v1"))
        assertEquals("v1", appended.first())
        assertFalse("v2" in appended)
        val refreshed = rank(emptyList())
        assertFalse("v1" in refreshed)
        assertFalse("v2" in refreshed)
    }
}
