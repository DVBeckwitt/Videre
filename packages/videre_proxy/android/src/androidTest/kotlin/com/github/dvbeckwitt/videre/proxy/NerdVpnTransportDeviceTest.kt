package com.github.dvbeckwitt.videre.proxy

import android.content.Context
import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.PlaybackException
import androidx.media3.datasource.DataSourceException
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource.HttpDataSourceException
import androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.source.LoadEventInfo
import androidx.media3.exoplayer.source.MediaLoadData
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy.FallbackOptions
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy.LoadErrorInfo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.net.SocketTimeoutException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.TimeUnit
import okhttp3.Call
import okhttp3.Connection
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.ByteString.Companion.encodeUtf8
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Real encrypted access store and native interceptors with fixture responses.
 * The terminal chain never creates a socket or contacts the public instance. */
@RunWith(AndroidJUnit4::class)
class NerdVpnTransportDeviceTest {
    private val target = InstrumentationRegistry.getInstrumentation().targetContext
    private val origin = "https://invidious.nerdvpn.de".toHttpUrl()
    private val account = GatewayContext("0247ed8b-e84e-5b9e-9ab6-aa534f64c033", origin)
    private val marker = "v1.${account.key}.${"https://invidious.nerdvpn.de".encodeUtf8().base64Url()}"
    private val fixtureKey = "nvpn_" + "N".repeat(32)
    private val rotatedKey = "nvpn_" + "R".repeat(32)
    private val preferences = target.getSharedPreferences(NERDVPN_PREFERENCES, Context.MODE_PRIVATE)
    private val preferenceName = "account_${account.key}"
    private var previousRecord: String? = null
    private var previousSessions: GatewayCookieAccess? = null

    @Before fun initializeFixture() {
        previousRecord = preferences.getString(preferenceName, null)
        previousSessions = GatewayCookieAccessRegistry.provider
        GatewayCookieAccessRegistry.provider = EmptySessions
        NerdVpnAccess.initialize(target)
        NerdVpnAccess.clear(account)
        NerdVpnAccess.setKey(account, fixtureKey)
    }

    @After fun restoreFixture() {
        GatewayCookieAccessRegistry.provider = previousSessions
        val edit = preferences.edit()
        if (previousRecord == null) edit.remove(preferenceName)
        else edit.putString(preferenceName, previousRecord)
        assertTrue(edit.commit())
    }

    @Test fun nativeRequestsInjectStoredKeyOnlyOnApprovedOriginAndRemoveInternalMarker() {
        var sent: Request? = null
        val original = request().newBuilder().header(GATEWAY_CONTEXT_HEADER, marker).build()
        GatewayTransportInterceptor().intercept(TestChain(original) {
            sent = it
            response(it, 200)
        }).close()
        assertEquals(fixtureKey, sent!!.header(NERDVPN_KEY_HEADER))
        assertNull(sent!!.header(GATEWAY_CONTEXT_HEADER))

        val external = prepareGatewayRequest(Request.Builder()
            .url("https://cdn.example/segment.ts").header(GATEWAY_CONTEXT_HEADER, marker).build())
        GatewayTransportInterceptor().intercept(TestChain(external) {
            sent = it
            response(it, 200)
        }).close()
        assertNull(sent!!.header(NERDVPN_KEY_HEADER))
        assertNull(sent!!.header(GATEWAY_CONTEXT_HEADER))

        NerdVpnAccess.clear(account)
        val stale = original.newBuilder().header(NERDVPN_KEY_HEADER, fixtureKey).build()
        assertThrows(NerdVpnAccessRequired::class.java) {
            GatewayTransportInterceptor().intercept(TestChain(stale) {
                error("A stale manual header must not revive a cleared account")
            })
        }
    }

    @Test fun staleReadFailureReusesRotatedKeyAndRetriesOnce() {
        val sent = mutableListOf<Request>()
        runInterceptors(request()) {
            sent.add(it)
            if (sent.size == 1) {
                rotateKeyForCurrentIdentity()
                response(it, 401, "invalid_credentials")
            } else response(it, 200)
        }.use { assertEquals(200, it.code) }
        assertEquals(2, sent.size)
        assertEquals(fixtureKey, sent.first().header(NERDVPN_KEY_HEADER))
        assertEquals(rotatedKey, sent.last().header(NERDVPN_KEY_HEADER))
        assertEquals("ready", NerdVpnAccess.status(account)["state"])
    }

    @Test fun writeFailureUpdatesAccessButNeverReplaysTheWrite() {
        var sent = 0
        runInterceptors(request().newBuilder().post("{}".toRequestBody("application/json".toMediaType())).build()) {
            sent++
            rotateKeyForCurrentIdentity()
            response(it, 401, "invalid_credentials")
        }.use { assertEquals(401, it.code) }
        assertEquals(1, sent)
        assertEquals(rotatedKey, NerdVpnAccess.resolve(account, origin.resolve("/api/v1/stats")!!).apiKey)
    }

    @Test fun repeatedReadKeyFailureStopsAndRequestsSignIn() {
        var sent = 0
        val exception = assertThrows(NerdVpnAccessRequired::class.java) {
            runInterceptors(request()) {
                sent++
                if (sent == 1) rotateKeyForCurrentIdentity()
                response(it, 401, "invalid_credentials")
            }
        }
        assertEquals(2, sent)
        assertEquals("signInRequired", exception.state)
        assertEquals("signInRequired", NerdVpnAccess.status(account)["state"])
    }

    @Test fun manualReplacementCannotReplayAnEarlierAccountRequest() {
        var sent = 0
        runInterceptors(request()) {
            sent++
            NerdVpnAccess.setKey(account, rotatedKey)
            response(it, 401, "invalid_credentials")
        }.use { assertEquals(401, it.code) }
        assertEquals(1, sent)
        assertEquals("ready", NerdVpnAccess.status(account)["state"])
        assertEquals(rotatedKey, NerdVpnAccess.resolve(account, origin.resolve("/api/v1/stats")!!).apiKey)
    }

    @Test fun credentialChangeBetweenRecoveryAndReplayStopsBeforeTheSecondRequest() {
        var networkAttempts = 0
        var sent = 0
        val newIdentityKey = "nvpn_" + "M".repeat(32)
        val exception = assertThrows(NerdVpnAccessRequired::class.java) {
            NerdVpnRecoveryInterceptor().intercept(TestChain(request()) { next ->
                networkAttempts++
                if (networkAttempts == 2) NerdVpnAccess.setKey(account, newIdentityKey)
                GatewayTransportInterceptor().intercept(TestChain(next) {
                    sent++
                    rotateKeyForCurrentIdentity()
                    response(it, 401, "invalid_credentials")
                })
            })
        }
        assertEquals("superseded", exception.state)
        assertEquals(2, networkAttempts)
        assertEquals(1, sent)
        assertEquals(newIdentityKey, NerdVpnAccess.resolve(account, origin.resolve("/api/v1/stats")!!).apiKey)
        assertEquals("ready", NerdVpnAccess.status(account)["state"])
    }

    @Test fun unavailableSubscriptionsDoNotBlockVideoWithTheSameKey() {
        var sent = 0
        val before = EncryptedNerdVpnStore(target).read(account)
        val subscriptions = request().newBuilder().url("https://invidious.nerdvpn.de/api/v1/auth/subscriptions").build()
        val exception = assertThrows(NerdVpnAccessRequired::class.java) {
            runInterceptors(subscriptions) {
                sent++
                response(it, 503, "unavailable").newBuilder().header("Retry-After", "60").build()
            }
        }
        assertEquals("unavailable", exception.state)
        val record = EncryptedNerdVpnStore(target).read(account)!!
        assertEquals(before, record)
        runInterceptors(request()) {
            sent++
            assertEquals(fixtureKey, it.header(NERDVPN_KEY_HEADER))
            response(it, 200)
        }.use { assertEquals(200, it.code) }
        assertEquals(2, sent)
    }

    @Test fun rateLimitedResponseAndHeaderReachCallerAndNextRequestCanProceedImmediately() {
        val deadline = (System.currentTimeMillis() / 1000 + 120) * 1000
        val header = SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", Locale.US)
            .apply { timeZone = TimeZone.getTimeZone("GMT") }.format(Date(deadline))
        for (refreshFirst in listOf(false, true)) {
            val before = NerdVpnAccess.status(account)
            var sent = 0
            runInterceptors(request()) {
                sent++
                if (refreshFirst && sent == 1) {
                    rotateKeyForCurrentIdentity()
                    response(it, 401, "invalid_credentials")
                } else response(it, 429, "rate_limited").newBuilder().header("Retry-After", header).build()
            }.use {
                assertEquals(429, it.code)
                assertEquals(header, it.header("Retry-After"))
                assertTrue(it.body!!.string().contains("rate_limited"))
            }
            val after = NerdVpnAccess.status(account)
            assertEquals("ready", after["state"])
            assertNull(after["retryAt"])
            if (!refreshFirst) assertEquals(before, after)
            runInterceptors(request()) {
                sent++
                response(it, 200)
            }.use { assertEquals(200, it.code) }
            assertEquals(if (refreshFirst) 3 else 2, sent)
        }
    }

    @Test fun mediaLoaderRequiresANewPlayForNerdVpn429() {
        val policy = NerdVpnMediaLoadErrorPolicy()
        val alternatives = FallbackOptions(2, 0, 2, 0)
        for (type in listOf(C.DATA_TYPE_MANIFEST, C.DATA_TYPE_MEDIA, C.DATA_TYPE_MEDIA_INITIALIZATION)) {
            for (host in listOf("https://invidious.nerdvpn.de", "http://$NERDVPN_ONION_HOST", "https://elsewhere.invalid")) {
                val spec = DataSpec(Uri.parse("$host/videoplayback"))
                val event = LoadEventInfo(1L, spec, 0L)
                val failure = InvalidResponseCodeException(429, "Too Many Requests", null,
                    mapOf("Retry-After" to listOf("1")), spec, byteArrayOf())
                val info = LoadErrorInfo(event, MediaLoadData(type), failure, 1)
                if (host.endsWith("elsewhere.invalid")) {
                    assertEquals(0L, policy.getRetryDelayMsFor(info))
                } else {
                    assertEquals(C.TIME_UNSET, policy.getRetryDelayMsFor(info))
                    assertNull(policy.getFallbackSelectionFor(alternatives, info))
                }
                val key = LoadErrorInfo(event, MediaLoadData(type), NerdVpnAccessRequired("rateLimited"), 1)
                assertEquals(C.TIME_UNSET, policy.getRetryDelayMsFor(key))
            }
        }
    }

    @Test fun mediaLoaderSkipsRetriesOnlyForBlockedMediaDestinations() {
        val policy = NerdVpnMediaLoadErrorPolicy()
        val target = "https://unapproved.example/segment".toHttpUrl()
        val blocked = assertThrows(SelectedOriginBlocked::class.java) {
            requireSelectedOrigin(origin, target, media = true)
        }
        val spec = DataSpec(Uri.parse(target.toString()))
        val event = LoadEventInfo(1L, spec, 0L)
        val wrapped = HttpDataSourceException(blocked, spec, PlaybackException.ERROR_CODE_IO_UNSPECIFIED,
            HttpDataSourceException.TYPE_OPEN)
        for (type in listOf(C.DATA_TYPE_MANIFEST, C.DATA_TYPE_MEDIA, C.DATA_TYPE_MEDIA_INITIALIZATION)) {
            val info = LoadErrorInfo(event, MediaLoadData(type), wrapped, 1)
            assertEquals(C.TIME_UNSET, policy.getRetryDelayMsFor(info))
        }

        val media = MediaLoadData(C.DATA_TYPE_MEDIA)
        val timeout = SocketTimeoutException().apply { initCause(blocked) }
        for (error in listOf(timeout, SelectedOriginBlocked())) {
            assertEquals(0L, policy.getRetryDelayMsFor(LoadErrorInfo(event, media, error, 1)))
        }
        val forbidden = InvalidResponseCodeException(403, "Forbidden", null, emptyMap(), spec, byteArrayOf())
        val refusal = LoadErrorInfo(event, media, forbidden, 1)
        assertEquals(0L, policy.getRetryDelayMsFor(refusal))
        assertNotNull(policy.getFallbackSelectionFor(FallbackOptions(2, 0, 2, 0), refusal))
    }

    @Test fun shortRangeResponseCanResumeOnceFromTheSameOffset() {
        val spec = DataSpec.Builder().setUri("https://invidious.nerdvpn.de/videoplayback")
            .setPosition(16).setLength(4).build()
        val requests = mutableListOf<Request>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            requests.add(request)
            val partial = requests.size == 2
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1)
                .code(if (partial) 206 else 200).message("Fixture media")
                .apply { if (partial) header("Content-Range", "bytes 16-19/20") }
                .body((if (partial) "good" else "bad").toResponseBody("video/mp4".toMediaType())).build()
        }.build()
        val source = OkHttpDataSource.Factory(client).createDataSource()
        val policy = NerdVpnMediaLoadErrorPolicy()
        val event = LoadEventInfo(1L, spec, 0L)
        fun delay(error: HttpDataSourceException, count: Int, type: Int = C.DATA_TYPE_MEDIA) =
            policy.getRetryDelayMsFor(LoadErrorInfo(event, MediaLoadData(type), error, count))
        try {
            val short = assertThrows(HttpDataSourceException::class.java) { source.open(spec) }
            source.close()
            assertEquals(0L, delay(short, 1))
            assertEquals(C.TIME_UNSET, delay(short, 2))
            assertEquals(C.TIME_UNSET, delay(short, 1, C.DATA_TYPE_MANIFEST))
            for (status in listOf(416, 429)) {
                val cause = if (status == 416) DataSourceException(PlaybackException.ERROR_CODE_IO_READ_POSITION_OUT_OF_RANGE) else null
                val refusal = InvalidResponseCodeException(status, "Refused", cause, emptyMap(), spec, byteArrayOf())
                assertEquals(C.TIME_UNSET, delay(refusal, 1))
            }
            assertEquals(4L, source.open(spec))
            val bytes = ByteArray(4)
            var read = 0
            while (read < bytes.size) {
                val n = source.read(bytes, read, bytes.size - read)
                assertTrue(n > 0)
                read += n
            }
            assertArrayEquals("good".toByteArray(), bytes)
            assertEquals(listOf("bytes=16-19", "bytes=16-19"), requests.map { it.header("Range") })
            assertEquals(1, requests.map { it.url }.distinct().size)
        } finally {
            source.close()
        }
    }

    private fun request() = prepareGatewayRequest(Request.Builder()
        .url("https://invidious.nerdvpn.de/api/v1/videos/fixture")
        .header(GATEWAY_CONTEXT_HEADER, marker).build())

    private fun rotateKeyForCurrentIdentity() {
        val store = EncryptedNerdVpnStore(target)
        val current = store.read(account)!!
        store.write(account, current.copy(key = rotatedKey, revision = current.revision + 1))
    }

    private fun runInterceptors(request: Request, terminal: (Request) -> Response): Response =
        NerdVpnRecoveryInterceptor().intercept(TestChain(request) { next ->
            GatewayTransportInterceptor().intercept(TestChain(next, terminal))
        })

    private fun response(request: Request, status: Int, error: String? = null): Response =
        Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(status)
            .message("Fixture response").header("Content-Type", "application/json")
            .body((if (error == null) "{}" else "{\"error\":\"$error\"}")
                .toResponseBody("application/json".toMediaType())).build()

    private object EmptySessions : GatewayCookieAccess {
        override fun resolve(context: GatewayContext, url: HttpUrl) = GatewayCookies(false, false)
        override fun ingest(context: GatewayContext, url: HttpUrl, cookies: List<String>,
            statusCode: Int, contentType: String?, location: String?, revision: Long?) = false
    }

    private class TestChain(private val original: Request, private val terminal: (Request) -> Response) : Interceptor.Chain {
        override fun request(): Request = original
        override fun proceed(request: Request): Response = terminal(request)
        override fun connection(): Connection? = null
        override fun call(): Call = error("No socket is used by the fixture transport")
        override fun connectTimeoutMillis(): Int = 1000
        override fun readTimeoutMillis(): Int = 1000
        override fun writeTimeoutMillis(): Int = 1000
        override fun withConnectTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
        override fun withReadTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
        override fun withWriteTimeout(timeout: Int, unit: TimeUnit): Interceptor.Chain = this
    }
}
