package com.github.dvbeckwitt.videre.recommendations

import com.google.gson.Gson
import com.google.gson.JsonParser
import com.github.dvbeckwitt.videre.recommendations.video.NeuroTokenizer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class RecommendationWorkerTest {
    @Test fun desktopUsesTheAndroidDictionaryBoundaries() {
        val tokenizer = NeuroTokenizer()
        val chinese = "吉他教学零基础入门"
        assertTrue(tokenizer.tokenize(chinese).containsAll(listOf("吉他", "基础")))
        assertTrue(tokenizer.tokenize(chinese).none { it == "教学" || it == "入门" })
        assertTrue("tutorial" in tokenizer.chunk(chinese).formats)
        assertTrue("新闻" in tokenizer.tokenizeChannelName("央視新聞"))
        val japanese = tokenizer.tokenize("ギターの弾き方を初心者向けに解説")
        assertTrue("ギター" in japanese)
        assertTrue(japanese.none { it == "の" || it == "を" })
        assertTrue(tokenizer.tokenize("สอนเล่นกีตาร์สำหรับมือใหม่").containsAll(listOf("กีตาร์", "สำหรับ")))
    }

    @Test fun bothDomainsRoundTripOverTheLinuxWireFormat() {
        val now = 1_800_000_000_000L
        val candidate = mapOf(
            "id" to "fixture", "title" to "Guitar melody\n夜🌙", "author" to "Fixture",
            "authorId" to "UCfixture", "artistKey" to "UCfixtureArtist",
            "artist" to "Fixture Artist", "durationSeconds" to 240, "genre" to "rock",
        )
        val event = mapOf(
            "id" to "fixture-listen", "type" to "listen", "candidate" to candidate,
            "playedMs" to 220000L, "durationMs" to 240000L, "timeMs" to now,
        )
        for (domain in listOf("video", "music")) {
            val request = mapOf(
                "domain" to domain, "candidates" to listOf(candidate),
                "events" to listOf(event), "nowMs" to now, "seed" to 1,
            )
            val gson = Gson().newBuilder().serializeNulls().create()
            val output = JsonParser.parseString(evaluateLine(gson.toJson(request)))
            assertEquals(gson.toJsonTree(RecommendationEvaluator.evaluate(request)), output)
            val replay = request + ("state" to output.asJsonObject["state"])
            val repeated = JsonParser.parseString(evaluateLine(gson.toJson(replay)))
            assertEquals(0, repeated.asJsonObject["summary"].asJsonObject["appliedEvents"].asInt)
        }
    }

    @Test fun errorsDoNotRevealPrivateInput() {
        assertEquals("""{"error":"invalid_recommendation_input"}""", evaluateLine("""{"domain":"secret"}"""))
    }
}
