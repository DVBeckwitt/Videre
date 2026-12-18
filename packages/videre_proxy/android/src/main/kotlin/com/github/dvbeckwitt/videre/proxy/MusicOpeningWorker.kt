package com.github.dvbeckwitt.videre.proxy

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import okhttp3.Call
import okhttp3.HttpUrl
import okhttp3.Request

/** A queue mutation interrupts only this worker's socket, including after
 * headers arrive. The player and downloads keep their own call lifecycles. */
internal class MusicOpeningRequest(
    val id: Long,
    val companionRedirect: Boolean = false,
    val pausedRange: LongRange? = null,
    private val routeCurrent: (() -> Boolean)? = null,
) {
    val wifiOnly: Boolean get() = routeCurrent != null
    @Volatile var cancelled = false
        private set
    private var activeCall: Call? = null
    private var exchanges = 0
    private var companionTarget: HttpUrl? = null

    @Synchronized fun checkCurrent() {
        if (!cancelled && routeCurrent?.invoke() == false) cancel()
        if (cancelled) throw IOException("Music preparation cancelled.")
    }

    @Synchronized fun admitCompanionRedirect(target: HttpUrl) {
        if (!companionRedirect || exchanges != 1 || companionTarget != null) cancel()
        checkCurrent()
        companionTarget = target
    }

    @Synchronized fun beginExchange(target: HttpUrl? = null) {
        // Even OkHttp follow-ups must stay within the speculative range budget.
        if (exchanges != 0 && (exchanges != 1 || companionTarget == null || companionTarget != target)) cancel()
        checkCurrent()
        exchanges++
    }

    fun track(factory: Call.Factory): Call.Factory = object : Call.Factory {
        override fun newCall(request: Request): Call = synchronized(this@MusicOpeningRequest) {
            // A fragmented cache can request a second hole on the same source.
            if (wifiOnly && activeCall != null) cancel()
            checkCurrent()
            val scoped = if (wifiOnly) request.newBuilder()
                .tag(MusicOpeningRequest::class.java, this@MusicOpeningRequest).build() else request
            factory.newCall(scoped).also { activeCall = it }
        }
    }

    @Synchronized fun cancel() {
        cancelled = true
        activeCall?.cancel()
        activeCall = null
    }
}

internal class MusicOpeningWifi(private val connectivity: ConnectivityManager, private val network: Network) {
    fun isCurrent(): Boolean = connectivity.unmeteredWifi() == network

    companion object {
        fun admit(connectivity: ConnectivityManager?): MusicOpeningWifi? =
            connectivity?.unmeteredWifi()?.let { MusicOpeningWifi(connectivity, it) }
    }

    fun watch(cancel: () -> Unit): AutoCloseable {
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (network != this@MusicOpeningWifi.network) cancel()
            }

            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                if (network != this@MusicOpeningWifi.network || !capabilities.isUnmeteredWifi()) cancel()
            }

            override fun onLost(network: Network) {
                if (network == this@MusicOpeningWifi.network) cancel()
            }

            override fun onBlockedStatusChanged(network: Network, blocked: Boolean) {
                if (network == this@MusicOpeningWifi.network && blocked) cancel()
            }
        }
        try {
            connectivity.registerDefaultNetworkCallback(callback)
        } catch (_: RuntimeException) {
            cancel()
        }
        return AutoCloseable { runCatching { connectivity.unregisterNetworkCallback(callback) } }
    }
}

private fun NetworkCapabilities.isUnmeteredWifi(): Boolean =
    hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
        !hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
        hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)

private fun ConnectivityManager.unmeteredWifi(): Network? = try {
    activeNetwork?.takeIf { getNetworkCapabilities(it)?.isUnmeteredWifi() == true }
} catch (_: RuntimeException) { null }

/** Keep only a small signature sample. A cancelled worker replies "missing"
 * even if it read all bytes before its cancellation was observed. */
internal class MusicOpeningSample {
    companion object { const val LIMIT = 64 * 1024 }
    private val prefix = ByteArray(LIMIT)
    private var size = 0

    fun capture(buffer: ByteArray, count: Int) {
        val copy = minOf(count, prefix.size - size)
        if (copy > 0) {
            buffer.copyInto(prefix, size, 0, copy)
            size += copy
        }
    }

    fun result(state: String): ByteArray? =
        if ((state == "buffered" || state == "complete") && size > 0) prefix.copyOf(size) else null
}

/** All engines share the same one-at-a-time budget. The proxy method channel
 * stays available for cancellation and for the playing song's requests. */
internal class MusicOpeningWorker {
    // Each engine can cancel its own current request. Worker admission also
    // accounts for any cancelled request still releasing its cache writer.
    private var current: MusicOpeningRequest? = null

    fun cancel(id: Long? = null) {
        synchronized(lock) {
            val request = current
            if (request != null && (id == null || request.id == id)) request.cancel()
        }
        CompanionMusicOpenings.discard(this, id)
    }

    fun start(call: MethodCall, result: MethodChannel.Result, connectivity: ConnectivityManager?) {
        val uri = call.argument<String>("uri") ?: throw IllegalArgumentException()
        val values = call.argument<Map<*, *>>("playbackCache") ?: throw IllegalArgumentException()
        val headers = call.argument<Map<String, String>>("headers")
        val companionProbe = call.method == "probeCompanionMusicOpening"
        val probe = call.method == "probeMusicOpening" || companionProbe
        val cacheOnly = !probe && call.argument<Boolean>("cacheOnly") == true
        val wifiOnlyIfIdle = probe || call.argument<Boolean>("wifiOnlyIfIdle") == true
        val id = call.argument<Number>("requestId")?.toLong() ?: throw IllegalArgumentException()
        if (cacheOnly) {
            try {
                val offline = DataSource.Factory { throw IOException("Cache-only probe.") }
                result.success(PlaybackMediaCache.warmMusicOpening(uri, values, offline, cacheOnly = true))
            } catch (error: Exception) {
                musicOpeningError(error, values, result)
            }
            return
        }
        val wifi = if (wifiOnlyIfIdle) {
            val network = connectivity?.unmeteredWifi()
            if (connectivity == null || network == null) {
                result.success(if (probe) null else "missing")
                return
            }
            MusicOpeningWifi(connectivity, network)
        } else null
        val request = MusicOpeningRequest(id, companionRedirect = companionProbe, routeCurrent = wifi?.let { it::isCurrent })
        if (companionProbe) {
            val companions = call.argument<Map<*, *>>("mediaCompanions") ?: throw IllegalArgumentException()
            require(headers.isNullOrEmpty())
            startCompanion(request, uri, values, companions, checkNotNull(wifi), result)
            return
        }
        val sample = if (probe) MusicOpeningSample() else null
        enqueue(request, run = {
            wifi?.watch(request::cancel).use {
                request.checkCurrent()
                val gateway = headers?.entries?.singleOrNull { it.key.equals(GATEWAY_CONTEXT_HEADER, true) }?.value
                require(gateway == values["gatewayContext"])
                val upstream = ProxyDataSource.httpFactory(null, headers, uri, null, request)
                PlaybackMediaCache.warmMusicOpening(uri, values, upstream, allowKeyRefresh = !request.wifiOnly,
                    sample = sample, checkCurrent = request::checkCurrent)
            }
        }) { outcome ->
            outcome.fold({ state ->
                result.success(if (sample == null) state else sample.result(state))
            }) { error ->
                musicOpeningError(error as Exception, values, result, uri)
            }
        }
    }

    private fun startCompanion(request: MusicOpeningRequest, uri: String, values: Map<*, *>,
                               companions: Map<*, *>, wifi: MusicOpeningWifi, result: MethodChannel.Result) {
        var prefix: ByteArray? = null
        enqueue(request, run = {
            prefix = PlaybackMediaCache.probeCompanionMusicOpening(this, request, uri, values, companions) { revoked ->
                wifi.watch(revoked)
            }
            if (prefix == null) "missing" else "buffered"
        }) { outcome ->
            outcome.fold({ state -> result.success(prefix.takeIf { state == "buffered" }) }) { error ->
                musicOpeningError(error as Exception, values, result)
            }
        }
    }

    internal fun enqueue(request: MusicOpeningRequest, run: () -> String, reply: (Result<String>) -> Unit) {
        if (!request.wifiOnly) CompanionMusicOpenings.discardCurrent()
        val accepted = synchronized(lock) {
            if (request.wifiOnly && inFlight != 0) return@synchronized false
            if (!request.wifiOnly) wifiRequest?.cancel()
            current?.cancel()
            current = request
            if (request.wifiOnly) wifiRequest = request
            inFlight++
            try {
                worker.execute {
                    val outcome: Result<String> = try {
                        request.checkCurrent()
                        Result.success(run())
                    } catch (error: Exception) {
                        Result.failure(error)
                    } finally {
                        synchronized(lock) { release(request) }
                    }
                    reply(if (request.cancelled) Result.success("missing") else outcome)
                }
                true
            } catch (_: RejectedExecutionException) {
                release(request)
                false
            }
        }
        if (!accepted) reply(Result.success("missing"))
    }

    private fun release(request: MusicOpeningRequest) {
        if (wifiRequest === request) wifiRequest = null
        if (current === request) current = null
        inFlight--
    }

    companion object {
        private val lock = Any()
        private var inFlight = 0
        private var wifiRequest: MusicOpeningRequest? = null
        private val worker = ThreadPoolExecutor(0, 1, 15, TimeUnit.SECONDS,
            ArrayBlockingQueue(8), { task -> Thread(task, "Videre Music preparation") })
    }
}

internal fun musicOpeningError(error: Exception, values: Map<*, *>, result: MethodChannel.Result,
                               progressiveUri: String? = null) {
    val advice = NativeHttpRetryPolicy.retryAfterMillis(error)
    if (advice != null) {
        val accessLimited = generateSequence<Throwable>(error) { it.cause }.take(16)
            .any { it is NerdVpnAccessRequired && it.state == "rateLimited" }
        val stored = if (accessLimited) runCatching {
            val gateway = GatewayContext.parse(values["gatewayContext"] as String)
            (NerdVpnAccess.status(gateway)["retryAt"] as? String)?.let(::parseNerdVpnTimestamp)
        }.getOrNull() else null
        val delay = maxOf((stored ?: 0L) - System.currentTimeMillis(), advice)
        result.error("MUSIC_PREFETCH_RETRY", "Music preparation is waiting to retry.", delay)
    } else if (progressiveUri != null && error is InvalidResponseCodeException &&
        NativeHttpRetryPolicy.isMissingProgressiveUpload(Uri.parse(progressiveUri), error)) {
        result.error("MUSIC_PREFETCH_UPLOAD_UNAVAILABLE", "The source upload is unavailable.", null)
    } else {
        result.error("MUSIC_PREFETCH_FAILED", "The opening audio could not be prepared.", null)
    }
}
