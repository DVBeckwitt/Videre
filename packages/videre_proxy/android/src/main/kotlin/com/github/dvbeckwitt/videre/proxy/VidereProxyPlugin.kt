package com.github.dvbeckwitt.videre.proxy

import android.content.Context
import android.content.SharedPreferences
import android.net.ConnectivityManager
import android.os.Handler
import android.os.Looper
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.IOException
import java.util.concurrent.TimeUnit
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Request
import okhttp3.Response
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import org.json.JSONObject

internal fun ProxyPolicy?.permitsInstancePlayer(url: HttpUrl): Boolean {
    val host = url.host.trimEnd('.')
    return this?.enabled == false && url.isHttps && url.username.isEmpty() && url.password.isEmpty() &&
        host != "onion" && !host.endsWith(".onion") && !isOfficialYoutubeUrl(url)
}

/** One transport shared by foreground video, audio-service and background engines. */
object ProxyDataSource {
    private val calls = PolicyCallFactory()
    private var preferences: SharedPreferences? = null
    private var policy: ProxyPolicy? = null
    private var certificates = emptyMap<String, String>()

    @Synchronized
    internal fun initialize(context: Context) {
        if (preferences != null) return
        val store = context.applicationContext.getSharedPreferences("videre_network_proxy", Context.MODE_PRIVATE)
        preferences = store
        GatewaySessions.initialize(context)
        NerdVpnAccess.initialize(context)
        certificates = InstanceCertificates.load(context.applicationContext)
        try {
            val saved = store.getString("configuration", null)
            val loaded = if (saved == null) ProxyPolicy() else {
                val json = JSONObject(saved)
                ProxyPolicy.fromMap(json.keys().asSequence().associateWith { json.get(it) })
            }
            calls.configure(loaded, certificates)
            policy = loaded
        } catch (_: Exception) {
            // Corrupt saved settings must never turn an enabled proxy into DIRECT.
            calls.block()
            policy = null
        }
    }

    internal fun configure(values: Map<*, *>) {
        val changed = synchronized(this) {
            val next = ProxyPolicy.fromMap(values)
            val store = checkNotNull(preferences) { "SOCKS5 transport is not initialized." }
            if (next == policy) false else {
                check(store.edit().putString("configuration", JSONObject(next.toMap()).toString()).commit()) {
                    "Could not save SOCKS5 proxy settings."
                }
                calls.configure(next, certificates)
                policy = next
                true
            }
        }
        // Cache admission takes the configuration monitor. Never wait for a
        // reader to close while holding that monitor in the other direction.
        if (changed) PlaybackMediaCache.invalidate()
    }

    @Synchronized
    internal fun requireConfiguration(): ProxyPolicy = checkNotNull(policy) {
        "Saved SOCKS5 proxy settings are invalid."
    }

    internal fun configuration(): Map<String, Any> = requireConfiguration().toMap()

    @Synchronized
    internal fun instanceCertificates(): Map<String, String> = certificates

    internal fun setInstanceCertificate(values: Map<*, *>): Map<String, String> {
        val origin = values["origin"] as? String ?: throw IllegalArgumentException("An HTTPS origin is required.")
        require(values.containsKey("certificate")) { "A certificate is required." }
        val normalized = when (val pem = values["certificate"]) {
            is String -> InstanceCertificates.normalize(origin, pem)
            null -> {
                InstanceCertificates.requireOrigin(origin)
                null
            }
            else -> throw IllegalArgumentException("A PEM certificate is required.")
        }
        val current = instanceCertificates()
        if (current[origin] == normalized) return current
        return PlaybackMediaCache.transition {
            synchronized(this) {
                val next = if (normalized == null) certificates - origin else certificates + (origin to normalized)
                calls.configure(requireConfiguration(), next) { InstanceCertificates.save(next) }
                certificates = next
                next
            }
        }
    }

    @Synchronized
    fun mayOpenInstancePlayer(url: HttpUrl): Boolean = policy.permitsInstancePlayer(url)

    internal fun newApiCall(request: Request, options: ApiRedirectOptions): Call = calls.newApiCall(request, options)

    internal fun newPodcastFeedCall(url: String): Call = calls.newPodcastFeedCall(url)

    internal fun cancelMediaCalls(accountKey: String? = null) = calls.cancelMediaCalls(accountKey)

    internal fun setMediaCompanionOrigins(values: Map<*, *>) {
        val accounts = MediaCompanionGrants.update(values)
        calls.cancelRevokedCompanionCalls(accounts)
        CompanionMusicOpenings.revokeCompanions(accounts)
        PausedPlayback.revokeCompanions(accounts)
        PlaybackMediaCache.closeRevokedCompanions(accounts)
    }

    internal fun companionMusicOpeningCall(uri: String, grant: MediaCompanions, opening: MusicOpeningRequest): Call {
        // The player can take over this same response. Request the whole byte
        // extent, but the opening worker reads only its bounded prefix.
        val request = Request.Builder().url(uri).header("Accept-Encoding", "identity")
            .header("Range", "bytes=0-").build()
        return opening.track(calls.forSource(uri, emptySet(), grant.gateway, grant)).newCall(request)
    }

    /** PKCE requests use the same persisted proxy policy and never follow a redirect. */
    fun newTokenExchangeCall(request: Request): Call =
        calls.newApiCall(request, ApiRedirectOptions(followRedirects = false, maxRedirects = 0)).also {
            it.timeout().timeout(30, TimeUnit.SECONDS)
        }

    @JvmStatic
    fun withLocalSources(context: Context, upstream: DataSource.Factory): DataSource.Factory {
        val local = DefaultDataSource.Factory(context, upstream)
        return DataSource.Factory {
            val delegate = local.createDataSource()
            object : DataSource by delegate {
                override fun open(dataSpec: DataSpec): Long {
                    requireSupportedMediaScheme(dataSpec.uri.scheme)
                    return delegate.open(dataSpec)
                }
            }
        }
    }

    @JvmStatic
    @JvmOverloads
    fun factory(userAgent: String?, headers: Map<String, String>?, sourceUri: String?,
                mediaCompanions: Map<*, *>? = null): HttpDataSource.Factory =
        httpFactory(userAgent, headers, sourceUri, mediaCompanions, null)

    @JvmStatic
    fun playbackFactory(userAgent: String?, headers: Map<String, String>?, sourceUri: String?,
                        mediaCompanions: Map<*, *>?, token: String?): DataSource.Factory {
        val active = factory(userAgent, headers, sourceUri, mediaCompanions)
        if (token == null) return active
        val lease = PausedPlayback.requirePending(token)
        val context = headers?.entries?.firstOrNull { it.key.equals(GATEWAY_CONTEXT_HEADER, true) }
            ?.value?.let(GatewayContext::parse)
        val grant = mediaCompanions?.let { MediaCompanions.parse(it, sourceUri) }
        require(sourceUri == lease.uri && (grant?.gateway ?: context)?.key == lease.accountKey) {
            pausedProxyLog(lease.music, "source", "source_mismatch")
            "Paused playback transport changed."
        }
        return DataSource.Factory {
            PausedPlaybackDataSource(lease, active) { request ->
                httpFactory(userAgent, headers, sourceUri, mediaCompanions, request)
            }
        }
    }

    @JvmStatic
    fun playbackFactory(context: Context, userAgent: String?, headers: Map<String, String>?, sourceUri: String?,
                        mediaCompanions: Map<*, *>?, token: String?): DataSource.Factory =
        withLocalSources(context, playbackFactory(userAgent, headers, sourceUri, mediaCompanions, token))

    /** River reports READY only after its off-screen texture has rendered a frame. */
    @JvmStatic
    fun pausedPlaybackReady(token: String): () -> Boolean {
        val lease = PausedPlayback.requirePending(token)
        return { PausedPlayback.markReady(lease) }
    }

    /** River invokes this only after matching the selected source and its prepared first frame. */
    @JvmStatic
    fun pausedPlaybackPromotion(token: String): () -> Boolean {
        val lease = PausedPlayback.requirePending(token)
        return { PausedPlayback.promote(lease) }
    }

    internal fun httpFactory(userAgent: String?, headers: Map<String, String>?, sourceUri: String?,
                             mediaCompanions: Map<*, *>?, opening: MusicOpeningRequest?): HttpDataSource.Factory {
        // Plugin registration loads persisted policy before player creation.
        // If a caller beats registration, calls remain blocked until it finishes.
        val gateway = headers?.entries?.firstOrNull { it.key.equals(GATEWAY_CONTEXT_HEADER, true) }
            ?.value?.let(GatewayContext::parse)
        val outgoing = headers?.filterKeys { !it.equals(GATEWAY_CONTEXT_HEADER, true) }
        val companions = mediaCompanions?.let { MediaCompanions.parse(it, sourceUri) }
        val scoped = calls.forSource(sourceUri, outgoing?.keys ?: emptySet(), gateway, companions)
        return OkHttpDataSource.Factory(opening?.track(scoped) ?: scoped).apply {
            // A gateway may return a login page with status 200. Never seed
            // the player's immutable representation with that response.
            if (opening != null) setContentTypePredicate { header ->
                val type = header?.substringBefore(';')?.trim()?.lowercase()
                type?.startsWith("audio/") == true ||
                    type in setOf("video/mp4", "video/webm", "application/octet-stream")
            }
            setUserAgent(userAgent)
            if (outgoing != null) setDefaultRequestProperties(outgoing)
        }
    }

    /** Publisher audio has no instance credentials and retains all proxy/TLS
     * protections. The source DTO selects it, never a caller-supplied header. */
    @JvmStatic
    fun podcastFactory(userAgent: String?, sourceUri: String?): HttpDataSource.Factory =
        OkHttpDataSource.Factory(calls.forPodcastSource(sourceUri)).apply { setUserAgent(userAgent) }
}

class VidereProxyPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var gatewayChannel: MethodChannel? = null
    private var accessChannel: MethodChannel? = null
    private var playbackSyncChannel: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val pendingLock = Any()
    private val pending = mutableMapOf<Call, Long?>()
    private val musicOpenings = MusicOpeningWorker()
    @Volatile private var connectivity: ConnectivityManager? = null
    private var engineEpoch = 0L
    private var attached = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        ProxyDataSource.initialize(binding.applicationContext)
        PlaybackMediaCache.initialize(binding.applicationContext)
        connectivity = binding.applicationContext.getSystemService(ConnectivityManager::class.java)
        synchronized(pendingLock) {
            attached = true
            engineEpoch++
        }
        // Policy saves commit preferences and close idle TLS sockets. Keep that
        // work serial and off Android's main thread, including TLS shutdown.
        channel = MethodChannel(
            binding.binaryMessenger,
            "videre/proxy",
            StandardMethodCodec.INSTANCE,
            binding.binaryMessenger.makeBackgroundTaskQueue(),
        ).also {
            it.setMethodCallHandler(this)
        }
        gatewayChannel = MethodChannel(binding.binaryMessenger, "videre/gateway_sessions",
            StandardMethodCodec.INSTANCE, binding.binaryMessenger.makeBackgroundTaskQueue()).also {
            it.setMethodCallHandler { call, result ->
                try {
                    val context = GatewayContext.parse(call.argument<String>("context") ?: "")
                    when (call.method) {
                        "status" -> result.success(GatewaySessions.status(context))
                        "exportBackup" -> {
                            val cookies = GatewaySessions.exportBackup(context, call.argument<String>("serverUrl") ?: "")
                            result.success(buildMap<String, Any> {
                                if (cookies.isNotEmpty()) put("gatewayCookies", cookies)
                                putAll(NerdVpnAccess.exportBackup(context))
                            })
                        }
                        "restoreBackup" -> {
                            val cookies = call.argument<List<String>>("gatewayCookies").orEmpty()
                            val key = call.argument<String>("nerdVpnKey")
                            val token = call.argument<String>("nerdVpnToken")
                            val restoredCookies = cookies.isEmpty() || GatewaySessions.restoreBackup(context, cookies)
                            val restoredAccess = (key == null && token == null) ||
                                NerdVpnAccess.restoreBackup(context, key, token)
                            result.success(restoredCookies && restoredAccess)
                        }
                        "resolve" -> {
                            val url = (call.argument<String>("url") ?: "").toHttpUrlOrNull()
                                ?: throw IllegalArgumentException()
                            val session = GatewaySessions.resolve(context, url)
                            val access = NerdVpnAccess.resolve(context, url, call.argument("manualKey"),
                                readOnly = call.argument<Boolean>("readOnly") == true)
                            result.success(mapOf("enabled" to session.enabled, "needsSignIn" to session.needsSignIn,
                                "cookies" to session.cookies, "revision" to session.revision,
                                "apiKey" to access.apiKey, "apiKeyRevision" to access.revision, "accessError" to access.error,
                                "apiKeyIntent" to access.intent))
                        }
                        "ingest" -> {
                            val url = (call.argument<String>("url") ?: "").toHttpUrlOrNull()
                                ?: throw IllegalArgumentException()
                            val cookies = call.argument<List<String>>("setCookies") ?: emptyList()
                            result.success(GatewaySessions.ingest(context, url, cookies,
                                call.argument<Int>("statusCode") ?: 0, call.argument("contentType"),
                                call.argument("location"), call.argument<Number>("revision")?.toLong()))
                        }
                        "signOut" -> {
                            GatewaySessions.signOut(context, call.argument<Number>("revision")?.toLong())
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.error("GATEWAY_SESSION_UNAVAILABLE", "The protected server session is unavailable.", null)
                }
            }
        }
        val playbackSync = PlaybackSyncSecrets(binding.applicationContext)
        playbackSyncChannel = MethodChannel(binding.binaryMessenger, "videre/playback_sync",
            StandardMethodCodec.INSTANCE, binding.binaryMessenger.makeBackgroundTaskQueue()).also {
            it.setMethodCallHandler { call, result -> playbackSync.handle(call, result) }
        }
        accessChannel = MethodChannel(binding.binaryMessenger, "videre/nerdvpn_access",
            StandardMethodCodec.INSTANCE, binding.binaryMessenger.makeBackgroundTaskQueue()).also {
            it.setMethodCallHandler { call, result ->
                try {
                    val context = GatewayContext.parse(call.argument<String>("context") ?: "")
                    val value = when (call.method) {
                        "status" -> NerdVpnAccess.status(context)
                        "beginAuth" -> NerdVpnAccess.beginAuth(context)
                        "authorize" -> NerdVpnAccess.authorize(context, call.argument<String>("token") ?: "",
                            call.argument<Number>("intent")?.toLong() ?: throw IllegalArgumentException())
                        "check" -> NerdVpnAccess.check(context)
                        "setKey" -> NerdVpnAccess.setKey(context, call.argument<String>("key") ?: "",
                            call.argument<Number>("expectedRevision")?.toLong())
                        "replaceKey" -> NerdVpnAccess.replaceKey(context, call.argument<String>("key") ?: "",
                            call.argument<Number>("expectedRevision")?.toLong() ?: throw IllegalArgumentException(),
                            call.argument<Number>("expectedAuthIntent")?.toLong() ?: throw IllegalArgumentException())
                        "markKeyChecked" -> NerdVpnAccess.markKeyChecked(context,
                            call.argument<Number>("expectedRevision")?.toLong() ?: throw IllegalArgumentException(),
                            call.argument<Number>("expectedAuthIntent")?.toLong() ?: throw IllegalArgumentException())
                        "clear" -> NerdVpnAccess.clear(context)
                        "recover" -> NerdVpnAccess.recover(context, call.argument("error"),
                            call.argument<Int>("statusCode") ?: 0,
                            nerdVpnRetryAfterSeconds(call.argument<Any>("retryAfter")?.toString()), call.argument("failedKey"),
                            call.argument<Number>("revision")?.toLong(), call.argument<Boolean>("retry") ?: true,
                            call.argument<Number>("failedIntent")?.toLong())
                        else -> { result.notImplemented(); return@setMethodCallHandler }
                    }
                    result.success(value)
                } catch (_: Exception) {
                    result.error("NERDVPN_ACCESS_UNAVAILABLE", "NerdVPN API access is unavailable.", null)
                }
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val staleCalls = synchronized(pendingLock) {
            attached = false
            engineEpoch++
            pending.keys.toList().also { pending.clear() }
        }
        staleCalls.forEach(Call::cancel)
        connectivity = null
        musicOpenings.cancel()
        PausedPlayback.cancel(this, reason = "engine_detached")
        channel?.setMethodCallHandler(null)
        gatewayChannel?.setMethodCallHandler(null)
        accessChannel?.setMethodCallHandler(null)
        accessChannel = null
        playbackSyncChannel?.setMethodCallHandler(null)
        playbackSyncChannel = null
        gatewayChannel = null
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "configure" -> {
                    ProxyDataSource.configure(call.arguments as? Map<*, *>
                        ?: throw IllegalArgumentException("Proxy configuration is required."))
                    result.success(null)
                }
                "getConfiguration" -> result.success(ProxyDataSource.configuration())
                "getInstanceCertificates" -> result.success(ProxyDataSource.instanceCertificates())
                "validateInstanceCertificate" -> {
                    InstanceCertificates.parse(
                        call.argument<String>("origin") ?: throw IllegalArgumentException("An HTTPS origin is required."),
                        call.argument<String>("certificate") ?: throw IllegalArgumentException("A certificate is required."),
                    )
                    result.success(null)
                }
                "setInstanceCertificate" -> result.success(ProxyDataSource.setInstanceCertificate(
                    call.arguments as? Map<*, *> ?: throw IllegalArgumentException("Certificate settings are required."),
                ))
                "setMediaCompanionOrigins" -> {
                    ProxyDataSource.setMediaCompanionOrigins(call.arguments as? Map<*, *> ?: throw IllegalArgumentException())
                    result.success(null)
                }
                "pausedPlaybackNetworkAllowed" -> result.success(MusicOpeningWifi.admit(connectivity) != null)
                "beginPausedPlayback" -> {
                    val wifi = MusicOpeningWifi.admit(connectivity)
                    val values = call.argument<Map<*, *>>("playbackCache")
                    val uri = call.argument<String>("uri")
                    val music = call.argument<Boolean>("music") == true
                    val token = when {
                        wifi == null -> {
                            pausedProxyLog(music, "begin", "no_wifi")
                            null
                        }
                        values == null || uri == null -> {
                            pausedProxyLog(music, "begin", "unsupported_source")
                            null
                        }
                        else -> try {
                            PlaybackMediaCache.beginPausedPlayback(this, wifi, uri, values, music,
                                call.argument("mediaCompanions"), call.argument<List<String>>("mediaUris")?.toSet())
                        } catch (_: Exception) {
                            pausedProxyLog(music, "begin", "admission_failed")
                            null
                        }
                    }
                    // Engine teardown can race this method channel background queue.
                    if (token != null && !synchronized(pendingLock) { attached }) {
                        PausedPlayback.cancel(this, token, "engine_detached")
                        result.success(null)
                    } else result.success(token)
                }
                "markPausedPlaybackReady" -> result.success(PausedPlayback.markReady(this,
                    call.argument<String>("token") ?: throw IllegalArgumentException()))
                "promotePausedPlayback" -> result.success(PausedPlayback.promote(this,
                    call.argument<String>("token") ?: throw IllegalArgumentException()))
                "cancelPausedPlayback" -> {
                    PausedPlayback.cancel(this, call.argument<String>("token") ?: throw IllegalArgumentException())
                    result.success(null)
                }
                "playbackCacheStatus" -> result.success(PlaybackMediaCache.status())
                "musicOpening" -> {
                    val values = call.arguments as? Map<*, *> ?: throw IllegalArgumentException()
                    try {
                        result.success(PlaybackMediaCache.musicOpening(values, call.argument<String>("contentId")!!))
                    } catch (error: Exception) {
                        musicOpeningError(error, values, result)
                    }
                }
                "warmMusicOpening", "probeMusicOpening", "probeCompanionMusicOpening" ->
                    musicOpenings.start(call, result, connectivity)
                "cancelMusicOpening" -> {
                    musicOpenings.cancel(call.argument<Number>("requestId")!!.toLong())
                    result.success(null)
                }
                "cachedMusicSongs" -> result.success(PlaybackMediaCache.cachedMusicSongs(
                    call.arguments as? Map<*, *> ?: throw IllegalArgumentException()))
                "cachedMusicForPlayback" -> result.success(PlaybackMediaCache.cachedMusicForPlayback(
                    call.arguments as? Map<*, *> ?: throw IllegalArgumentException()))
                "removeCachedMusicSong" -> result.success(PlaybackMediaCache.removeCachedMusicSong(
                    call.arguments as? Map<*, *> ?: throw IllegalArgumentException()))
                "copyCachedMusicSong" -> result.success(PlaybackMediaCache.copyCachedMusicSong(
                    call.arguments as? Map<*, *> ?: throw IllegalArgumentException()))
                "configurePlaybackCache" -> {
                    PlaybackMediaCache.configure(call.arguments as? Map<*, *> ?: throw IllegalArgumentException())
                    result.success(PlaybackMediaCache.status())
                }
                "clearPlaybackCache" -> {
                    PlaybackMediaCache.clear()
                    result.success(PlaybackMediaCache.status())
                }
                "invalidatePlaybackCache" -> {
                    PlaybackMediaCache.invalidate()
                    result.success(null)
                }
                "removePlaybackCacheProfile" -> {
                    PlaybackMediaCache.removeProfile(call.argument<String>("profileId") ?: throw IllegalArgumentException())
                    result.success(null)
                }
                "request" -> request(call.arguments, result)
                "cancelRequest" -> {
                    val id = call.argument<Number>("cancellationId")?.toLong() ?: throw IllegalArgumentException()
                    val target = synchronized(pendingLock) { pending.entries.firstOrNull { it.value == id }?.key }
                    target?.cancel()
                    result.success(null)
                }
                "requestPodcastFeed" -> request(call.arguments, result, publisherFeed = true)
                else -> result.notImplemented()
            }
        } catch (error: Exception) {
            result.error("PROXY_CONFIGURATION", error.message, null)
        }
    }

    private fun request(arguments: Any?, result: MethodChannel.Result, publisherFeed: Boolean = false) {
        val httpCall: Call
        val cancellationId: Long?
        try {
            val values = arguments as? Map<*, *>
                ?: throw IllegalArgumentException("HTTP request arguments are required.")
            cancellationId = values["cancellationId"]?.let {
                require(!publisherFeed && values["method"] == "GET")
                (it as? Number)?.toLong() ?: throw IllegalArgumentException()
            }
            httpCall = if (publisherFeed) {
                ProxyDataSource.newPodcastFeedCall(values["url"] as? String ?: throw IllegalArgumentException())
            } else {
                ProxyDataSource.newApiCall(buildApiRequest(values), ApiRedirectOptions.fromMap(values))
            }
            httpCall.timeout().timeout(30, TimeUnit.SECONDS)
        } catch (_: IllegalArgumentException) {
            result.error("INVALID_HTTP_REQUEST", "Invalid HTTP request arguments.", null)
            return
        } catch (_: IOException) {
            result.error("NATIVE_HTTP_ERROR", "The network request could not start.", null)
            return
        }
        val epoch = synchronized(pendingLock) {
            if (!attached) {
                httpCall.cancel()
                result.error("NATIVE_HTTP_ERROR", "The network request was cancelled.", null)
                return
            }
            if (cancellationId != null && pending.containsValue(cancellationId)) {
                httpCall.cancel()
                result.error("INVALID_HTTP_REQUEST", "Duplicate request cancellation ID.", null)
                return
            }
            pending[httpCall] = cancellationId
            engineEpoch
        }
        httpCall.enqueue(object : Callback {
            override fun onFailure(call: Call, error: IOException) {
                finish(httpCall, epoch) {
                    if (error is NerdVpnAccessRequired) {
                        result.error("NERDVPN_ACCESS", "NerdVPN API access requires attention.", mapOf("state" to error.state))
                    } else if (error is GatewayAuthenticationRequired) {
                        result.error("GATEWAY_AUTH_REQUIRED", "Sign in again to the protected server.", null)
                    } else result.error(apiFailureCode(error, call), "The network request failed or was cancelled.", null)
                }
            }

            override fun onResponse(call: Call, response: Response) {
                try {
                    val value = response.use(::readApiResponse)
                    finish(httpCall, epoch) { result.success(value) }
                } catch (_: ApiBodyTooLarge) {
                    finish(httpCall, epoch) {
                        result.error("NATIVE_HTTP_BODY_TOO_LARGE", "Network response exceeds 4 MiB.", null)
                    }
                } catch (error: IOException) {
                    finish(httpCall, epoch) {
                        result.error(apiFailureCode(error), "The network response failed or was cancelled.", null)
                    }
                }
            }
        })
    }

    private fun finish(call: Call, epoch: Long, deliver: () -> Unit) {
        synchronized(pendingLock) {
            pending.remove(call)
            if (!attached || engineEpoch != epoch) return
        }
        mainHandler.post {
            val current = synchronized(pendingLock) { attached && engineEpoch == epoch }
            if (current) deliver()
        }
    }
}
