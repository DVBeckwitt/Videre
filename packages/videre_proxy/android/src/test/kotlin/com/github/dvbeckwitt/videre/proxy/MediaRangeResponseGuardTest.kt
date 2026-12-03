package com.github.dvbeckwitt.videre.proxy

import java.io.IOException
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class MediaRangeResponseGuardTest {
    private val request = Request.Builder().url("https://media.example/audio")
        .tag(MediaCallScope::class.java, MediaCallScope).header("Range", "bytes=4-7").build()

    private class Fixture(vararg val replies: Pair<Int, String?>) {
        val requests = mutableListOf<Request>()
        var bodyFor: ((Int) -> ResponseBody)? = null
        var finalUrl: String? = null
        var cancelBeforeRetry = false
        val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard()).addInterceptor { chain ->
            val request = chain.request()
            val index = requests.size
            val (code, header) = replies[index]
            requests += request
            val body = when {
                code == 200 -> "aaaabbbb"
                header?.startsWith("bytes 4-") == true -> "bbbb"
                else -> "aaaa"
            }
            val effective = finalUrl?.let { request.newBuilder().url(it).build() } ?: request
            Response.Builder().request(effective).protocol(Protocol.HTTP_1_1).code(code).message("fixture")
                .apply { if (header != null) header("Content-Range", header) }
                .body(bodyFor?.invoke(index) ?: body.toResponseBody()).build().also {
                    if (cancelBeforeRetry) chain.call().cancel()
                }
        }.build()
    }

    @Test fun stalePartialIsRetriedAtTheSamePositionBeforeAnyBytesAreReturned() {
        val fixture = Fixture(206 to "bytes 0-3/8", 206 to "bytes 4-7/8")
        fixture.client.newCall(request).execute().use { assertEquals("bbbb", it.body!!.string()) }
        assertEquals(listOf("bytes=4-7", "bytes=4-7"), fixture.requests.map { it.header("Range") })
        assertNull(fixture.requests.first().header("Cache-Control"))
        assertTrue(fixture.requests.last().cacheControl.noCache)
        assertNull(fixture.requests.first().tag(MediaRangeRetry::class.java))
        assertEquals(MediaRangeRetry, fixture.requests.last().tag(MediaRangeRetry::class.java))
    }

    @Test fun repeatedInvalidPartialsFailBeforeTheConsumerGetsAResponse() {
        for (header in listOf("bytes 0-3/8", "bytes 5-7/8", "bytes 4-3/8", "bytes 4-7/7", "invalid", null)) {
            val fixture = Fixture(206 to header, 206 to header)
            assertThrows(IOException::class.java) { fixture.client.newCall(request).execute().close() }
            assertEquals(2, fixture.requests.size)
        }
    }

    @Test fun validRangesAndFullBodyFallbackRetainMedia3Behavior() {
        for ((code, header) in listOf(206 to "bytes 4-7/8", 206 to "bytes 4-7/*", 200 to null, 416 to "bytes */4")) {
            val fixture = Fixture(code to header)
            fixture.client.newCall(request).execute().use {
                assertEquals(code, it.code)
                if (code == 200) assertEquals("aaaabbbb", it.body!!.string())
            }
            assertEquals(1, fixture.requests.size)
        }
    }

    @Test fun openEndedRangeCanRecoverViaAFullBody() {
        val fixture = Fixture(206 to "bytes 0-3/8", 200 to null)
        val open = request.newBuilder().header("Range", "bytes=4-").build()
        fixture.client.newCall(open).execute().use {
            assertEquals(200, it.code)
            assertEquals("aaaabbbb", it.body!!.string())
        }
        assertEquals(listOf("bytes=4-", "bytes=4-"), fixture.requests.map { it.header("Range") })
    }

    @Test fun conflictingKnownBodyLengthRetriesBeforeAnyBytesAreReturned() {
        for (wrongBody in listOf("bbb", "bbbbb")) {
            val fixture = Fixture(206 to "bytes 4-7/8", 206 to "bytes 4-7/8").apply {
                bodyFor = { index -> (if (index == 0) wrongBody else "bbbb").toResponseBody() }
            }
            fixture.client.newCall(request).execute().use { assertEquals("bbbb", it.body!!.string()) }
            assertEquals(2, fixture.requests.size)
            fixture.requests.clear()
            fixture.bodyFor = { wrongBody.toResponseBody() }
            assertThrows(IOException::class.java) { fixture.client.newCall(request).execute().close() }
            assertEquals(2, fixture.requests.size)
        }
    }

    @Test fun validShortFinalRangeAndUnknownLengthStreamingBodyAreAccepted() {
        val clipped = Fixture(206 to "bytes 4-5/6").apply { bodyFor = { "bb".toResponseBody() } }
        clipped.client.newCall(request).execute().use { assertEquals("bb", it.body!!.string()) }
        assertEquals(1, clipped.requests.size)

        val streaming = Fixture(206 to "bytes 4-7/8").apply {
            bodyFor = {
                object : ResponseBody() {
                    private val buffer = Buffer().writeUtf8("bbbb")
                    override fun contentType() = null
                    override fun contentLength() = -1L
                    override fun source() = buffer
                }
            }
        }
        streaming.client.newCall(request).execute().use { assertEquals("bbbb", it.body!!.string()) }
        assertEquals(1, streaming.requests.size)
    }

    @Test fun canceledRequestDoesNotRetryIncorrectRange() {
        val fixture = Fixture(206 to "bytes 0-3/8").apply { cancelBeforeRetry = true }
        assertThrows(IOException::class.java) { fixture.client.newCall(request).execute().close() }
        assertEquals(1, fixture.requests.size)
    }

    @Test fun partialBodyWithOkStatusRetriesInsteadOfSkippingWithinAnEarlierRange() {
        val fixture = Fixture(200 to "bytes 0-7/12", 206 to "bytes 4-7/12")
        fixture.client.newCall(request).execute().use { assertEquals("bbbb", it.body!!.string()) }
        assertEquals(2, fixture.requests.size)
    }

    @Test fun unrequestedPartialCannotBecomeTheOpeningOfAMediaFile() {
        val whole = request.newBuilder().removeHeader("Range").build()
        val fixture = Fixture(206 to "bytes 4-7/8", 200 to null)
        fixture.client.newCall(whole).execute().use { assertEquals("aaaabbbb", it.body!!.string()) }
        assertEquals(2, fixture.requests.size)
    }

    @Test fun anExplicitUrlSliceUsesItsOwnFirstByteWithoutAnHttpRange() {
        for (url in listOf("https://media.example/videoplayback?range=4-7",
            "https://media.example/videoplayback/mime/audio/mp4/range/4-7")) {
            val slice = request.newBuilder().url(url).removeHeader("Range").build()
            val fixture = Fixture(206 to "bytes 0-3/12", 206 to "bytes 4-7/12")
            fixture.client.newCall(slice).execute().use { assertEquals("bbbb", it.body!!.string()) }
            assertEquals(2, fixture.requests.size)
            assertTrue(fixture.requests.all { it.header("Range") == null })
        }
    }

    @Test fun aWholeBodyWithARedundantRangeHeaderRemainsUsable() {
        for (code in listOf(200, 206)) {
            val fixture = Fixture(code to "bytes 0-7/8").apply { bodyFor = { "aaaabbbb".toResponseBody() } }
            val whole = request.newBuilder().removeHeader("Range").build()
            fixture.client.newCall(whole).execute().use { assertEquals("aaaabbbb", it.body!!.string()) }
            assertEquals(1, fixture.requests.size)
        }
    }

    @Test fun explicitUrlSliceCanBeServedAsItsOwnCompleteResource() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .removeHeader("Range").build()
        for (code in listOf(200, 206)) {
            val fixture = Fixture(code to "bytes 0-3/4").apply { bodyFor = { "bbbb".toResponseBody() } }
            fixture.client.newCall(slice).execute().use { assertEquals("bbbb", it.body!!.string()) }
            assertEquals(1, fixture.requests.size)
        }
    }

    @Test fun ignoredUrlSliceIsRetriedBeforeTheConsumerReceivesTheFullFile() {
        for (path in listOf("/videoplayback?range=4-7", "/instance/videoplayback/mime/audio/mp4/range/4-7")) {
            val slice = request.newBuilder().url("https://media.example$path").removeHeader("Range").build()
            for (chunked in listOf(false, true)) {
                fun body(text: String) = if (chunked) unknownLengthBody(text) else text.toResponseBody()
                val fixture = Fixture(200 to null, 200 to null).apply {
                    bodyFor = { index -> body(if (index == 0) "aaaabbbbcccc" else "bbbb") }
                }
                fixture.client.newCall(slice).execute().use { assertEquals("bbbb", it.body!!.string()) }
                assertTrue(fixture.requests.last().cacheControl.noCache)
                assertEquals(listOf(slice.url, slice.url), fixture.requests.map { it.url })
                fixture.requests.clear()
                fixture.bodyFor = { body("aaaabbbbcccc") }
                assertThrows(IOException::class.java) { fixture.client.newCall(slice).execute().close() }
                assertEquals(2, fixture.requests.size)
            }
        }
    }

    @Test fun rangedReadsOfAUrlSliceCannotReplayTheSameOffsetOfTheWholeRecording() {
        val uri = "https://media.example/videoplayback?range=4-7"
        for (offset in listOf(0, 1)) {
            val subrange = request.newBuilder().url(uri).header("Range", "bytes=$offset-${offset + 1}").build()
            for (correct in listOf("bytes $offset-${offset + 1}/4", "bytes ${4 + offset}-${5 + offset}/12")) {
                val stale = "bytes $offset-${offset + 1}/12"
                val fixture = Fixture(206 to stale, 206 to correct).apply {
                    bodyFor = { index -> (if (index == 0) "aa" else "bb").toResponseBody() }
                }
                fixture.client.newCall(subrange).execute().use { assertEquals("bb", it.body!!.string()) }
                assertTrue(fixture.requests.last().cacheControl.noCache)
            }
        }
    }

    @Test fun fullResponsesToARangedSliceMustFitTheSliceBeforeMedia3Skips() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .header("Range", "bytes=1-2").build()
        for (headers in listOf(null to null, "bytes 0-11/12" to "bytes 0-3/4")) {
            val fixture = Fixture(200 to headers.first, 200 to headers.second).apply {
                bodyFor = { index -> (if (index == 0) "aaaabbbbcccc" else "bbbb").toResponseBody() }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("bbbb", it.body!!.string()) }
            assertTrue(fixture.requests.last().cacheControl.noCache)
        }
    }

    @Test fun exactAndShortFinalUrlSlicesRemainReadable() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .removeHeader("Range").build()
        for (text in listOf("bbbb", "bb")) for (chunked in listOf(false, true)) {
            val fixture = Fixture(200 to null).apply {
                bodyFor = { if (chunked) unknownLengthBody(text) else text.toResponseBody() }
            }
            fixture.client.newCall(slice).execute().use { assertEquals(text, it.body!!.string()) }
            assertEquals(1, fixture.requests.size)
        }
    }

    @Test fun aRangedReadCanFallBackToTheCompleteShortFinalSlice() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=8-15")
            .header("Range", "bytes=1-2").build()
        for (chunked in listOf(false, true)) {
            val fixture = Fixture(200 to "bytes 0-11/12", 200 to "bytes 0-3/4").apply {
                bodyFor = { index ->
                    val bytes = if (index == 0) "0123456789ab" else "89ab"
                    if (chunked) unknownLengthBody(bytes) else bytes.toResponseBody()
                }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("89ab", it.body!!.string()) }
            assertEquals(2, fixture.requests.size)
            assertTrue(fixture.requests.last().cacheControl.noCache)
        }
    }

    @Test fun anAmbiguousSliceOrNonMediaRouteDoesNotRestrictAnOrdinary200() {
        val cases = listOf("/videoplayback?range=8-4", "/videoplayback?range=4-7&range=0-3",
            "/videoplayback?range=4-7&sq=1", "/manifest.mpd?range=4-7", "/signin/videoplayback?range=4-7")
        for (path in cases) {
            val slice = request.newBuilder().url("https://media.example$path").removeHeader("Range").build()
            val fixture = Fixture(200 to null)
            fixture.client.newCall(slice).execute().use { assertEquals("aaaabbbb", it.body!!.string()) }
        }
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7").removeHeader("Range").build()
        for (target in listOf("/authorize", "/videoplayback?range=8-11")) {
            val fixture = Fixture(200 to null).apply { finalUrl = "https://media.example$target" }
            fixture.client.newCall(slice).execute().use { assertEquals("aaaabbbb", it.body!!.string()) }
        }
    }

    @Test fun largeChunkedSlicesStreamWithoutEagerlyReadingTheBody() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=100-131171")
            .removeHeader("Range").build()
        val data = "b".repeat(128 * 1024)
        var accesses = 0
        val chunked = Fixture(200 to null).apply { bodyFor = { unknownLengthBody(data) { accesses++ } } }
        chunked.client.newCall(slice).execute().use {
            assertEquals(0, accesses)
            assertEquals(data, it.body!!.string())
        }
        val oversized = Fixture(200 to null, 200 to null).apply { bodyFor = { (data + "b").toResponseBody() } }
        assertThrows(IOException::class.java) { oversized.client.newCall(slice).execute().close() }
    }

    @Test fun unknownLengthBodyCannotSupplyBytesBeyondItsAdvertisedRange() {
        val open = request.newBuilder().header("Range", "bytes=4-").build()
        val fixture = Fixture(206 to "bytes 4-7/8").apply { bodyFor = { unknownLengthBody("bbbbaaaa") } }
        fixture.client.newCall(open).execute().use { assertEquals("bbbb", it.body!!.string()) }
    }

    @Test fun prematureEndOfUnknownLengthBodyIsAnError() {
        val fixture = Fixture(206 to "bytes 4-7/8").apply { bodyFor = { unknownLengthBody("bbb") } }
        fixture.client.newCall(request).execute().use {
            assertThrows(IOException::class.java) { it.body!!.string() }
        }
    }

    @Test fun identicalContentAtDifferentValidOffsetsIsAllowed() {
        val fixture = Fixture(206 to "bytes 0-3/8", 206 to "bytes 4-7/8")
            .apply { bodyFor = { "aaaa".toResponseBody() } }
        for (range in listOf("bytes=0-3", "bytes=4-7")) {
            val next = request.newBuilder().header("Range", range).build()
            fixture.client.newCall(next).execute().use { assertEquals("aaaa", it.body!!.string()) }
        }
        assertEquals(2, fixture.requests.size)
    }

    @Test fun ignoresApiRequests() {
        val untagged = request.newBuilder().tag(MediaCallScope::class.java, null).build()
        val fixture = Fixture(206 to "bytes 0-3/8")
        fixture.client.newCall(untagged).execute().use { assertEquals("aaaa", it.body!!.string()) }
        assertEquals(1, fixture.requests.size)
    }

    private fun unknownLengthBody(value: String, onAccess: () -> Unit = {}) = object : ResponseBody() {
        private val buffer = Buffer().writeUtf8(value)
        override fun contentType() = null
        override fun contentLength() = -1L
        override fun source() = buffer.also { onAccess() }
    }
}
