package com.github.dvbeckwitt.videre.proxy

import android.util.Log
import androidx.media3.common.C
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.TransferListener
import java.io.IOException
import java.util.UUID
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import okhttp3.Response

/** Fixed reason codes only: no source URLs, request data, credentials or lease IDs. */
internal fun pausedProxyLog(music: Boolean?, stage: String, reason: String,
                            status: Int? = null, bytes: Long? = null, requests: Int? = null) {
    val mode = when (music) { true -> "music"; false -> "watch"; null -> "unknown" }
    val message = buildString {
        append("PAUSED_PROXY mode=$mode stage=$stage reason=$reason")
        status?.let { append(" status=$it") }
        bytes?.let { append(" bytes=$it") }
        requests?.let { append(" requests=$it") }
    }
    // Android's Log stub is unavailable in the plain JVM tests.
    runCatching { Log.i("ViderePausedProxy", message) }
}

/** The loading threads hold the lease directly. Only the pending lease occupies the shared slot. */
internal object PausedPlayback {
    const val TOKEN = "pausedPlaybackToken"
    const val WINDOW_SECONDS = 8L
    const val READY_HOLD_SECONDS = 8L
    private val lock = Any()
    private val expiry = ScheduledThreadPoolExecutor(1) { task ->
        Thread(task, "Videre paused playback").apply { isDaemon = true }
    }.apply { removeOnCancelPolicy = true }
    private var pending: PausedPlaybackLease? = null

    fun begin(owner: Any, wifi: MusicOpeningWifi, uri: String, values: Map<*, *>,
              companions: MediaCompanions?, mediaUris: Set<String>, profileKey: String, accountKey: String?,
              music: Boolean, admit: () -> Unit): String? {
        val lease = synchronized(lock) {
            if (pending != null) {
                pausedProxyLog(music, "begin", "busy")
                return null
            }
            if (!wifi.isCurrent()) {
                pausedProxyLog(music, "begin", "no_wifi")
                return null
            }
            PausedPlaybackLease(UUID.randomUUID().toString(), owner, uri, values, companions, mediaUris,
                profileKey, accountKey, music, wifi::isCurrent, admit).also { pending = it }
        }
        pausedProxyLog(music, "begin", "granted")
        val watchdog = expiry.schedule({ expire(lease) }, WINDOW_SECONDS, TimeUnit.SECONDS)
        val networkWatch = wifi.watch {
            // Block loading threads as soon as the platform callback arrives;
            // registry cleanup and socket cancellation may take longer.
            lease.invalidateRoute()
            cancelMatching("route_changed") { it === lease }
        }
        lease.watch(AutoCloseable {
            watchdog.cancel(false)
            networkWatch.close()
        })
        // A route change could have happened between admission and callback
        // registration. Recheck before publishing the lease to either player.
        if (!lease.checkFreshRoute()) cancelMatching("route_changed") { it === lease }
        return synchronized(lock) { lease.token.takeIf { pending === lease } }
    }

    private fun expire(lease: PausedPlaybackLease) {
        synchronized(lock) {
            if (pending !== lease) return
            val remaining = lease.remainingNanos()
            if (remaining > 0L) {
                // The READY transition may have armed the additional bounded hold.
                expiry.schedule({ expire(lease) }, remaining, TimeUnit.NANOSECONDS)
                return
            }
        }
        cancelMatching("expired") { it === lease }
    }

    fun requirePending(token: Any?): PausedPlaybackLease = synchronized(lock) {
        pending?.takeIf { it.token == token } ?: run {
            pausedProxyLog(null, "source", "not_current")
            throw IOException("Paused playback expired.")
        }
    }

    fun promote(owner: Any, token: String): Boolean {
        val lease = synchronized(lock) {
            pending?.takeIf { it.owner === owner && it.token == token }
        } ?: run {
            pausedProxyLog(true, "promote", "not_current")
            return false
        }
        return promote(lease)
    }

    fun promote(lease: PausedPlaybackLease): Boolean {
        return try {
            lease.admit(force = true)
            if (!lease.checkFreshRoute()) {
                cancelMatching("route_changed") { it === lease }
                return false
            }
            val promoted = synchronized(lock) {
                if (pending !== lease || !lease.previewClosed() || !lease.promoteVerified()) false else {
                    pending = null
                    true
                }
            }
            if (promoted) lease.stopWatching()
            pausedProxyLog(lease.music, "promote", if (promoted) "promoted" else "not_current")
            promoted
        } catch (_: Exception) {
            pausedProxyLog(lease.music, "promote", "admission_failed")
            cancelMatching("admission_failed") { it === lease }
            false
        }
    }

    fun markReady(owner: Any, token: String): Boolean {
        val lease = synchronized(lock) {
            pending?.takeIf { it.owner === owner && it.token == token }
        } ?: run {
            pausedProxyLog(true, "source", "not_current")
            return false
        }
        return markReady(lease)
    }

    fun markReady(lease: PausedPlaybackLease): Boolean = try {
        lease.admit(force = true)
        val current = synchronized(lock) { pending === lease }
        val ready = current && lease.markReady() && synchronized(lock) { pending === lease }
        pausedProxyLog(lease.music, "source", if (ready) "ready" else "not_current")
        ready
    } catch (_: Exception) {
        pausedProxyLog(lease.music, "source", "admission_failed")
        cancelMatching("admission_failed") { it === lease }
        false
    }

    fun cancel(owner: Any, token: String? = null, reason: String = "client_cancelled") =
        cancelMatching(reason) { it.owner === owner && (token == null || it.token == token) }

    fun revokeAccount(key: String) = cancelMatching("account_revoked") { it.accountKey == key }
    fun revokeProfile(key: String) = cancelMatching("profile_revoked") { it.profileKey == key }
    fun revokeCompanions(accounts: Set<MediaCompanionAccount>) =
        cancelMatching("companion_revoked") { lease ->
            lease.companions?.let { it.account in accounts && !MediaCompanionGrants.isCurrent(it) } == true
        }

    fun invalidate() = cancelMatching("cache_invalidated") { true }

    private fun cancelMatching(reason: String, matches: (PausedPlaybackLease) -> Boolean) {
        val lease = synchronized(lock) {
            pending?.takeIf(matches)?.also { pending = null }
        }
        lease?.let {
            it.cancel()
            pausedProxyLog(it.music, "end", reason)
        }
    }
}

internal class PausedPlaybackLease(
    val token: String,
    val owner: Any,
    val uri: String,
    private val values: Map<*, *>,
    val companions: MediaCompanions?,
    private val mediaUris: Set<String>,
    val profileKey: String,
    val accountKey: String?,
    val music: Boolean,
    private val routeCurrent: () -> Boolean,
    private val admission: () -> Unit,
) {
    private val lock = java.lang.Object()
    private var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(PausedPlayback.WINDOW_SECONDS)
    private var ready = false
    private var promoted = false
    private var cancelled = false
    private var routeInvalidated = false
    private var watch: AutoCloseable? = null
    private var bytesRemaining = BYTE_BUDGET
    private var readableBytes = BYTE_BUDGET
    private var exchangesRemaining = 12
    private val cancellations = mutableSetOf<() -> Unit>()

    fun admitsSource(source: String, sourceValues: Map<*, *>, companionSource: MediaCompanions?) =
        uri == source && values == sourceValues.filterKeys { it != PausedPlayback.TOKEN } &&
            (companions == null && companionSource == null ||
                companions != null && companionSource != null &&
                companions.includes(companionSource) && companionSource.includes(companions))

    fun admit(force: Boolean = false) {
        if (readingSpeculatively() || force) admission()
    }

    fun canPromotePlayback(): Boolean = synchronized(lock) { promoted }

    fun readLimit(position: Long, length: Int): Int = synchronized(lock) {
        checkCurrent()
        if (promoted) return@synchronized length
        if (ready) return@synchronized 0
        if (music) {
            return@synchronized minOf(length.toLong(), (CachedMusicSong.OPENING_LIMIT - position).coerceAtLeast(0L)).toInt()
        }
        val limit = minOf(length.toLong(), readableBytes).toInt()
        readableBytes -= limit
        limit
    }

    fun releaseReadLimit(unused: Int) = synchronized(lock) {
        if (!music && !promoted) readableBytes += unused
    }

    fun readingSpeculatively(): Boolean = synchronized(lock) {
        checkCurrent()
        !promoted
    }

    fun admitsRead(spec: DataSpec) = spec.httpMethod == DataSpec.HTTP_METHOD_GET &&
        spec.httpBody == null && spec.uri.toString() in mediaUris &&
        companionOpeningDataSpecHeaders(spec.httpRequestHeaders)

    /** Reserve the actual HTTP range before creating a call. Reservations are
     * never returned to the shared budget, including incomplete transfers. */
    fun reserve(position: Long, length: Long): Long = synchronized(lock) {
        checkCurrent()
        if (promoted || ready || music || exchangesRemaining == 0 || bytesRemaining == 0L ||
            position !in 0L..(Long.MAX_VALUE - MAX_EXCHANGE_BYTES)) return@synchronized 0L
        val count = minOf(if (length < 0L) MAX_EXCHANGE_BYTES else length, MAX_EXCHANGE_BYTES, bytesRemaining)
        if (count > 0) {
            exchangesRemaining--
            bytesRemaining -= count
            pausedProxyLog(music, "range", "range_reserved", bytes = count, requests = 12 - exchangesRemaining)
        }
        count
    }

    /** ConnectivityManager is a Binder boundary. Only admission, a real
     * speculative HTTP exchange and READY/promotion refresh it synchronously. */
    fun checkFreshRoute(): Boolean {
        if (!routeCurrent()) {
            invalidateRoute()
            return false
        }
        return synchronized(lock) { !routeInvalidated && !cancelled }
    }

    fun invalidateRoute() = synchronized(lock) {
        routeInvalidated = true
        lock.notifyAll()
    }

    fun routeStillAllowed(): Boolean {
        synchronized(lock) {
            if (cancelled || ready) return false
            if (promoted) return true
            if (!validPreview()) return false
        }
        if (!checkFreshRoute()) return false
        return synchronized(lock) { !cancelled && !ready && (promoted || validPreview()) }
    }

    fun previewClosed() = synchronized(lock) { ready }

    fun remainingNanos() = synchronized(lock) { deadline - System.nanoTime() }

    /** READY is one transition only. No extra speculative exchange or read is
     * admitted during the hold; waiting loaders keep their original offset. */
    fun markReady(): Boolean {
        if (!checkFreshRoute()) return false
        val active = synchronized(lock) {
            if (cancelled || promoted || !validPreview()) return false
            if (ready) return true
            ready = true
            deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(PausedPlayback.READY_HOLD_SECONDS)
            lock.notifyAll()
            cancellations.toList().also { cancellations.clear() }
        }
        // Media reads recognise this deliberate shutdown and resume only after
        // promotion. No response body survives the memory-only READY hold.
        active.forEach { runCatching(it) }
        return true
    }

    fun awaitPromotion() = synchronized(lock) {
        if (!promoted) pausedProxyLog(music, "read", "parked")
        val waited = !promoted
        while (!promoted) {
            checkCurrent()
            val remaining = deadline - System.nanoTime()
            if (remaining <= 0L) throw IOException("Paused playback expired.")
            try {
                TimeUnit.NANOSECONDS.timedWait(lock, remaining)
            } catch (error: InterruptedException) {
                Thread.currentThread().interrupt()
                throw IOException("Paused playback interrupted.", error)
            }
        }
        if (waited) pausedProxyLog(music, "read", "resumed")
    }

    fun promote(): Boolean = checkFreshRoute() && promoteVerified()

    /** The registry verifies the route before taking its own lock. The
     * callback-revoked flag and deadline are rechecked at the transition. */
    fun promoteVerified(): Boolean = synchronized(lock) {
        if (cancelled || !validPreview()) return@synchronized false
        promoted = true
        cancellations.clear()
        lock.notifyAll()
        true
    }

    fun watch(watcher: AutoCloseable) {
        val release = synchronized(lock) {
            if (cancelled || promoted) true else {
                watch = watcher
                false
            }
        }
        if (release) watcher.close()
    }

    fun stopWatching() = synchronized(lock) { watch.also { watch = null } }?.close()

    fun track(cancel: () -> Unit) {
        val release = synchronized(lock) { if (cancelled || ready) true else {
            if (!promoted) cancellations.add(cancel)
            false
        } }
        if (release) cancel()
    }

    fun untrack(cancel: () -> Unit) = synchronized(lock) { cancellations.remove(cancel) }

    fun cancel() {
        val active = synchronized(lock) {
            if (promoted || cancelled) return
            cancelled = true
            lock.notifyAll()
            cancellations.toList().also { cancellations.clear() }
        }
        active.forEach { runCatching(it) }
        stopWatching()
    }

    // Media3 parsers frequently read one or a few bytes at a time. A local
    // deadline/callback check must not perform two Binder transactions per
    // read. The watching callback revokes immediately during route changes.
    private fun validPreview() = !routeInvalidated && deadline - System.nanoTime() > 0L

    private fun checkCurrent() {
        if (cancelled || (!promoted && !validPreview())) throw IOException("Paused playback expired.")
    }

    private companion object {
        const val BYTE_BUDGET = 2L * 1024 * 1024
        const val MAX_EXCHANGE_BYTES = 768L * 1024
    }
}

/** Media3 sees the original byte extent. When a bounded opening runs out, wait
 * for selection then continue at that exact offset without resetting the decoder. */
internal class PausedPlaybackDataSource(
    private val lease: PausedPlaybackLease,
    private val activeFactory: DataSource.Factory,
    private val previewFactory: (MusicOpeningRequest) -> DataSource.Factory,
) : DataSource {
    private var source: DataSource? = null
    private var original: DataSpec? = null
    private var opening: MusicOpeningRequest? = null
    private var cancelOpening: (() -> Unit)? = null
    private var position = 0L
    private var previewBytes = 0L
    private var endOfResource = false
    private val listeners = mutableListOf<TransferListener>()

    private var resourceLength: Long? = null

    override fun open(dataSpec: DataSpec): Long {
        original = dataSpec
        lease.admit()
        if (!lease.readingSpeculatively()) return openActive(dataSpec)
        if (!lease.admitsRead(dataSpec)) {
            pausedProxyLog(lease.music, "source", "media_not_admitted")
            throw IOException("Unadmitted paused media request.")
        }
        return openBounded(dataSpec)
    }

    private fun openBounded(spec: DataSpec): Long {
        val remainder = resourceLength?.minus(spec.position)
        val requested = if (remainder == null) spec.length else
            if (spec.length == C.LENGTH_UNSET.toLong()) remainder else minOf(spec.length, remainder)
        previewBytes = lease.reserve(spec.position, requested)
        if (previewBytes == 0L) {
            if (!lease.previewClosed()) pausedProxyLog(lease.music, "range", "budget_exhausted")
            lease.awaitPromotion()
            return openActive(spec)
        }
        val range = spec.position until spec.position + previewBytes
        val request = MusicOpeningRequest(0L, routeCurrent = lease::routeStillAllowed, pausedRange = range)
        opening = request
        val cancel = request::cancel
        cancelOpening = cancel
        lease.track(cancel)
        try {
            val opened = create(previewFactory(request))
            opened.open(spec.buildUpon().setLength(previewBytes).build())
            val extent = pausedRangeExtent(opened.responseHeaders, range)
                ?: throw IOException("Unproved paused media length.")
            val knownLength = resourceLength
            if (knownLength != null && knownLength != extent.totalLength)
                throw IOException("Paused media extent changed.")
            resourceLength = extent.totalLength
            previewBytes = extent.length
            endOfResource = extent.atEnd
            val remaining = extent.totalLength - spec.position
            return if (spec.length == C.LENGTH_UNSET.toLong()) remaining else minOf(spec.length, remaining)
        } catch (error: IOException) {
            if (!lease.previewClosed()) {
                pausedProxyLog(lease.music, "range", "open_failed")
                throw error
            }
            return resume(spec)
        }
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        lease.admit()
        val spec = checkNotNull(original)
        if (opening == null) return checkNotNull(source).read(buffer, offset, length)
        if (previewBytes == 0L && (endOfResource || spec.length == position)) return C.RESULT_END_OF_INPUT
        if (lease.previewClosed()) {
            resume(spec.subrange(position))
            return checkNotNull(source).read(buffer, offset, length)
        }
        if (previewBytes == 0L) {
            release()
            // An extractor may require a second contiguous range before it
            // reaches READY. Every exchange still reserves from the shared cap.
            openBounded(spec.subrange(position))
            if (opening == null) return checkNotNull(source).read(buffer, offset, length)
        }
        val count = try {
            checkNotNull(source).read(buffer, offset, minOf(length.toLong(), previewBytes, 64L * 1024).toInt())
        } catch (error: IOException) {
            if (!lease.previewClosed()) {
                pausedProxyLog(lease.music, "read", "read_failed")
                throw error
            }
            resume(spec.subrange(position))
            return checkNotNull(source).read(buffer, offset, length)
        }
        if (count <= 0) {
            if (lease.previewClosed()) {
                resume(spec.subrange(position))
                return checkNotNull(source).read(buffer, offset, length)
            }
            pausedProxyLog(lease.music, "read", "read_failed")
            throw IOException("Incomplete paused media opening.")
        }
        // A callback or deadline can revoke the lease while the socket is
        // returning a buffer. Do not deliver those bytes after invalidation.
        lease.admit()
        position += count
        previewBytes -= count
        return count
    }

    private fun resume(spec: DataSpec): Long {
        release()
        lease.awaitPromotion()
        return openActive(spec)
    }

    private fun openActive(spec: DataSpec): Long {
        lease.admit(force = true)
        val opened = create(activeFactory)
        val resolved = opened.open(spec)
        resourceLength?.let { total ->
            val remainder = total - spec.position
            val requested = if (spec.length == C.LENGTH_UNSET.toLong()) remainder else minOf(spec.length, remainder)
            try {
                validatePausedContinuation(opened.responseHeaders, spec.position until spec.position + requested, total)
            } catch (error: IOException) {
                release()
                throw error
            }
        }
        return resolved
    }

    private fun create(factory: DataSource.Factory): DataSource = factory.createDataSource().also {
        source = it
        listeners.forEach(it::addTransferListener)
    }

    override fun getUri() = source?.uri
    override fun getResponseHeaders() = source?.responseHeaders.orEmpty()
    override fun addTransferListener(listener: TransferListener) { listeners.add(listener) }

    override fun close() {
        try { release() } finally {
            original = null
            position = 0L
            previewBytes = 0L
            endOfResource = false
            resourceLength = null
        }
    }

    private fun release() {
        try { source?.close() } finally {
            source = null
            opening = null
            cancelOpening?.let(lease::untrack)
            cancelOpening = null
        }
    }
}

internal data class PausedRangeExtent(val length: Long, val atEnd: Boolean, val totalLength: Long)

internal fun pausedRangeExtent(headers: Map<String, List<String>>, range: LongRange): PausedRangeExtent? {
    fun values(name: String) = headers.entries.filter { it.key.equals(name, true) }.flatMap { it.value }
    val encoding = values("Content-Encoding")
    val lengths = values("Content-Length")
    val ranges = values("Content-Range")
    if (encoding.size > 1 || encoding.singleOrNull()?.equals("identity", true) == false ||
        lengths.size > 1 || ranges.size > 1) return null
    val length = lengths.singleOrNull()?.let {
        it.takeIf { it.isNotEmpty() && it.all(Char::isDigit) }?.toLongOrNull() ?: return null
    }
    val maximum = range.last - range.first + 1
    if (length != null && (length <= 0L || length > maximum)) return null
    val contentRange = ranges.singleOrNull()
    if (contentRange == null) return if (range.first == 0L && length != null) PausedRangeExtent(length, true, length) else null
    val match = pausedContentRange.matchEntire(contentRange) ?: return null
    val first = match.groupValues[1].toLongOrNull() ?: return null
    val last = match.groupValues[2].toLongOrNull() ?: return null
    val total = match.groupValues[3].toLongOrNull() ?: return null
    if (first != range.first || last < first || total <= last ||
        last != minOf(range.last, total - 1)) return null
    val extent = last - first + 1
    if (extent <= 0L || extent > maximum || (length != null && length != extent)) return null
    // HTTP/2 or chunked 206 may omit Content-Length. The exact Content-Range
    // supplies the byte bound and the established media guard bounds the body.
    return PausedRangeExtent(extent, last == total - 1, total)
}

/** The foreground media guard has already checked the byte coordinates. A
 * resumed decoder additionally requires the same extent proved by its prefix. */
internal fun validatePausedContinuation(headers: Map<String, List<String>>, range: LongRange, totalLength: Long) {
    if (range.isEmpty()) throw IOException("Paused media extent changed.")
    val extent = pausedRangeExtent(headers, range)
        // A complete 200 without Content-Range can also satisfy the range;
        // Media3 skips from byte zero. A 206 cannot use this fallback.
        ?: if (headers.keys.none { it.equals("Content-Range", true) }) {
            pausedRangeExtent(headers, 0L until totalLength)?.takeIf { it.atEnd }
        } else null
    if (extent?.totalLength != totalLength) throw IOException("Paused media extent changed.")
}

internal fun validatePausedRangeResponse(response: Response, range: LongRange, cancel: () -> Unit = {}): Response {
    pausedProxyLog(false, "range", "http_status", status = response.code)
    if (!response.isSuccessful) return response
    val ranges = response.headers.values("Content-Range")
    if ((response.code == 206 && ranges.size == 1 || response.code == 200 && ranges.isEmpty()) &&
        pausedRangeExtent(response.headers.toMultimap(), range) != null) {
        pausedProxyLog(false, "range", "range_valid")
        return response
    }
    pausedProxyLog(false, "range", "range_invalid")
    cancel()
    response.close()
    throw IOException("Unproved paused media range.")
}

private val pausedContentRange = Regex("""bytes ([0-9]+)-([0-9]+)/([0-9]+)""", RegexOption.IGNORE_CASE)
