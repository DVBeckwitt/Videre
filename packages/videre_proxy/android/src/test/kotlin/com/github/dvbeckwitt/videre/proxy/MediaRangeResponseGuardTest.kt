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
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(code).message("fixture")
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

    @Test fun ignoresApiRequestsAndMediaWithoutAnHttpRange() {
        for (other in listOf(request.newBuilder().tag(MediaCallScope::class.java, null).build(),
            request.newBuilder().removeHeader("Range").build())) {
            val fixture = Fixture(206 to "bytes 0-3/8")
            fixture.client.newCall(other).execute().use { assertEquals("aaaa", it.body!!.string()) }
            assertEquals(1, fixture.requests.size)
        }
    }
}
