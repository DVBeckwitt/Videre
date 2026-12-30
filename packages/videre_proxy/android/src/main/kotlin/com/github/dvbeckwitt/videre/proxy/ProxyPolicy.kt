package com.github.dvbeckwitt.videre.proxy

import java.io.EOFException
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.ProtocolException
import java.net.SocketAddress
import java.net.URI
import java.net.UnknownHostException
import java.util.Locale
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLException
import okhttp3.Call
import okhttp3.ConnectionPool
import okhttp3.Callback
import okhttp3.Dns
import okhttp3.Interceptor
import okhttp3.MediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okio.BufferedSource
import okio.ForwardingSource
import okio.buffer

internal data class ProxyPolicy(
    val enabled: Boolean = false,
    val host: String = "127.0.0.1",
    val port: Int = 9050,
) {
    init {
        require(!enabled || (host.isNotBlank() && host == host.trim() &&
            host.none { it.code !in 33..126 || it in "/\\@?#%" } &&
            port in 1..65535)) { "A proxy host and port between 1 and 65535 are required." }
        require(!enabled || !isOfficialYoutubeHost(canonicalHost)) {
            "Direct YouTube connections are disabled, including proxy endpoints."
        }
    }

    val canonicalHost: String get() = HttpUrl.Builder().scheme("http")
        .host(host.removeSurrounding("[", "]")).build().host

    fun toMap(): Map<String, Any> = mapOf("enabled" to enabled, "host" to host, "port" to port)

    companion object {
        fun fromMap(values: Map<*, *>): ProxyPolicy {
            require(values["enabled"] is Boolean) { "Proxy enabled must be a boolean." }
            val host = values["host"] as? String
                ?: throw IllegalArgumentException("A proxy host is required.")
            val number = values["port"] as? Number
                ?: throw IllegalArgumentException("A proxy port is required.")
            require(number.toDouble() == number.toInt().toDouble()) { "Proxy port must be an integer." }
            return ProxyPolicy(values["enabled"] as Boolean, host, number.toInt())
        }
    }
}

// Do not resolve names to decide whether to bypass Tor. In particular, RFC1918
// addresses and public hosts that resolve to loopback are not implicit bypasses.
internal fun isLoopbackHost(input: String): Boolean {
    val host = input.removeSurrounding("[", "]").lowercase(Locale.ROOT)
    if (host == "localhost" || host == "::1" || host == "0:0:0:0:0:0:0:1") return true
    val octets = host.split('.')
    return octets.size == 4 && octets[0] == "127" && octets.all {
        it.isNotEmpty() && it.all(Char::isDigit) && (it.toIntOrNull() ?: -1) in 0..255
    }
}

internal class SocksOnlySelector(policy: ProxyPolicy) : ProxySelector() {
    private val proxy = Proxy(Proxy.Type.SOCKS, InetSocketAddress.createUnresolved(policy.canonicalHost, policy.port))

    override fun select(uri: URI): List<Proxy> =
        listOf(if (isLoopbackHost(uri.host ?: "")) Proxy.NO_PROXY else proxy)

    override fun connectFailed(uri: URI?, address: SocketAddress?, error: IOException?) {
        // A failed SOCKS route stays failed. Never add DIRECT as a fallback.
    }
}

/** Onion destinations require the app's explicit SOCKS policy. Proxy
 * selection runs before DNS and for every redirected origin. */
private class OnionGuardSelector(private val delegate: ProxySelector?) : ProxySelector() {
    override fun select(uri: URI): List<Proxy> {
        val url = uri.toString().toHttpUrlOrNull()
        if (url != null && url.host.trimEnd('.').endsWith(".onion", ignoreCase = true)) {
            if (isNerdVpnOrigin(url)) throw NerdVpnAccessRequired("proxyRequired")
            throw IOException("Enable SOCKS5/Orbot in Network proxy to use this onion server.")
        }
        return (delegate?.select(uri) ?: listOf(Proxy.NO_PROXY)).also { proxies ->
            for (proxy in proxies) {
                val address = proxy.address() as? InetSocketAddress ?: continue
                val host = runCatching {
                    HttpUrl.Builder().scheme("http").host(address.hostString).build().host
                }.getOrDefault(address.hostString)
                if (isOfficialYoutubeHost(host)) throw YoutubeConnectionBlocked()
            }
        }
    }

    override fun connectFailed(uri: URI?, address: SocketAddress?, error: IOException?) {
        delegate?.connectFailed(uri, address, error)
    }
}

/** Media3 creates independent calls for manifest children, so their credential
 * origin must be anchored to the original media source rather than each call. */
internal data class SourceHeaderScope(val origin: HttpUrl?, val names: Set<String>)

internal fun sameOrigin(left: HttpUrl, right: HttpUrl): Boolean =
    left.scheme == right.scheme && left.host == right.host && left.port == right.port

private class ReadHeaderAttempt(var started: Boolean = false, var responseReceived: Boolean = false)

/** A pooled connection can close without an explicit Connection: close header.
 * Replay a read once only when headers never arrived. Streaming/body errors,
 * writes and canceled calls retain their existing failure behavior. */
private class ReadHeaderEofRecovery : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val original = chain.request()
        if (original.method !in setOf("GET", "HEAD") || original.body != null ||
            original.tag(MusicOpeningRequest::class.java) != null) return chain.proceed(original)
        val attempt = ReadHeaderAttempt()
        val request = original.newBuilder().tag(ReadHeaderAttempt::class.java, attempt).build()
        return try {
            chain.proceed(request)
        } catch (error: IOException) {
            val causes = generateSequence<Throwable>(error) { it.cause }.take(8).toList()
            if (!attempt.started || attempt.responseReceived || chain.call().isCanceled() ||
                causes.none { it is EOFException } || causes.any { it is SSLException }) throw error
            // The same policy and origin-scoped credential interceptors run
            // again. Never create a fallback client or retry a response body.
            chain.proceed(request)
        }
    }
}

/** Keeps a live policy for sources that were created before a settings change. */
internal class PolicyCallFactory : Call.Factory {
    private val lock = Any()
    private var client: OkHttpClient? = null
    private var publisherClient: OkHttpClient? = null
    private var openingClient: OkHttpClient? = null
    private val calls = mutableSetOf<Call>()

    fun configure(policy: ProxyPolicy, certificates: Map<String, String> = emptyMap(), beforePublish: () -> Unit = {}) {
        val builder = OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(30, TimeUnit.SECONDS)
            .retryOnConnectionFailure(false)
            .addInterceptor(MediaRangeResponseGuard())
            .addInterceptor(YoutubeRequestGuard())
            .addInterceptor(PodcastRequestGuard())
            .addInterceptor(SelectedOriginRequestGuard())
            .addInterceptor(ReadHeaderEofRecovery())
            .addInterceptor(NerdVpnRecoveryInterceptor())
            .addInterceptor(NadekoMediaRefusal.interceptor)
            .addInterceptor(CompanionMusicOpeningRedirect())
            .addNetworkInterceptor { chain ->
                val request = chain.request()
                request.tag(MusicOpeningRequest::class.java)?.beginExchange(request.url)
                chain.proceed(request)
            }
            .addNetworkInterceptor(YoutubeRedirectGuard())
            .addNetworkInterceptor(PodcastRedirectGuard())
            .addNetworkInterceptor(SelectedOriginRedirectGuard())
            .addNetworkInterceptor { chain ->
                var outgoing = chain.request()
                val scope = outgoing.tag(SourceHeaderScope::class.java)
                val initial = scope?.origin ?: chain.call().request().url
                val destination = outgoing.url
                val companions = outgoing.tag(SelectedOriginScope::class.java)?.companions
                if (companions != null && !sameOrigin(destination, companions.origin)) {
                    outgoing = companions.prepareRequest(outgoing, scope?.names.orEmpty())
                } else if ((scope != null && scope.origin == null) || !sameOrigin(destination, initial)) {
                    // Scope instance credentials to their original origin for
                    // media segments and API requests, including redirects.
                    outgoing = outgoing.newBuilder().apply {
                        (listOf("Authorization", "Proxy-Authorization", "Cookie", "Cookie2", "WWW-Authenticate", NERDVPN_KEY_HEADER) +
                            (scope?.names ?: emptySet()))
                            .forEach { removeHeader(it) }
                    }.build()
                }
                chain.proceed(outgoing)
            }
            .addNetworkInterceptor(GatewayTransportInterceptor())
            .addNetworkInterceptor { chain ->
                val attempt = chain.request().tag(ReadHeaderAttempt::class.java)
                // Inside credential handlers: redirects start a fresh header
                // read, while those handlers may inspect a returned body.
                attempt?.started = true
                attempt?.responseReceived = false
                val request = chain.request()
                val range = request.tag(MusicOpeningRequest::class.java)?.pausedRange
                if (range != null && request.headers.values("Range") != listOf("bytes=${range.first}-${range.last}")) {
                    pausedProxyLog(false, "range", "request_invalid")
                    throw IOException("Invalid paused media range request.")
                }
                val response = chain.proceed(request)
                attempt?.responseReceived = true
                if (range == null) response else validatePausedRangeResponse(response, range, chain.call()::cancel)
            }
        if (policy.enabled) {
            builder.proxySelector(SocksOnlySelector(policy))
            // OkHttp passes an unresolved origin address to Java's SOCKS socket.
            // This guard also catches a future accidental direct-DNS regression.
            builder.dns(object : Dns {
                override fun lookup(hostname: String): List<InetAddress> =
                    if (isLoopbackHost(hostname)) Dns.SYSTEM.lookup(hostname)
                    else throw UnknownHostException("Direct DNS is disabled while SOCKS5 is enabled.")
            })
        } else {
            builder.proxySelector(OnionGuardSelector(ProxySelector.getDefault()))
        }
        val platform = builder.build()
        val nextClient = InstanceCertificates.client(platform, certificates)
        // A pooled player connection may belong to a prior default route.
        val nextOpening = nextClient.newBuilder()
            .followRedirects(false)
            .connectionPool(ConnectionPool(0, 1, TimeUnit.SECONDS)).build()
        beforePublish()
        synchronized(lock) {
            invalidateLocked()
            publisherClient = platform
            client = nextClient
            openingClient = nextOpening
        }
    }

    fun block() = synchronized(lock) {
        invalidateLocked()
        client = null
        publisherClient = null
        openingClient = null
    }

    private fun invalidateLocked() {
        // Dispatcher.cancelAll() alone misses calls whose response headers have
        // arrived but whose media body is still being read by ExoPlayer.
        calls.toList().forEach(Call::cancel)
        calls.clear()
        client?.connectionPool?.evictAll()
        openingClient?.connectionPool?.evictAll()
    }

    /** Interrupt native media bodies before their cache readers are closed.
     * Ordinary API/download calls retain their own cancellation lifecycle. */
    fun cancelMediaCalls(accountKey: String? = null) = synchronized(lock) {
        calls.filter { it.request().tag(MediaCallScope::class.java) != null &&
            (accountKey == null || it.request().tag(GatewayRequestScope::class.java)?.context?.key == accountKey) }
            .toList().forEach(Call::cancel)
    }

    fun cancelRevokedCompanionCalls(accounts: Set<MediaCompanionAccount>) = synchronized(lock) {
        calls.filter { call ->
            val policy = call.request().tag(SelectedOriginScope::class.java)?.companions
            policy != null && policy.account in accounts && !MediaCompanionGrants.isCurrent(policy)
        }.toList().forEach(Call::cancel)
    }

    private fun clientFor(request: Request): OkHttpClient = when {
        request.tag(PodcastSourceScope::class.java) != null -> publisherClient
        request.tag(MusicOpeningRequest::class.java) != null -> openingClient
        else -> client
    } ?: throw IOException("SOCKS5 transport settings have not been loaded or are invalid.")

    override fun newCall(request: Request): Call = synchronized(lock) {
        val active = clientFor(request)
        trackCall(active.newCall(prepareSelectedOriginRequest(prepareGatewayRequest(request))))
    }

    fun forSource(sourceUri: String?, headerNames: Set<String>, gateway: GatewayContext? = null,
                  companions: MediaCompanions? = null): Call.Factory {
        companions?.let(MediaCompanionGrants::requireCurrent)
        require(companions == null || gateway == null || companions.gateway == gateway) { "Media account context does not match." }
        val scope = SourceHeaderScope(companions?.origin ?: sourceUri?.toHttpUrlOrNull(), headerNames.toSet())
        return object : Call.Factory {
            override fun newCall(request: Request): Call = this@PolicyCallFactory.newCall(
                prepareGatewayRequest(request.newBuilder()
                    .tag(MediaCallScope::class.java, MediaCallScope)
                    .tag(SourceHeaderScope::class.java, scope)
                    .tag(SelectedOriginScope::class.java, scope.origin?.let { SelectedOriginScope(it, media = true, companions = companions) })
                    .build(), companions?.gateway ?: gateway),
            )
        }
    }

    fun forPodcastSource(sourceUri: String?): Call.Factory {
        val origin = sourceUri?.toHttpUrlOrNull() ?: throw PodcastConnectionBlocked()
        requirePodcastUrl(origin)
        val scope = SourceHeaderScope(origin, emptySet())
        return object : Call.Factory {
            override fun newCall(request: Request): Call = this@PolicyCallFactory.newCall(
                preparePodcastRequest(request).newBuilder()
                    .tag(MediaCallScope::class.java, MediaCallScope)
                    .tag(SourceHeaderScope::class.java, scope).build(),
            )
        }
    }

    fun newApiCall(request: Request, options: ApiRedirectOptions): Call = synchronized(lock) {
        val active = clientFor(request)
        // Instance access controls can use arbitrary header names, not only
        // Authorization or Cookie. Anchor all caller-provided headers before
        // OkHttp adds transport headers such as Host and Accept-Encoding.
        // A source call reused as an API request loses its media-only grants.
        val mediaScope = request.tag(SelectedOriginScope::class.java)
        val apiRequest = if (mediaScope?.companions != null) request.newBuilder()
            .tag(SelectedOriginScope::class.java, SelectedOriginScope(mediaScope.origin)).build() else request
        val preparedRequest = prepareSelectedOriginRequest(prepareGatewayRequest(apiRequest), options.followRedirects)
        val scopedRequest = preparedRequest.newBuilder().tag(
            SourceHeaderScope::class.java,
            SourceHeaderScope(request.url, request.headers.names().toSet()),
        ).apply {
            tag(MediaCallScope::class.java, null)
            if (options.sameOriginOnly && options.followRedirects && preparedRequest.tag(SelectedOriginScope::class.java) == null) {
                tag(SelectedOriginScope::class.java, SelectedOriginScope(request.url))
            }
        }.build()
        val builder = active.newBuilder().followRedirects(options.followRedirects)
        var redirects = 0
        builder.addNetworkInterceptor { chain ->
            val response = chain.proceed(chain.request())
            if (options.followRedirects) {
                val location = response.header("Location")
                if (response.isRedirect && location != null && response.request.url.resolve(location) != null) {
                    if (redirects++ >= options.maxRedirects) {
                        response.close()
                        throw ProtocolException("Maximum HTTP redirects exceeded.")
                    }
                }
            }
            response
        }
        trackCall(builder.build().newCall(scopedRequest))
    }

    private fun trackCall(call: Call): Call {
        calls.add(call)
        return TrackedCall(call)
    }

    private inner class TrackedCall(private val delegate: Call) : Call by delegate {
        private fun completed() = synchronized(lock) { calls.remove(delegate) }

        override fun execute(): Response = try {
            trackBody(delegate.execute())
        } catch (error: IOException) {
            completed()
            throw error
        }

        override fun enqueue(callback: Callback) {
            delegate.enqueue(object : Callback {
                override fun onFailure(call: Call, error: IOException) {
                    completed()
                    callback.onFailure(this@TrackedCall, error)
                }

                override fun onResponse(call: Call, response: Response) {
                    callback.onResponse(this@TrackedCall, trackBody(response))
                }
            })
        }

        override fun cancel() {
            delegate.cancel()
            completed()
        }

        override fun clone(): Call = newCall(delegate.request())

        private fun trackBody(response: Response): Response {
            val body = response.body
            if (body == null) {
                completed()
                return response
            }
            val source = object : ForwardingSource(body.source()) {
                override fun read(sink: okio.Buffer, byteCount: Long): Long = try {
                    super.read(sink, byteCount).also { if (it == -1L) completed() }
                } catch (error: IOException) {
                    completed()
                    throw error
                }

                override fun close() {
                    try {
                        super.close()
                    } finally {
                        completed()
                    }
                }
            }.buffer()
            val tracked = object : ResponseBody() {
                override fun contentType(): MediaType? = body.contentType()
                override fun contentLength(): Long = body.contentLength()
                override fun source(): BufferedSource = source
            }
            return response.newBuilder().body(tracked).build()
        }
    }
}
