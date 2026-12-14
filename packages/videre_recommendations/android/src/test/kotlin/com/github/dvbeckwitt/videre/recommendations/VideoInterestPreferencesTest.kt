package com.github.dvbeckwitt.videre.recommendations

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class VideoInterestPreferencesTest {
    private val candidates = listOf(
        mapOf("id" to "one", "authorId" to "optics", "title" to "Grinding a telescope mirror at home"),
        mapOf("id" to "two", "authorId" to "craft", "title" to "How to rebuild a kiln", "keywords" to listOf("studio ceramics")),
        mapOf("id" to "three", "authorId" to "shop", "title" to "Telescope builders make a mirrored stand"),
    )

    private fun evaluate(vararg fields: Pair<String, Any?>): Map<String, Any?> =
        RecommendationEvaluator.evaluate(mapOf("domain" to "video", "nowMs" to 1_800_000_000_000L,
            "candidates" to candidates) + fields)

    private fun row(result: Map<String, Any?>, id: String): Map<*, *> =
        (result["ranked"] as List<*>).filterIsInstance<Map<*, *>>().first { it["id"] == id }

    private fun score(result: Map<String, Any?>, id: String) = row(result, id)["score"] as Double
    private fun queries(result: Map<String, Any?>) = (result["summary"] as Map<*, *>)["discoveryQueries"] as List<*>

    @Test fun explicitAndImportedPhrasesRankAndDiscoverWithoutPersistingEventsOrChips() {
        val learned = evaluate("events" to (1..8).map { mapOf("id" to "like-$it", "type" to "like",
            "candidate" to mapOf("id" to "like-$it", "title" to "Fingerstyle guitar arrangements")) })["state"]
        val baseline = evaluate("state" to learned)
        val chosen = evaluate("state" to learned, "explicitInterests" to listOf("Telescope mirror"),
            "subscriptionInterests" to listOf("Studio ceramics"))
        assertTrue(score(chosen, "one") > score(baseline, "one"))
        assertTrue(score(chosen, "two") > score(baseline, "two"))
        assertEquals("Related to Telescope mirror", row(chosen, "one")["reason"])
        assertEquals("Related to Studio ceramics", row(chosen, "two")["reason"])
        assertFalse(row(chosen, "three")["reason"] == "Related to Telescope mirror")
        assertTrue(queries(chosen).take(3).containsAll(listOf("Telescope mirror", "Studio ceramics")))
        assertEquals(baseline["state"], chosen["state"])

        val edited = evaluate("state" to chosen["state"], "explicitInterests" to listOf("Studio ceramics"))
        assertFalse(queries(edited).contains("Telescope mirror"))
        assertTrue(score(edited, "two") > score(chosen, "two"))
        val cleared = evaluate("state" to edited["state"])
        assertEquals(baseline["ranked"], cleared["ranked"])
        assertEquals(queries(baseline), queries(cleared))
    }

    @Test fun blockedInterestIsExcludedFromDiscoveryAndMatching() {
        val state = mapOf("blockedTopics" to listOf("ceramics"))
        val baseline = evaluate("state" to state)
        val chosen = evaluate("state" to state, "explicitInterests" to listOf("Studio ceramics"),
            "subscriptionInterests" to listOf("Ceramics fair"))
        assertEquals(queries(baseline), queries(chosen))
        assertEquals(baseline["ranked"], chosen["ranked"])
    }

    @Test fun oneBroadWordDoesNotStandInForAnEntireInterest() {
        val videos = listOf(
            mapOf("id" to "exact", "authorId" to "camera", "title" to "Getting started with film photography"),
            mapOf("id" to "partial", "authorId" to "festival", "title" to "Highlights from the film festival"),
            mapOf("id" to "other", "authorId" to "comics", "title" to "The art of science fiction"),
        )
        val chosen = evaluate("candidates" to videos, "explicitInterests" to listOf("Film photography", "Art and design"))
        assertEquals("Related to Film photography", row(chosen, "exact")["reason"])
        for (id in listOf("partial", "other")) {
            assertEquals("Explore from available videos", row(chosen, id)["reason"])
        }
    }

    @Test fun preferenceBoundaryRejectsMalformedAndOversizedLists() {
        for (field in listOf("explicitInterests", "subscriptionInterests")) {
            for (value in listOf("text", listOf(42), listOf(" "), listOf("x".repeat(81)), List(33) { "term" })) {
                assertThrows(IllegalArgumentException::class.java) { evaluate(field to value) }
            }
            val one = evaluate(field to listOf("Studio ceramics"))
            assertEquals(one, evaluate(field to listOf(" Studio ceramics ", "studio CERAMICS")))
        }
    }

    @Test fun labelsThatFoldToEmptyCannotMatchAllVideosOrSeedDiscovery() {
        val baseline = evaluate()
        assertEquals(baseline, evaluate("explicitInterests" to listOf("\u200D", "\uFE0F")))
    }
}
