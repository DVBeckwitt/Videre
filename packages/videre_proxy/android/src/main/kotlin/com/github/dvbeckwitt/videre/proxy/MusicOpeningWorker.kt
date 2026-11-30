package com.github.dvbeckwitt.videre.proxy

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
import okhttp3.Request

/** A queue mutation interrupts only this worker's socket, including after
 * headers arrive. The player and downloads keep their own call lifecycles. */
internal class MusicOpeningRequest(val id: Long) {
    private var cancelled = false
    private var activeCall: Call? = null

    @Synchronized fun checkCurrent() {
        if (cancelled) throw IOException("Music preparation cancelled.")
    }

    fun track(factory: Call.Factory): Call.Factory = object : Call.Factory {
        override fun newCall(request: Request): Call = synchronized(this@MusicOpeningRequest) {
            checkCurrent()
            factory.newCall(request).also { activeCall = it }
        }
    }

    @Synchronized fun cancel() {
        cancelled = true
        activeCall?.cancel()
        activeCall = null
    }
}

/** All engines share the same one-at-a-time budget. The proxy method channel
 * stays available for cancellation and for the playing song's requests. */
internal class MusicOpeningWorker {
    private var current: MusicOpeningRequest? = null

    @Synchronized fun cancel(id: Long? = null) {
        val request = current ?: return
        if (id != null && request.id != id) return
        request.cancel()
        current = null
    }

    @Synchronized fun start(call: MethodCall, result: MethodChannel.Result) {
        val uri = call.argument<String>("uri") ?: throw IllegalArgumentException()
        val values = call.argument<Map<*, *>>("playbackCache") ?: throw IllegalArgumentException()
        val headers = call.argument<Map<String, String>>("headers")
        val cacheOnly = call.argument<Boolean>("cacheOnly") == true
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
        cancel()
        val request = MusicOpeningRequest(id)
        current = request
        try {
            worker.execute {
                try {
                    request.checkCurrent()
                    val gateway = headers?.entries?.singleOrNull { it.key.equals(GATEWAY_CONTEXT_HEADER, true) }?.value
                    require(gateway == values["gatewayContext"])
                    val upstream = ProxyDataSource.httpFactory(null, headers, uri, null, request)
                    result.success(PlaybackMediaCache.warmMusicOpening(uri, values, upstream,
                        checkCurrent = request::checkCurrent))
                } catch (error: Exception) {
                    musicOpeningError(error, values, result, uri)
                } finally {
                    synchronized(this) { if (current === request) current = null }
                }
            }
        } catch (_: RejectedExecutionException) {
            current = null
            result.success("missing")
        }
    }

    companion object {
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
