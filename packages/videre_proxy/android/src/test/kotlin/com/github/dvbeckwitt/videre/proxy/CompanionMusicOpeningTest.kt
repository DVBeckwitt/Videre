package com.github.dvbeckwitt.videre.proxy

import java.io.EOFException
import java.io.IOException
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.ByteString.Companion.encodeUtf8
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class CompanionMusicOpeningTest {
    private val frontend = "https://opening.example"
    private val companion = "https://opening-media.example:8443"
    private val source = "$frontend/videoplayback?id=fixture"
    private val target = "$companion/videoplayback?id=fixture"
    private val context = "v1.88112233-4455-5111-8111-111111111111.${frontend.encodeUtf8().base64Url()}"
    private val approved = mapOf("origin" to frontend, "origins" to listOf(companion), "gatewayContext" to context)
    private val grant = MediaCompanions.parse(approved, source)
    private val bytes = ByteArray(300 * 1024) { (it % 251).toByte() }

    private fun media(request: Request, code: Int = 200, bytes: ByteArray = this.bytes,
                      declared: Int = bytes.size, configure: Response.Builder.() -> Unit = {}): Response =
        Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(code).message("fixture")
            .header("Content-Length", declared.toString())
            .body(bytes.toResponseBody("audio/mp4".toMediaType())).apply(configure).build()

    private fun openingRequest(): Request =
        Request.Builder().url(source).header("Range", "bytes=0-").header("Cookie", "fixture")
            .header("Authorization", "fixture").header("X-Instance-Custom", "fixture")
            .tag(SelectedOriginScope::class.java, SelectedOriginScope(grant.origin, media = true, companions = grant))
            .tag(SourceHeaderScope::class.java, SourceHeaderScope(grant.origin, setOf("X-Instance-Custom")))
            .tag(MusicOpeningRequest::class.java, MusicOpeningRequest(1, companionRedirect = true) { true })
            .tag(MediaCallScope::class.java, MediaCallScope)
            .build()

    private fun client(respond: (Request) -> Response): OkHttpClient = OkHttpClient.Builder().followRedirects(false)
        .addInterceptor(MediaRangeResponseGuard { error("Opening attempted to spool.") })
        .addInterceptor(CompanionMusicOpeningRedirect())
        .addInterceptor { chain ->
            val request = chain.request()
            request.tag(MusicOpeningRequest::class.java)?.beginExchange(request.url)
            respond(request)
        }.build()

    @Test fun aCompanionOpeningCannotUseItsSecondExchangeBeforeRedirectAdmission() {
        val request = openingRequest()
        val opening = checkNotNull(request.tag(MusicOpeningRequest::class.java))
        opening.beginExchange(request.url)
        assertThrows(IOException::class.java) { opening.beginExchange(request.url) }
    }

    @Test fun anApprovedHopKeepsTheOpenEndedRangeAndReadsOnlyTheFirst256KiBUntilClaim() {
        for (status in listOf(200, 206)) {
            val calls = mutableListOf<Request>()
            val client = client { request ->
                calls += request
                if (calls.size == 1) media(request, code = 307) { header("Location", target) }
                else media(request, code = status) {
                    if (status == 206) header("Content-Range", "bytes 0-${bytes.size - 1}/${bytes.size}")
                }
            }
            client.newCall(openingRequest()).execute().use { response ->
                assertEquals(listOf(source, target), calls.map { it.url.toString() })
                val foreign = calls.last()
                assertEquals("bytes=0-", foreign.header("Range"))
                assertEquals("identity", foreign.header("Accept-Encoding"))
                assertNull(foreign.header("Cookie"))
                assertNull(foreign.header("Authorization"))
                assertNull(foreign.header("X-Instance-Custom"))
                val prefix = readCompanionMusicPrefix(response, grant, bytes.size.toLong()) {}
                val firstTail = checkNotNull(response.body).source().readByte()
                assertArrayEquals(bytes.copyOf(262144), prefix)
                assertEquals(bytes[262144], firstTail)
                assertEquals(2, calls.size)
            }
        }
    }

    @Test fun rejectsUnapprovedRedirectsBeforeASecondRequest() {
        for (destination in listOf("https://foreign.example/videoplayback", "${frontend}/videoplayback",
            "${companion}/auth/videoplayback", "$target&range=1-9999", "http://opening-media.example:8443/videoplayback")) {
            var calls = 0
            val client = client { request -> calls++; media(request, code = 307) { header("Location", destination) } }
            assertThrows(SelectedOriginBlocked::class.java) { client.newCall(openingRequest()).execute() }
            assertEquals(destination, 1, calls)
        }
    }

    @Test fun aSecondRedirectAndRateLimitsNeverStartAnotherRequest() {
        var calls = 0
        val redirecting = client { request -> calls++; media(request, code = 307) { header("Location", target) } }
        redirecting.newCall(openingRequest()).execute().use { response ->
            assertNull(readCompanionMusicPrefix(response, grant, bytes.size.toLong()) {})
            assertEquals(2, calls)
        }
        calls = 0
        val frontendLimited = client { request -> calls++; media(request, code = 429) { header("Retry-After", "9") } }
        frontendLimited.newCall(openingRequest()).execute().use { response ->
            val error = assertThrows(CompanionMusicOpeningCooldown::class.java) {
                readCompanionMusicPrefix(response, grant, bytes.size.toLong()) {}
            }
            assertEquals(9000L, NativeHttpRetryPolicy.retryAfterMillis(error))
            assertEquals(1, calls)
        }
        calls = 0
        val edgeTarget = "https://opening-rate-limit.example:8443/videoplayback?id=fixture"
        val edgeGrant = MediaCompanions.parse(approved + ("origins" to listOf("https://opening-rate-limit.example:8443")), source)
        fun edgeRequest() = openingRequest().newBuilder()
            .tag(SelectedOriginScope::class.java, SelectedOriginScope(edgeGrant.origin, media = true, companions = edgeGrant))
            .build()
        val limited = client { request ->
            calls++
            if (request.url.toString() == source) media(request, code = 307) { header("Location", edgeTarget) }
            else media(request, code = 429) { header("Retry-After", "9") }
        }
        limited.newCall(edgeRequest()).execute().use { response ->
            assertNull(readCompanionMusicPrefix(response, edgeGrant, bytes.size.toLong()) {})
            assertEquals(2, calls)
        }
        assertThrows(CompanionMusicEdgeCoolingDown::class.java) { limited.newCall(edgeRequest()).execute() }
        assertEquals(3, calls)
    }

    @Test fun uncertainAndTruncatedBodiesCannotSupplyAPrefix() {
        val request = Request.Builder().url(target).build()
        for (response in listOf(media(request, code = 206), media(request, declared = bytes.size + 1),
            media(request) { header("Icy-MetaInt", "4096") },
            media(request) { header("Content-Encoding", "gzip") },
            media(request) { removeHeader("Content-Length") })) {
            response.use { assertNull(readCompanionMusicPrefix(it, grant, bytes.size.toLong()) {}) }
        }
        // Advertise the same full representation but stop its body mid-prefix.
        val underlying = bytes.copyOf(8192).toResponseBody("audio/mp4".toMediaType())
        media(request).newBuilder().body(object : okhttp3.ResponseBody() {
            override fun contentType() = underlying.contentType()
            override fun contentLength() = bytes.size.toLong()
            override fun source() = underlying.source()
        }).build().use {
            assertThrows(EOFException::class.java) { readCompanionMusicPrefix(it, grant, bytes.size.toLong()) {} }
        }
    }

    @Test fun onlyAComplete206CanProvideTheSameResponse() {
        val request = Request.Builder().url(target).build()
        val complete = bytes.copyOf(8192)
        val length = complete.size
        media(request, code = 206, declared = length, bytes = complete) {
            header("Content-Range", "bytes 0-${length - 1}/$length")
        }.use { assertArrayEquals(complete, readCompanionMusicPrefix(it, grant, length.toLong()) {}) }
        media(request, code = 206, declared = length, bytes = complete) {
            header("Content-Range", "bytes 0-${length - 1}/${length + 1}")
        }.use { assertNull(readCompanionMusicPrefix(it, grant, length.toLong()) {}) }
        val partial = bytes.copyOf(262144)
        media(request, code = 206, bytes = partial) {
            header("Content-Range", "bytes 0-${partial.size - 1}/${bytes.size}")
        }.use { assertNull(readCompanionMusicPrefix(it, grant, bytes.size.toLong()) {}) }
    }

    @Test fun readyLeaseIsExactAndSingleUseAndDroppingAnOfferCancelsIt() {
        val owner = MusicOpeningWorker()
        val warm = MusicOpeningRequest(11, companionRedirect = true) { true }
        val identity = CompanionMusicOpeningIdentity("fixture-profile", source, "rendition+session", bytes.size.toLong())
        val request = Request.Builder().url(target).build()
        val offer = CompanionMusicOpenings.Offer(owner, warm, identity, grant) {}
        CompanionMusicOpenings.begin(offer)
        try {
            assertTrue(CompanionMusicOpenings.complete(offer, media(request), byteArrayOf(0)))
            assertNull(CompanionMusicOpenings.take(warm.id + 1, identity, grant))
            assertNull(CompanionMusicOpenings.take(warm.id, identity.copy(rendition = "different"), grant))
            val exact = CompanionMusicOpenings.take(warm.id, identity, grant)
            assertNotNull(exact)
            exact?.close()
            assertNull(CompanionMusicOpenings.take(warm.id, identity, grant))
            assertFalse(warm.cancelled)
        } finally {
            CompanionMusicOpenings.discard(offer)
        }

        val pending = MusicOpeningRequest(12, companionRedirect = true) { true }
        val next = CompanionMusicOpenings.Offer(owner, pending, identity, grant) { throw IOException("Revoked") }
        CompanionMusicOpenings.begin(next)
        try {
            assertTrue(CompanionMusicOpenings.complete(next, media(request), byteArrayOf(0)))
            assertNull(CompanionMusicOpenings.take(pending.id, identity, grant))
            assertTrue(pending.cancelled)
        } finally {
            CompanionMusicOpenings.discard(next)
        }
    }

    @Test fun foregroundClaimAllowsOnlyMedia3sStandardMetadataPreference() {
        assertTrue(companionOpeningDataSpecHeaders(emptyMap()))
        assertTrue(companionOpeningDataSpecHeaders(mapOf("Icy-MetaData" to "1")))
        assertFalse(companionOpeningDataSpecHeaders(mapOf("Icy-MetaData" to "0")))
        assertFalse(companionOpeningDataSpecHeaders(mapOf("Icy-MetaData" to "1", "Range" to "bytes=0-")))
    }
}
