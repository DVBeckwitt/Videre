package com.github.dvbeckwitt.videre.proxy

import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody
import okhttp3.ResponseBody.Companion.asResponseBody
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import okio.ForwardingSource
import okio.buffer
import okio.source
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class MediaRangeResponseGuardTest {
    private val request = Request.Builder().url("https://media.example/audio")
        .tag(MediaCallScope::class.java, MediaCallScope).header("Range", "bytes=4-7").build()

    private class Fixture(
        vararg val replies: Pair<Int, String?>,
        guard: MediaRangeResponseGuard = MediaRangeResponseGuard(),
    ) {
        val requests = mutableListOf<Request>()
        var bodyFor: ((Int) -> ResponseBody)? = null
        var finalUrl: (Int) -> String? = { null }
        var cancelAt: Int? = null
        var retryAfterAt: Int? = null
        var contentType: String? = null
        val client = OkHttpClient.Builder().addInterceptor(guard).addInterceptor { chain ->
            val request = chain.request()
            val index = requests.size
            val (code, header) = replies[index]
            requests += request
            val body = when {
                code == 200 -> "aaaabbbb"
                header?.startsWith("bytes 4-") == true -> "bbbb"
                else -> "aaaa"
            }
            val effective = finalUrl(index)?.let { request.newBuilder().url(it).build() } ?: request
            Response.Builder().request(effective).protocol(Protocol.HTTP_1_1).code(code).message("fixture")
                .apply { if (header != null) header("Content-Range", header) }
                .apply { if (index == retryAfterAt) header("Retry-After", "60") }
                .apply { contentType?.let { header("Content-Type", it) } }
                .body(bodyFor?.invoke(index) ?: body.toResponseBody()).build().also {
                    if (index == cancelAt) chain.call().cancel()
                }
        }.build()
    }

    @Test fun successfulHtmlMediaIsRejectedBeforeDecodingWithoutRequestingTheSameBodyAgain() {
        val full = request.newBuilder().removeHeader("Range").build()
        for (mime in listOf("text/html; charset=utf-8", "APPLICATION/XHTML+XML")) {
            val fixture = Fixture(200 to null).apply { contentType = mime }
            assertThrows(UnexpectedMediaDocument::class.java) {
                fixture.client.newCall(full).execute().close()
            }
            assertEquals(1, fixture.requests.size)
        }
        val held = Fixture(200 to null).apply {
            contentType = "text/html"
            retryAfterAt = 0
        }
        val error = assertThrows(InvalidMediaRangeResponse::class.java) {
            held.client.newCall(full).execute().close()
        }
        assertFalse(error.allowsBackendRetry)
        assertEquals(1, held.requests.size)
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

    @Test fun wifiOpeningDoesNotRevalidateAnInvalidRangeOrReadALargeUnprovenSlice() {
        val opening = request.newBuilder()
            .tag(MusicOpeningRequest::class.java, MusicOpeningRequest(1) { true }).build()
        val partial = Fixture(206 to "bytes 0-3/8")
        val partialFailure = assertThrows(InvalidMediaRangeResponse::class.java) {
            partial.client.newCall(opening).execute().close()
        }
        assertFalse(partialFailure.allowsBackendRetry)
        assertEquals(1, partial.requests.size)

        val slice = opening.newBuilder().url("https://media.example/videoplayback?range=100000-200000").build()
        val headerless = Fixture(200 to null).apply {
            bodyFor = { unknownLengthBody("audio") { error("The speculative response was read") } }
        }
        val sliceFailure = assertThrows(InvalidMediaRangeResponse::class.java) {
            headerless.client.newCall(slice).execute().close()
        }
        assertFalse(sliceFailure.allowsBackendRetry)
        assertEquals(1, headerless.requests.size)
    }

    @Test fun repeatedInvalidPartialsFailBeforeTheConsumerGetsAResponse() {
        for (header in listOf("bytes 0-3/8", "bytes 5-7/8", "bytes 4-3/8", "bytes 4-7/7", "invalid", null)) {
            val fixture = Fixture(206 to header, 206 to header)
            val failure = assertThrows(InvalidMediaRangeResponse::class.java) {
                fixture.client.newCall(request).execute().close()
            }
            assertTrue(failure.allowsBackendRetry)
            assertEquals(listOf("bytes=4-7", "bytes=4-7"), fixture.requests.map { it.header("Range") })
            assertEquals(listOf(false, true), fixture.requests.map { it.cacheControl.noCache })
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

    @Test fun aTruncatedHeaderlessWholeResponseCannotSupplyEarlierAudioAfterASeek() {
        for (suffix in listOf("?clen=12", "/mime/audio/mp4/clen/12")) {
            val whole = request.newBuilder().url("https://media.example/videoplayback$suffix").build()
            for (redirected in listOf(false, true)) {
                val fixture = Fixture(200 to null, 200 to null).apply {
                    if (redirected) finalUrl = { "https://media.example/signed-audio?ticket=fixture" }
                    bodyFor = { i -> (if (i == 0) "89ab0123" else "0123456789ab")
                        .toResponseBody("audio/mp4".toMediaType()) }
                }
                fixture.client.newCall(whole).execute().use { assertEquals("0123456789ab", it.body!!.string()) }
                assertEquals(listOf("bytes=4-7", "bytes=4-7"), fixture.requests.map { it.header("Range") })
                assertEquals(listOf(false, true), fixture.requests.map { it.cacheControl.noCache })
            }
        }
    }

    @Test fun applicationContainerMimesCannotReplayEarlierBytesAfterASeek() {
        val request = request.newBuilder().url("https://media.example/videoplayback?clen=12").build()
        val resumed = listOf("application/mp4", "application/webm").associateWith { mime ->
            val fixture = Fixture(200 to null, 200 to null).apply {
                contentType = mime
                bodyFor = { i -> (if (i == 0) "89ab0123" else "0123456789ab").toResponseBody(mime.toMediaType()) }
            }
            fixture.client.newCall(request).execute().use {
                // Media3 skips the requested offset itself when the server answers HTTP 200.
                val source = it.body!!.source()
                source.skip(4)
                source.readUtf8(4)
            }
        }
        assertEquals(mapOf("application/mp4" to "4567", "application/webm" to "4567"), resumed)
    }

    @Test fun companionRedirectCanDeclareTheWholeLengthOmittedByTheFrontend() {
        for ((source, target) in listOf(
            "/videoplayback" to "/signed-audio?clen=12",
            "/audio" to "/videoplayback/mime/audio/mp4/clen/12",
        )) {
            val whole = request.newBuilder().url("https://frontend.example$source").build()
            val fixture = Fixture(200 to null, 200 to null).apply {
                finalUrl = { "https://companion.example$target" }
                bodyFor = { i -> (if (i == 0) "89ab0123" else "0123456789ab")
                    .toResponseBody("audio/mp4".toMediaType()) }
            }
            fixture.client.newCall(whole).execute().use { assertEquals("0123456789ab", it.body!!.string()) }
            assertEquals(listOf("bytes=4-7", "bytes=4-7"), fixture.requests.map { it.header("Range") })
            assertEquals(listOf(false, true), fixture.requests.map { it.cacheControl.noCache })
        }
    }

    @Test fun twoWholeMediaUrlsMustAgreeOnTheRecordingLength() {
        val whole = request.newBuilder().url("https://frontend.example/videoplayback?clen=12").build()
        val fixture = Fixture(200 to null, 200 to null).apply {
            finalUrl = { i -> "https://companion.example/signed-audio?clen=${if (i == 0) 8 else 12}" }
            bodyFor = { "0123456789ab".toResponseBody("audio/mp4".toMediaType()) }
        }
        fixture.client.newCall(whole).execute().use { assertEquals("0123456789ab", it.body!!.string()) }
        assertEquals(listOf(false, true), fixture.requests.map { it.cacheControl.noCache })
    }

    @Test fun aChunkedWholeResponseMustMatchTheRecordingLengthBeforeASeek() {
        val whole = request.newBuilder().url("https://frontend.example/videoplayback?clen=12").build()
        val full = "0123456789ab"
        for (invalid in listOf("89ab0123", "89ab$full", "${full}0123")) {
            val fixture = Fixture(200 to null, 200 to null).apply {
                bodyFor = { i -> unknownLengthBody(if (i == 0) invalid else full, "audio/mp4") }
            }
            fixture.client.newCall(whole).execute().use {
                // A finite Media3 read closes after its last requested byte.
                val body = it.body!!.source()
                body.skip(4)
                assertEquals("4567", body.readUtf8(4))
            }
            assertEquals(listOf(false, true), fixture.requests.map { it.cacheControl.noCache })
        }
    }

    @Test fun aLargeChunkedWholeSeekRevalidatesBeforeReadingAndChecksForExactLength() {
        val length = 64 * 1024 + 1
        val whole = request.newBuilder().url("https://frontend.example/videoplayback?clen=$length").build()
        val full = "0123456789ab".padEnd(length, 'x')
        for (payload in listOf(full, full.dropLast(1), "89ab$full")) {
            var readBeforeRevalidation = false
            val fixture = Fixture(200 to null, 200 to null).apply {
                bodyFor = { i ->
                    unknownLengthBody(payload, "audio/mp4") { if (i == 0) readBeforeRevalidation = true }
                }
            }
            val call = fixture.client.newCall(whole)
            if (payload.length == length) {
                call.execute().use {
                    val body = it.body!!.source()
                    body.skip(4)
                    assertEquals("4567", body.readUtf8(4))
                }
            } else {
                assertThrows(InvalidMediaRangeResponse::class.java) { call.execute().close() }
            }
            assertFalse(readBeforeRevalidation)
            assertEquals(listOf(false, true), fixture.requests.map { it.cacheControl.noCache })
        }
    }

    @Test fun opaqueRedirectLengthAndSliceDoNotChangeTheWholeMediaByteZero() {
        val whole = request.newBuilder().url("https://frontend.example/audio").build()
        val fixture = Fixture(206 to "bytes 4-7/8", 206 to "bytes 4-7/12").apply {
            finalUrl = { "https://companion.example/signed-audio?range=4-11&clen=12" }
            bodyFor = { i -> (if (i == 0) "89ab" else "4567").toResponseBody("audio/mp4".toMediaType()) }
        }
        fixture.client.newCall(whole).execute().use { assertEquals("4567", it.body!!.string()) }
        assertEquals(listOf(false, true), fixture.requests.map { it.cacheControl.noCache })
    }

    @Test fun theSignedWholeLengthAlsoAppliesToContentRangesAndChunkedBodies() {
        val whole = request.newBuilder().url("https://media.example/videoplayback?clen=12").build()
        val fixture = Fixture(206 to "bytes 4-7/8", 200 to null).apply {
            bodyFor = { i -> if (i == 0) "0123".toResponseBody() else unknownLengthBody("0123456789ab") }
        }
        fixture.client.newCall(whole).execute().use { assertEquals("0123456789ab", it.body!!.string()) }
        assertTrue(fixture.requests.last().cacheControl.noCache)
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

    @Test fun cancellationDuringEitherInvalidReplyDoesNotReportABadBackend() {
        for (index in 0..1) {
            val fixture = Fixture(206 to "bytes 0-3/8", 206 to "bytes 0-3/8").apply { cancelAt = index }
            val failure = assertThrows(IOException::class.java) { fixture.client.newCall(request).execute().close() }
            assertFalse(failure is InvalidMediaRangeResponse && failure.allowsBackendRetry)
            assertEquals(index + 1, fixture.requests.size)
        }
    }

    @Test fun cooldownOnEitherInvalidReplyDoesNotReportABadBackend() {
        for (index in 0..1) {
            val fixture = Fixture(206 to "bytes 0-3/8", 206 to "bytes 0-3/8").apply { retryAfterAt = index }
            val failure = assertThrows(IOException::class.java) { fixture.client.newCall(request).execute().close() }
            assertFalse(failure is InvalidMediaRangeResponse && failure.allowsBackendRetry)
            assertEquals(index + 1, fixture.requests.size)
        }
    }

    @Test fun revalidationPreservesAccessAndCooldownResponses() {
        for (status in listOf(401, 403, 429, 503)) {
            val fixture = Fixture(206 to "bytes 0-3/8", status to null).apply { retryAfterAt = 1 }
            fixture.client.newCall(request).execute().use {
                assertEquals(status, it.code)
                assertEquals("60", it.header("Retry-After"))
            }
            assertEquals(2, fixture.requests.size)
        }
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

    @Test fun relativeRangeWithoutTotalCannotReplayEarlierSliceBytes() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .header("Range", "bytes=1-2").build()
        for (correct in listOf("bytes 1-2/4", "bytes 5-6/*")) {
            val fixture = Fixture(206 to "bytes 1-2/*", 206 to correct).apply {
                bodyFor = { index -> (if (index == 0) "12" else "56").toResponseBody() }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("56", it.body!!.string()) }
            assertEquals(listOf("bytes=1-2", "bytes=1-2"), fixture.requests.map { it.header("Range") })
            assertTrue(fixture.requests.last().cacheControl.noCache)
        }
    }

    @Test fun finalSliceCannotUseTheKnownRecordingLengthAsItsRelativeLength() {
        for (path in listOf("/videoplayback?range=4-19&clen=12",
            "/videoplayback/mime/audio/mp4/range/4-19/clen/12")) {
            val slice = request.newBuilder().url("https://media.example$path").header("Range", "bytes=0-3").build()
            for (correct in listOf("bytes 0-3/8", "bytes 4-7/12")) {
                val fixture = Fixture(206 to "bytes 0-3/12", 206 to correct).apply {
                    bodyFor = { index -> (if (index == 0) "AAAA" else "BBBB").toResponseBody() }
                }
                fixture.client.newCall(slice).execute().use { assertEquals("BBBB", it.body!!.string()) }
                assertTrue(fixture.requests.last().cacheControl.noCache)
            }
        }
    }

    @Test fun finalSliceCannotAcceptTheWholeRecordingAsAShortBody() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-19&clen=12")
            .removeHeader("Range").build()
        for (header in listOf(null, "bytes 0-11/12")) for (chunked in listOf(false, true)) {
            val fixture = Fixture(200 to header, 200 to null).apply {
                bodyFor = { index ->
                    val text = if (index == 0) "AAAABBBBCCCC" else "BBBBCCCC"
                    if (chunked) unknownLengthBody(text) else text.toResponseBody()
                }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("BBBBCCCC", it.body!!.string()) }
            assertTrue(fixture.requests.last().cacheControl.noCache)
        }
    }

    @Test fun unknownTotalDoesNotObscureTheOffsetOfASliceStartingAtZero() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=0-3")
            .header("Range", "bytes=1-2").build()
        val fixture = Fixture(206 to "bytes 1-2/*").apply { bodyFor = { "12".toResponseBody() } }
        fixture.client.newCall(slice).execute().use { assertEquals("12", it.body!!.string()) }
        assertEquals(1, fixture.requests.size)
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

    @Test fun shortFinalSliceWithARedundantWholeBodyHeaderOpensAtTheStart() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=8-15")
            .removeHeader("Range").build()
        val fixture = Fixture(200 to "bytes 0-3/4", 200 to "bytes 0-3/4").apply {
            bodyFor = { "89ab".toResponseBody() }
        }
        fixture.client.newCall(slice).execute().use { assertEquals("89ab", it.body!!.string()) }
        assertEquals(1, fixture.requests.size)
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
        val fixture = Fixture(200 to null).apply { finalUrl = { "https://media.example/authorize" } }
        fixture.client.newCall(slice).execute().use { assertEquals("aaaabbbb", it.body!!.string()) }
    }

    @Test fun aRedirectCannotStoreALaterSliceAtTheStartOfAWholeRecording() {
        val whole = request.newBuilder().removeHeader("Range").build()
        for (reply in listOf(206 to "bytes 4-7/12", 200 to null, 206 to "bytes 0-3/4", 200 to "bytes 0-3/4")) {
            val fixture = Fixture(reply, 200 to null).apply {
                finalUrl = { index -> if (index == 0) "https://media.example/videoplayback?range=4-7" else null }
                bodyFor = { index -> (if (index == 0) "BBBB" else "AAAABBBBCCCC").toResponseBody() }
            }
            fixture.client.newCall(whole).execute().use { assertEquals("AAAABBBBCCCC", it.body!!.string()) }
            assertTrue(fixture.requests.last().cacheControl.noCache)
        }
    }

    @Test fun aWholeRecordingRedirectCanUseTheOriginalUrlLength() {
        for (origin in listOf("/videoplayback?clen=12", "/videoplayback/mime/audio/mp4/clen/12")) {
            val whole = request.newBuilder().url("https://media.example$origin").removeHeader("Range").build()
            val fixture = Fixture(200 to null, 200 to null).apply {
                finalUrl = { "https://media.example/videoplayback?range=0-11&signature=fixture" }
                bodyFor = { "AAAABBBBCCCC".toResponseBody() }
            }
            fixture.client.newCall(whole).execute().use { assertEquals("AAAABBBBCCCC", it.body!!.string()) }
            assertEquals(1, fixture.requests.size)
        }
    }

    @Test fun anOpaqueSignedRedirectCannotReplaceAWholeRecordingWithASlice() {
        val source = request.newBuilder().url("https://media.example/videoplayback?clen=12").build()
        val target = "https://media.example/signed-audio?range=4-11&signature=fixture"
        for (request in listOf(source.newBuilder().removeHeader("Range").build(), source)) {
            val restart = request.header("Range") != null
            val fixture = Fixture((if (restart) 206 to "bytes 4-7/8" else 200 to null),
                (if (restart) 206 to "bytes 4-7/12" else 200 to null)).apply {
                finalUrl = { target }
                bodyFor = { index ->
                    val text = when {
                        index == 0 && restart -> "CCCC"
                        index == 0 -> "BBBBCCCC"
                        restart -> "BBBB"
                        else -> "AAAABBBBCCCC"
                    }
                    text.toResponseBody("audio/mp4".toMediaType())
                }
            }
            fixture.client.newCall(request).execute().use {
                assertEquals(if (restart) "BBBB" else "AAAABBBBCCCC", it.body!!.string())
            }
            assertEquals(listOf(request.header("Range"), request.header("Range")),
                fixture.requests.map { it.header("Range") })
            assertTrue(fixture.requests.last().cacheControl.noCache)
        }
    }

    @Test fun aWholeRecordingRedirectCannotUseAConflictingDeclaredLength() {
        val whole = request.newBuilder().url("https://media.example/videoplayback?clen=12")
            .removeHeader("Range").build()
        val fixture = Fixture(200 to null, 200 to null).apply {
            finalUrl = { i ->
                if (i == 0) "https://media.example/videoplayback?range=0-7&clen=8" else null
            }
            bodyFor = { i -> (if (i == 0) "AAAABBBB" else "AAAABBBBCCCC").toResponseBody() }
        }
        fixture.client.newCall(whole).execute().use { assertEquals("AAAABBBBCCCC", it.body!!.string()) }
        assertTrue(fixture.requests.last().cacheControl.noCache)
    }

    @Test fun aChunkedWholeRecordingRedirectCannotAppendEarlierBytes() {
        val whole = request.newBuilder().url("https://media.example/videoplayback?clen=12")
            .removeHeader("Range").build()
        val fixture = Fixture(200 to null).apply {
            finalUrl = { "https://media.example/videoplayback?range=0-11" }
            bodyFor = { unknownLengthBody("AAAABBBBCCCCAAAA") }
        }
        fixture.client.newCall(whole).execute().use { assertEquals("AAAABBBBCCCC", it.body!!.string()) }
        assertEquals(1, fixture.requests.size)
    }

    @Test fun aRangedWholeRecordingReadOnlyAcceptsProvenCoordinatesAfterARedirectToASlice() {
        val whole = request.newBuilder().header("Range", "bytes=4-7").build()
        val target = "https://media.example/videoplayback?range=4-11"
        for (reply in listOf(206 to "bytes 4-7/8", 200 to null, 206 to "bytes 4-7/*")) {
            val fixture = Fixture(reply, 206 to "bytes 4-7/12").apply {
                finalUrl = { target }
                bodyFor = { index -> (if (index == 0 && reply.first == 200) "BBBBCCCC"
                    else if (index == 0) "CCCC" else "BBBB").toResponseBody() }
            }
            fixture.client.newCall(whole).execute().use { assertEquals("BBBB", it.body!!.string()) }
            assertTrue(fixture.requests.last().cacheControl.noCache)
        }
        // An origin may ignore the redirect's range and serve a provably complete recording.
        val full = Fixture(200 to "bytes 0-11/12").apply {
            finalUrl = { target }
            bodyFor = { "AAAABBBBCCCC".toResponseBody() }
        }
        full.client.newCall(whole).execute().use { assertEquals("AAAABBBBCCCC", it.body!!.string()) }
        assertEquals(1, full.requests.size)
    }

    @Test fun redirectToADifferentSliceStartRetriesBeforeReturningWrongBytes() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .removeHeader("Range").build()
        val fixture = Fixture(200 to null, 200 to null).apply {
            finalUrl = { index -> if (index == 0) "https://media.example/videoplayback?range=8-11" else null }
            bodyFor = { index -> (if (index == 0) "cccc" else "bbbb").toResponseBody() }
        }
        fixture.client.newCall(slice).execute().use { assertEquals("bbbb", it.body!!.string()) }
        assertEquals(listOf(slice.url, slice.url), fixture.requests.map { it.url })
        assertTrue(fixture.requests.last().cacheControl.noCache)
    }

    @Test fun redirectCanSignOrShortenTheSameSlice() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .removeHeader("Range").build()
        for ((target, body) in listOf("4-7" to "bbbb", "4-5" to "bb")) {
            val fixture = Fixture(200 to null).apply {
                finalUrl = { "https://media.example/videoplayback?range=$target&signature=fixture" }
                bodyFor = { body.toResponseBody() }
            }
            fixture.client.newCall(slice).execute().use { assertEquals(body, it.body!!.string()) }
            assertEquals(1, fixture.requests.size)
        }
    }

    @Test fun sameStartRedirectBoundsHeaderlessResponsesToTheSmallerSlice() {
        for ((original, target) in listOf("4-7" to "4-5", "4-5" to "4-7")) {
            val slice = request.newBuilder().url("https://media.example/videoplayback?range=$original")
                .removeHeader("Range").build()
            val fixture = Fixture(200 to null, 200 to null).apply {
                finalUrl = { "https://media.example/videoplayback?range=$target" }
                bodyFor = { index -> (if (index == 0) "0123456789ab" else "45").toResponseBody() }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("45", it.body!!.string()) }
            assertTrue(fixture.requests.last().cacheControl.noCache)
        }
    }

    @Test fun shortenedRedirectStillValidatesRelativeAndAbsoluteResumeOffsets() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .header("Range", "bytes=1-").build()
        for (correct in listOf("bytes 1-1/2", "bytes 5-5/*")) {
            val fixture = Fixture(206 to "bytes 1-1/*", 206 to correct).apply {
                finalUrl = { "https://media.example/videoplayback?range=4-5" }
                bodyFor = { index -> (if (index == 0) "1" else "5").toResponseBody() }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("5", it.body!!.string()) }
            assertEquals(listOf("bytes=1-", "bytes=1-"), fixture.requests.map { it.header("Range") })
            assertTrue(fixture.requests.last().cacheControl.noCache)
        }
    }

    @Test fun shortenedRedirectCanReturnItsCompleteSliceInEitherCoordinateSystem() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .removeHeader("Range").build()
        for (code in listOf(200, 206)) for (header in listOf("bytes 0-1/2", "bytes 4-5/6")) {
            val fixture = Fixture(code to header).apply {
                finalUrl = { "https://media.example/videoplayback?range=4-5" }
                bodyFor = { "45".toResponseBody() }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("45", it.body!!.string()) }
            assertEquals(1, fixture.requests.size)
        }
    }

    @Test fun aNarrowedRedirectCannotEndPlaybackWhileMoreRequestedBytesExist() {
        for ((code, nestedRange) in listOf(200 to null, 206 to null, 200 to "bytes=1-", 206 to "bytes=1-2")) {
            val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
                .removeHeader("Range").apply { nestedRange?.let { header("Range", it) } }.build()
            val partial = code == 206 && nestedRange != null
            val stale = if (partial) "bytes 5-5/12" else "bytes 4-5/12"
            val corrected = if (partial) "bytes 5-6/12" else "bytes 4-7/12"
            val shortBody = if (partial) "5" else "45"
            val completeBody = if (partial) "56" else "4567"
            val fixture = Fixture(code to stale, code to corrected).apply {
                finalUrl = { index -> if (index == 0) "https://media.example/videoplayback?range=4-5" else null }
                bodyFor = { index -> (if (index == 0) shortBody else completeBody).toResponseBody() }
            }
            fixture.client.newCall(slice).execute().use { assertEquals(completeBody, it.body!!.string()) }
            assertTrue(fixture.requests.last().cacheControl.noCache)
        }
    }

    @Test fun narrowedRedirectCanFinishAFiniteReadEvenWithMoreBytesInTheRecording() {
        for (code in listOf(200, 206)) {
            val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
                .header("Range", "bytes=1-1").build()
            val reply = if (code == 200) "45" else "5"
            val fixture = Fixture(code to if (code == 200) "bytes 4-5/12" else "bytes 5-5/12").apply {
                finalUrl = { "https://media.example/videoplayback?range=4-5" }
                bodyFor = { reply.toResponseBody() }
            }
            fixture.client.newCall(slice).execute().use { assertEquals(reply, it.body!!.string()) }
            assertEquals(1, fixture.requests.size)
        }
    }

    @Test fun signedRedirectCannotTruncateTheKnownOriginalSlice() {
        for ((range, correctedRange, correctBody) in listOf(
            Triple("bytes=1-", "bytes 5-7/12", "567"),
            Triple("bytes=1-2", "bytes 5-6/*", "56"),
        )) {
            val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7&clen=12")
                .header("Range", range).build()
            for (stale in listOf("bytes 5-5/*", "bytes 5-5/6", "bytes 1-1/2")) {
                val fixture = Fixture(206 to stale, 206 to correctedRange).apply {
                    finalUrl = { i -> "https://companion.example/signed-audio?range=4-${if (i == 0) 5 else 7}" }
                    bodyFor = { i -> (if (i == 0) "5" else correctBody).toResponseBody() }
                }
                fixture.client.newCall(slice).execute().use { assertEquals(stale, correctBody, it.body!!.string()) }
                assertEquals(listOf(slice.url, slice.url), fixture.requests.map { it.url })
                assertEquals(listOf(range, range), fixture.requests.map { it.header("Range") })
                assertEquals(listOf(false, true), fixture.requests.map { it.cacheControl.noCache })
            }
        }
    }

    @Test fun signedRedirectCanCompleteAKnownFinalSliceOrAFiniteRead() {
        for ((length, range) in listOf(6 to "bytes=1-", 12 to "bytes=1-1")) {
            val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7&clen=$length")
                .header("Range", range).build()
            for (header in listOf("bytes 5-5/*", "bytes 5-5/$length", "bytes 1-1/2")) {
                val fixture = Fixture(206 to header).apply {
                    finalUrl = { "https://companion.example/signed-audio?range=4-5" }
                    bodyFor = { "5".toResponseBody() }
                }
                fixture.client.newCall(slice).execute().use { assertEquals(header, "5", it.body!!.string()) }
                assertEquals(1, fixture.requests.size)
            }
        }
    }

    @Test fun finiteRangeWithinBothSlicesAcceptsTheFinalResourceLength() {
        for ((original, destination, total) in listOf(Triple("4-5", "4-7", 4), Triple("4-7", "4-5", 2))) {
            val slice = request.newBuilder().url("https://media.example/videoplayback?range=$original")
                .header("Range", "bytes=1-1").build()
            val reply = 206 to "bytes 1-1/$total"
            val fixture = Fixture(reply, reply).apply {
                finalUrl = { "https://media.example/videoplayback?range=$destination" }
                bodyFor = { "5".toResponseBody() }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("5", it.body!!.string()) }
            assertEquals(1, fixture.requests.size)
        }
    }

    @Test fun narrowedRedirectCannotUseTheLargerOriginalSizeAsItsRelativeTotal() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .header("Range", "bytes=1-1").build()
        val fixture = Fixture(206 to "bytes 1-1/4", 206 to "bytes 1-1/2").apply {
            finalUrl = { "https://media.example/videoplayback?range=4-5" }
            bodyFor = { index -> (if (index == 0) "1" else "5").toResponseBody() }
        }
        fixture.client.newCall(slice).execute().use { assertEquals("5", it.body!!.string()) }
        assertTrue(fixture.requests.last().cacheControl.noCache)
    }

    @Test fun widerRedirectStillRejectsARelativeOffsetThatCouldReferToTheWholeRecording() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-5")
            .header("Range", "bytes=1-1").build()
        val fixture = Fixture(206 to "bytes 1-1/12", 206 to "bytes 5-5/12").apply {
            finalUrl = { "https://media.example/videoplayback?range=4-15" }
            bodyFor = { index -> (if (index == 0) "1" else "5").toResponseBody() }
        }
        fixture.client.newCall(slice).execute().use { assertEquals("5", it.body!!.string()) }
        assertTrue(fixture.requests.last().cacheControl.noCache)
    }

    @Test fun widerRedirectCannotExtendAResumedClosedRangePastTheOriginalSlice() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-5")
            .header("Range", "bytes=1-3").build()
        val fixture = Fixture(206 to "bytes 1-3/4", 206 to "bytes 5-5/12").apply {
            finalUrl = { "https://media.example/videoplayback?range=4-7" }
            bodyFor = { index -> (if (index == 0) "567" else "5").toResponseBody() }
        }
        fixture.client.newCall(slice).execute().use { assertEquals("5", it.body!!.string()) }
        assertEquals(listOf("bytes=1-3", "bytes=1-3"), fixture.requests.map { it.header("Range") })
        assertTrue(fixture.requests.last().cacheControl.noCache)
    }

    @Test fun resumedSliceRetainsItsCoordinatesAcrossAnOpaqueHttpRedirect() {
        ServerSocket(0, 4, InetAddress.getByName("127.0.0.1")).use { listener ->
            listener.soTimeout = 5000
            val executor = Executors.newSingleThreadExecutor()
            val served = executor.submit<List<List<String>>> {
                List(4) {
                    listener.accept().use { socket ->
                        socket.soTimeout = 5000
                        val reader = socket.getInputStream().bufferedReader()
                        val line = reader.readLine()
                        val headers = generateSequence { reader.readLine()?.takeIf(String::isNotEmpty) }.toList()
                        val retry = headers.any { it.equals("Cache-Control: no-cache", ignoreCase = true) }
                        val response = if (line.startsWith("GET /videoplayback?")) {
                            "HTTP/1.1 302 Found\r\nLocation: /signed-audio?signature=fixture\r\n" +
                                "Content-Length: 0\r\nConnection: close\r\n\r\n"
                        } else {
                            val range = if (retry) "bytes 5-6/*" else "bytes 1-2/*"
                            val body = if (retry) "56" else "12"
                            "HTTP/1.1 206 Partial Content\r\nContent-Range: $range\r\n" +
                                "Content-Length: 2\r\nConnection: close\r\n\r\n$body"
                        }
                        socket.getOutputStream().write(response.toByteArray())
                        headers
                    }
                }
            }
            val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
                .callTimeout(5, TimeUnit.SECONDS).build()
            try {
                val slice = request.newBuilder().url("http://127.0.0.1:${listener.localPort}/videoplayback?range=4-7")
                    .header("Range", "bytes=1-2").build()
                client.newCall(slice).execute().use { assertEquals("56", it.body!!.string()) }
                val requests = served.get(5, TimeUnit.SECONDS)
                assertTrue(requests.all { headers -> headers.any { it.equals("Range: bytes=1-2", true) } })
                assertEquals(listOf(false, false, true, true), requests.map { headers ->
                    headers.any { it.equals("Cache-Control: no-cache", true) }
                })
            } finally {
                client.connectionPool.evictAll()
                executor.shutdownNow()
            }
        }
    }

    @Test fun opaqueRedirectDoesNotAdmitEarlierBytesWithTheFullRecordingSize() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .header("Range", "bytes=1-2").build()
        val fixture = Fixture(206 to "bytes 1-2/12", 206 to "bytes 1-2/4").apply {
            finalUrl = { "https://media.example/signed-audio?signature=fixture" }
            bodyFor = { index -> (if (index == 0) "12" else "56").toResponseBody() }
        }
        fixture.client.newCall(slice).execute().use { assertEquals("56", it.body!!.string()) }
        assertTrue(fixture.requests.last().cacheControl.noCache)
    }

    @Test fun signedRedirectRetainsTheOriginalSliceCoordinatesOnResume() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7&clen=12")
            .header("Range", "bytes=1-2").build()
        for (total in listOf("12", "*")) {
            val fixture = Fixture(206 to "bytes 1-2/$total", 206 to "bytes 5-6/12").apply {
                finalUrl = { "https://companion.example/signed-audio?range=4-7&clen=12&ticket=fixture" }
                bodyFor = { i -> (if (i == 0) "12" else "56").toResponseBody() }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("56", it.body!!.string()) }
            assertEquals(listOf(slice.url, slice.url), fixture.requests.map { it.url })
            assertEquals(listOf("bytes=1-2", "bytes=1-2"), fixture.requests.map { it.header("Range") })
            assertEquals(listOf(false, true), fixture.requests.map { it.cacheControl.noCache })
        }
    }

    @Test fun signedRedirectCannotReplaceASliceWithAHeaderlessWholeBody() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7&clen=12")
            .header("Range", "bytes=1-2").build()
        for (chunked in listOf(false, true)) {
            val fixture = Fixture(200 to null, 200 to null).apply {
                finalUrl = { "https://companion.example/signed-audio?range=4-7&clen=12&ticket=fixture" }
                bodyFor = { i ->
                    val payload = if (i == 0) "0123456789ab" else "4567"
                    if (chunked) unknownLengthBody(payload, "audio/mp4") else payload.toResponseBody("audio/mp4".toMediaType())
                }
            }
            fixture.client.newCall(slice).execute().use {
                val source = it.body!!.source()
                source.skip(1)
                assertEquals("56", source.readUtf8(2))
            }
            assertEquals(listOf("bytes=1-2", "bytes=1-2"), fixture.requests.map { it.header("Range") })
            assertEquals(listOf(false, true), fixture.requests.map { it.cacheControl.noCache })
        }
    }

    @Test fun aSameStartSignedRedirectRevalidatesAConflictingRecordingLength() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7&clen=12")
            .header("Range", "bytes=1-2").build()
        val fixture = Fixture(200 to null, 200 to null).apply {
            finalUrl = { i -> "https://companion.example/signed-audio?range=4-7&clen=${if (i == 0) 16 else 12}" }
            bodyFor = { i -> (if (i == 0) "89ab" else "4567").toResponseBody() }
        }
        fixture.client.newCall(slice).execute().use { assertEquals("4567", it.body!!.string()) }
        assertEquals(listOf(false, true), fixture.requests.map { it.cacheControl.noCache })
    }

    @Test fun opaqueRedirectReturningTheWholeRecordingCannotReplaceASlice() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .header("Range", "bytes=1-2").build()
        for (header in listOf(null, "bytes 0-11/12")) for (chunked in listOf(false, true)) {
            val fixture = Fixture(200 to header, 200 to "bytes 4-7/12").apply {
                finalUrl = { "https://media.example/signed-audio?ticket=fixture" }
                bodyFor = { index ->
                    val payload = if (index == 0) "0123456789ab" else "4567"
                    if (chunked) unknownLengthBody(payload, "audio/mp4") else payload.toResponseBody("audio/mp4".toMediaType())
                }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("4567", it.body!!.string()) }
            assertEquals(listOf("bytes=1-2", "bytes=1-2"), fixture.requests.map { it.header("Range") })
            assertTrue(fixture.requests.last().cacheControl.noCache)
        }
    }

    @Test fun opaqueRedirectWithoutMediaTypeCannotReplayTheOpening() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .removeHeader("Range").build()
        for (type in listOf(null, "application/binary")) for (chunked in listOf(false, true)) {
            val fixture = Fixture(200 to null, 200 to null).apply {
                finalUrl = { "https://media.example/signed-audio?ticket=fixture" }
                bodyFor = { index ->
                    val text = if (index == 0) "AAAABBBB" else "BBBB"
                    if (chunked) unknownLengthBody(text, type) else text.toResponseBody(type?.toMediaType())
                }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("BBBB", it.body!!.string()) }
            assertTrue(fixture.requests.last().cacheControl.noCache)
        }
    }

    @Test fun firstReadOfAnOpaqueSliceChecksTheMediaBodyAndKeepsNonMediaHandoffs() {
        val wholeSlice = request.newBuilder().url("https://media.example/videoplayback?range=8-15")
            .removeHeader("Range").build()
        val media = Fixture(200 to null, 200 to null).apply {
            finalUrl = { "https://media.example/videoplayback?ticket=fixture" }
            bodyFor = { index -> (if (index == 0) "0123456789ab" else "89ab").toResponseBody() }
        }
        media.client.newCall(wholeSlice).execute().use { assertEquals("89ab", it.body!!.string()) }
        assertTrue(media.requests.last().cacheControl.noCache)

        for (target in listOf("/authorize", "/signed-audio?sq=2", "/continue", "/signed-audio?range=8-15")) {
            val handoff = Fixture(200 to null).apply {
                finalUrl = { "https://media.example$target" }
                bodyFor = { "handoff document".toResponseBody("text/html".toMediaType()) }
            }
            handoff.client.newCall(wholeSlice).execute().use { assertEquals("handoff document", it.body!!.string()) }
            assertEquals(1, handoff.requests.size)
        }
    }

    @Test fun opaqueAccountAndExplicitlySegmentedRedirectsKeepTheirOwnCoordinates() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=4-7")
            .header("Range", "bytes=1-2").build()
        for (destination in listOf(
            "/authorize",
            "/authorize?range=4-7",
            "/signed-audio?sq=2",
            "/signed-audio?range=4-7&sq=2",
            "/signed-audio?range=8-11",
        )) {
            val fixture = Fixture(206 to "bytes 1-2/*").apply {
                finalUrl = { "https://media.example$destination" }
                bodyFor = { "12".toResponseBody() }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("12", it.body!!.string()) }
            assertEquals(1, fixture.requests.size)
        }
    }

    @Test fun laterChunkedSliceNeverReplaysTheOpeningWhenTheOriginIgnoresItsRange() {
        for (size in listOf(65537, 128 * 1024)) {
            val slice = request.newBuilder().url("https://media.example/videoplayback?range=$size-${2 * size - 1}")
                .removeHeader("Range").build()
            val opening = "a".repeat(size)
            val later = "b".repeat(size)
            val fixture = Fixture(200 to null, 200 to null).apply {
                bodyFor = { index -> unknownLengthBody(if (index == 0) opening + later else later) }
            }
            fixture.client.newCall(slice).execute().use {
                val bytes = it.body!!.source()
                assertEquals('b'.code, bytes.readByte().toInt())
                assertEquals(later.drop(1), bytes.readUtf8())
            }
            assertEquals(listOf(slice.url, slice.url), fixture.requests.map { it.url })
            assertEquals(listOf(false, true), fixture.requests.map { it.cacheControl.noCache })
            fixture.requests.clear()
            fixture.bodyFor = { unknownLengthBody(opening + later) }
            assertThrows(InvalidMediaRangeResponse::class.java) { fixture.client.newCall(slice).execute().close() }
            assertEquals(2, fixture.requests.size)
        }
    }

    @Test fun largeChunkedSliceKeepsItsShortFinalBody() {
        val data = "b".repeat(100 * 1024)
        for (last in listOf(131171L, Long.MAX_VALUE)) {
            val slice = request.newBuilder().url("https://media.example/videoplayback?range=100-$last")
                .removeHeader("Range").build()
            val chunked = Fixture(200 to null).apply { bodyFor = { unknownLengthBody(data) } }
            chunked.client.newCall(slice).execute().use { assertEquals(data, it.body!!.string()) }
            assertEquals(1, chunked.requests.size)
        }
    }

    @Test fun scratchAllocationFailureRetriesWithoutChangingTheRequestedSlice() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=100-131171")
            .removeHeader("Range").build()
        val data = "b".repeat(128 * 1024)
        var attempts = 0
        val noScratch = MediaRangeResponseGuard {
            attempts++
            throw IOException("No space in scratch directory")
        }
        val fixture = Fixture(200 to null, 206 to "bytes 100-131171/200000", guard = noScratch).apply {
            bodyFor = { i -> if (i == 0) unknownLengthBody(data) else data.toResponseBody() }
        }
        fixture.client.newCall(slice).execute().use { assertEquals(data, it.body!!.string()) }
        assertEquals(1, attempts)
        assertEquals(listOf(slice.url, slice.url), fixture.requests.map { it.url })
        assertTrue(fixture.requests.last().cacheControl.noCache)
    }

    @Test fun aMediaReadFailureWhileSpoolingRemainsAReadFailure() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=100-131171")
            .removeHeader("Range").build()
        val droppedConnection = IOException("Connection lost")
        var startedSpooling = false
        val guard = MediaRangeResponseGuard {
            File.createTempFile("videre-range-fixture-", ".tmp").also { startedSpooling = true }
        }
        val fixture = Fixture(200 to null, guard = guard).apply {
            bodyFor = {
                unknownLengthBody("b".repeat(128 * 1024)) {
                    if (startedSpooling) throw droppedConnection
                }
            }
        }
        val error = assertThrows(IOException::class.java) { fixture.client.newCall(slice).execute().close() }
        assertSame(droppedConnection, error)
        assertTrue(startedSpooling)
        assertEquals(1, fixture.requests.size)
    }

    @Test fun oversizedUnprovenStreamRetriesForAProvedResponse() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=1-${Long.MAX_VALUE}")
            .removeHeader("Range").build()
        val oversized = File.createTempFile("range-fixture-", ".media")
        try {
            RandomAccessFile(oversized, "rw").use { it.setLength(64L * 1024 * 1024 + 1) }
            val fixture = Fixture(200 to null, 206 to "bytes 1-4/5").apply {
                bodyFor = { index ->
                    if (index == 0) oversized.source().buffer().asResponseBody(null, -1)
                    else "1234".toResponseBody()
                }
            }
            fixture.client.newCall(slice).execute().use { assertEquals("1234", it.body!!.string()) }
            assertTrue(fixture.requests.last().cacheControl.noCache)
        } finally {
            oversized.delete()
        }
    }

    @Test fun largeProvedSlicesStreamWithoutEagerlyReadingTheBody() {
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=100-131171")
            .removeHeader("Range").build()
        val data = "b".repeat(128 * 1024)
        var reads = 0
        val chunked = Fixture(206 to "bytes 100-131171/200000").apply {
            bodyFor = { unknownLengthBody(data) { reads++ } }
        }
        chunked.client.newCall(slice).execute().use {
            assertEquals(0, reads)
            assertEquals(data, it.body!!.string())
        }
        val oversized = Fixture(200 to null, 200 to null).apply { bodyFor = { (data + "b").toResponseBody() } }
        assertThrows(IOException::class.java) { oversized.client.newCall(slice).execute().close() }
    }

    @Test fun largeZeroOffsetSliceStreamsOnlyItsPrefixAndAllowsShortFinalBodies() {
        val size = 128 * 1024
        val slice = request.newBuilder().url("https://media.example/videoplayback?range=0-${size - 1}")
            .removeHeader("Range").build()
        val prefix = "a".repeat(size)
        for (payload in listOf(prefix + "b", prefix.dropLast(1))) {
            var reads = 0
            val fixture = Fixture(200 to null).apply { bodyFor = { unknownLengthBody(payload) { reads++ } } }
            fixture.client.newCall(slice).execute().use {
                assertEquals(0, reads)
                assertEquals(payload.take(size), it.body!!.string())
            }
        }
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

    private fun unknownLengthBody(value: String, type: String? = null, onRead: () -> Unit = {}) = object : ResponseBody() {
        private val buffer = object : ForwardingSource(Buffer().writeUtf8(value)) {
            override fun read(sink: Buffer, byteCount: Long): Long {
                onRead()
                return super.read(sink, byteCount)
            }
        }.buffer()
        override fun contentType() = type?.toMediaType()
        override fun contentLength() = -1L
        override fun source() = buffer
    }
}
