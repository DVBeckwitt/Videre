package com.github.dvbeckwitt.videre.recommendations.music

import com.github.dvbeckwitt.videre.recommendations.RecommendationEvaluator
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MusicInterestPreferencesTest {
    private fun song(id: String, artist: String, title: String, genre: String? = null) = mapOf(
        "id" to id, "artistKey" to "name:${artist.lowercase()}", "artist" to artist, "title" to title, "genre" to genre,
    )
    private val songs = listOf(
        song("other", "Paper Lines", "Festival lighting"),
        song("partial", "Paper Lanterns", "Neon"),
        song("genre", "Blue Hour", "Moonrise", "Ambient jazz"),
        song("artist", "Neon Paper", "Sky"),
        song("title", "The Night Quartet", "A Neon Paper Moon"),
    )

    private fun evaluate(vararg args: Pair<String, Any?>) = RecommendationEvaluator.evaluate(
        mapOf("domain" to "music", "nowMs" to 1_800_000_000_000L, "candidates" to songs) + args,
    )

    private fun ranked(result: Map<String, Any?>) = (result["ranked"] as List<*>).filterIsInstance<Map<*, *>>()

    @Test fun chosenAndImportedPhrasesChangeRankingWithoutInventingHistory() {
        val baseline = evaluate()
        val chosen = evaluate(
            "explicitInterests" to listOf("NEON paper"),
            "subscriptionInterests" to listOf("ambient jazz"),
        )
        val rows = ranked(chosen)
        assertEquals(listOf("artist", "title", "genre", "other", "partial"), rows.map { it["id"] })
        assertEquals("Related to NEON paper", rows.first()["reason"])
        assertEquals("Related to ambient jazz", rows[2]["reason"])
        assertEquals(baseline["state"], chosen["state"])
        assertEquals(baseline["summary"], chosen["summary"])

        val edited = evaluate("state" to chosen["state"], "explicitInterests" to listOf("lighting"))
        assertEquals("other", ranked(edited).first()["id"])
        assertEquals(ranked(baseline), ranked(evaluate("state" to edited["state"])))
    }

    @Test fun preferencesRespectBlocksAndDislikesOnDiscovery() {
        val candidate = songs[3]
        fun event(type: String) = listOf(mapOf("type" to type, "id" to "event", "candidate" to candidate))
        val disliked = evaluate("surface" to "discover", "events" to event("dislike"), "explicitInterests" to listOf("Neon paper"))
        assertEquals("artist", ranked(disliked).last()["id"])
        assertEquals("Lower priority after your feedback", ranked(disliked).last()["reason"])
        val blocked = evaluate("events" to event("block"), "explicitInterests" to listOf("Neon paper"))
        assertTrue(ranked(blocked).none { it["id"] == "artist" })
    }

    @Test fun partialAndCrossFieldMatchesDoNotBoostUnrelatedSongs() {
        val preferences = MusicInterestPreferences(listOf("art", "neon paper"), emptyList())
        assertEquals(null, preferences.match("Party", "Blue Jay", null))
        assertEquals(null, preferences.match("Neon", "Paper Plane", null))
        assertEquals(null, preferences.match("Paper Town", "Neon", null))
        assertEquals("neon paper", preferences.match("The Neon    Paper Sessions", "Blue Jay", null)?.label)
    }
}
