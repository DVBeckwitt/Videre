package com.github.dvbeckwitt.videre.proxy

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.TransferListener
import java.io.EOFException
import java.io.IOException
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import okhttp3.HttpUrl
import okhttp3.Interceptor
import okhttp3.Response

/** Only the explicitly opted-in opening can make this one extra exchange.
 * Keep redirects disabled in OkHttp so hidden follow-ups cannot use this budget. */
internal class CompanionMusicOpeningRedirect : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val opening = request.tag(MusicOpeningRequest::class.java)
        if (opening?.companionRedirect != true) return chain.proceed(request)
        val scope = request.tag(SelectedOriginScope::class.java) ?: throw SelectedOriginBlocked()
        val grant = scope.companions ?: throw SelectedOriginBlocked()
        if (request.method != "GET" || request.body != null || !sameOrigin(grant.origin, request.url) ||
            !wholeOpeningMedia(request.url)) throw SelectedOriginBlocked()
        grant.requireDestination(request.url)

        val response = chain.proceed(request)
        if (response.code != 307 || NativeHttpRetryPolicy.hasCooldown(response.code, response.headers.toMultimap())) {
            return response
        }
        val target = response.use {
            it.headers.values("Location").singleOrNull()?.let(request.url::resolve)
                ?: throw SelectedOriginBlocked()
        }
        if (!grant.permitsCompanion(target) || !wholeOpeningMedia(target)) throw SelectedOriginBlocked()
        grant.requireDestination(target)
        opening.checkCurrent()
        if (CompanionMusicEdgeCooldowns.active(grant.account, target)) throw CompanionMusicEdgeCoolingDown()
        opening.admitCompanionRedirect(target)
        val follow = request.newBuilder().url(target).build()
        val headerScope = request.tag(SourceHeaderScope::class.java)
        return chain.proceed(grant.prepareRequest(follow, headerScope?.names.orEmpty())).also {
            NativeHttpRetryPolicy.retryAfterMillis(it.code, it.headers.toMultimap())?.let { delay ->
                CompanionMusicEdgeCooldowns.remember(grant.account, target, delay)
            }
        }
    }
}

internal fun wholeOpeningMedia(url: HttpUrl): Boolean =
    url.isHttps && url.fragment == null && "videoplayback" in url.pathSegments &&
        !isAccountRoute(url) && mediaSliceParameters(url).isEmpty()

internal fun companionOpeningDataSpecHeaders(headers: Map<String, String>): Boolean =
    headers.isEmpty() || headers.entries.singleOrNull()?.let {
        it.key.equals("Icy-MetaData", true) && it.value == "1"
    } == true

internal data class CompanionMusicOpeningIdentity(
    val profileKey: String,
    val uri: String,
    val rendition: String,
    val byteLength: Long,
)

/** The response must contain the whole representation starting at byte zero.
 * A partial response cannot provide the same-response continuation. */
internal fun readCompanionMusicPrefix(
    response: Response,
    grant: MediaCompanions,
    byteLength: Long,
    checkCurrent: () -> Unit,
): ByteArray? {
    val destination = response.request.url
    NativeHttpRetryPolicy.retryAfterMillis(response.code, response.headers.toMultimap())?.let {
        if (sameOrigin(grant.origin, destination)) throw CompanionMusicOpeningCooldown(it)
        return null
    }
    if (!grant.permitsCompanion(destination) || !wholeOpeningMedia(destination)) return null
    val ranges = response.headers.values("Content-Range")
    val whole = when (response.code) {
        200 -> ranges.isEmpty()
        206 -> ranges.singleOrNull().equals("bytes 0-${byteLength - 1}/$byteLength", true)
        else -> false
    }
    if (!whole) return null
    val body = response.body ?: return null
    val lengths = response.headers.values("Content-Length")
    val encodings = response.headers.values("Content-Encoding")
    val type = body.contentType()
    if (lengths.singleOrNull()?.toLongOrNull() != byteLength || body.contentLength() != byteLength ||
        response.headers.names().any { it.startsWith("icy-", true) } ||
        encodings.isNotEmpty() && !encodings.singleOrNull().equals("identity", true) ||
        type == null || "${type.type}/${type.subtype}" !in openingContentTypes) return null

    val prefix = ByteArray(minOf(byteLength, CachedMusicSong.OPENING_LIMIT).toInt())
    val input = body.byteStream()
    var read = 0
    while (read < prefix.size) {
        checkCurrent()
        val count = input.read(prefix, read, prefix.size - read)
        if (count <= 0) throw EOFException("Incomplete companion Music opening.")
        read += count
    }
    checkCurrent()
    return prefix
}

private val openingContentTypes = setOf(
    "audio/mp4", "audio/mpeg", "audio/webm", "audio/ogg", "audio/aac", "audio/opus",
    "video/mp4", "video/webm", "application/octet-stream",
)

internal class CompanionMusicOpeningCooldown(val millis: Long) : IOException("Music preparation is waiting to retry.")
internal class CompanionMusicEdgeCoolingDown : IOException("Companion Music preparation is waiting to retry.")

/** A refusal at an external host never delays the frontend's metadata or
 * foreground playback. Honor that host's delay on future speculative redirects. */
private object CompanionMusicEdgeCooldowns {
    private data class Key(val account: MediaCompanionAccount, val host: String, val port: Int)
    private val until = LinkedHashMap<Key, Long>()

    @Synchronized fun active(account: MediaCompanionAccount, target: HttpUrl): Boolean {
        prune(System.nanoTime())
        return until.containsKey(Key(account, target.host, target.port))
    }

    @Synchronized fun remember(account: MediaCompanionAccount, target: HttpUrl, millis: Long) {
        val now = System.nanoTime()
        prune(now)
        val key = Key(account, target.host, target.port)
        if (key !in until && until.size >= 64) until.remove(until.keys.first())
        until[key] = now + TimeUnit.MILLISECONDS.toNanos(millis)
    }

    private fun prune(now: Long) {
        until.entries.removeAll { now - it.value >= 0L }
    }
}

/** At most one unclaimed response in the process. A claim transfers response
 * ownership to the guarded reader exactly once. Neither path touches the span cache. */
internal object CompanionMusicOpenings {
    private const val WINDOW_SECONDS = 8L
    private val lock = Any()
    private val scheduler = ScheduledThreadPoolExecutor(1) { task ->
        Thread(task, "Videre companion Music opening").apply { isDaemon = true }
    }.apply { removeOnCancelPolicy = true }
    private var slot: Offer? = null

    internal class Offer(
        val owner: MusicOpeningWorker,
        val request: MusicOpeningRequest,
        val identity: CompanionMusicOpeningIdentity,
        val grant: MediaCompanions,
        val admit: () -> Unit,
    ) {
        var lifetime: ScheduledFuture<*>? = null
        var expiresAt = 0L
        var wifiWatch: AutoCloseable? = null
        var lease: CompanionOpeningDataSource? = null
    }

    fun begin(offer: Offer) {
        val retired = synchronized(lock) {
            slot.also {
                slot = offer
                arm(offer)
            }
        }
        retired?.let(::abort)
    }

    fun watch(offer: Offer, watcher: AutoCloseable) {
        val attached = synchronized(lock) {
            (slot === offer).also { if (it) offer.wifiWatch = watcher }
        }
        if (!attached) watcher.close()
    }

    fun complete(offer: Offer, response: Response, prefix: ByteArray): Boolean = synchronized(lock) {
        if (slot !== offer || offer.request.cancelled || expired(offer)) return@synchronized false
        offer.lease = CompanionOpeningDataSource(response, prefix, offer.identity.byteLength, offer.request::cancel)
        arm(offer)
        true
    }

    fun take(id: Long, identity: CompanionMusicOpeningIdentity, grant: MediaCompanions): CompanionOpeningDataSource? {
        val offer = remove {
            it.request.id == id && it.identity == identity && it.grant.includes(grant) &&
                grant.includes(it.grant) && it.lease != null
        } ?: return null
        val lease = checkNotNull(offer.lease)
        if (expired(offer)) {
            abort(offer)
            return null
        }
        try {
            releaseWatch(offer)
            offer.request.checkCurrent()
            offer.admit()
            return lease
        } catch (_: IOException) {
            abort(offer)
            return null
        } catch (_: IllegalStateException) {
            abort(offer)
            return null
        }
    }

    fun discard(offer: Offer) {
        remove { it === offer }?.let(::abort)
    }

    fun failed(offer: Offer) {
        remove { it === offer }?.let(::releaseWatch)
    }

    fun discard(owner: MusicOpeningWorker, id: Long?) {
        remove { it.owner === owner && (id == null || id == it.request.id) }?.let(::abort)
    }

    fun discardCurrent() {
        remove { true }?.let(::abort)
    }

    fun revokeAccount(accountKey: String) {
        remove { it.grant.gateway.key == accountKey }?.let(::abort)
    }

    fun revokeProfile(profileKey: String) {
        remove { it.identity.profileKey == profileKey }?.let(::abort)
    }

    fun revokeCompanions(accounts: Set<MediaCompanionAccount>) {
        remove { it.grant.account in accounts && !MediaCompanionGrants.isCurrent(it.grant) }?.let(::abort)
    }

    private fun arm(offer: Offer) {
        offer.lifetime?.cancel(false)
        val expires = System.nanoTime() + TimeUnit.SECONDS.toNanos(WINDOW_SECONDS)
        offer.expiresAt = expires
        offer.lifetime = scheduler.schedule({
            remove { it === offer && offer.expiresAt == expires }?.let(::abort)
        }, WINDOW_SECONDS, TimeUnit.SECONDS)
    }

    private fun expired(offer: Offer): Boolean = System.nanoTime() - offer.expiresAt >= 0L

    private fun remove(matches: (Offer) -> Boolean): Offer? = synchronized(lock) {
        slot?.takeIf(matches)?.also { slot = null }
    }

    private fun releaseWatch(offer: Offer) {
        offer.lifetime?.cancel(false)
        offer.wifiWatch?.close()
    }

    private fun abort(offer: Offer) {
        offer.request.cancel()
        releaseWatch(offer)
        runCatching { offer.lease?.close() }
    }
}

/** The response was validated with the original request and has already supplied
 * [prefix]. An ordinary immediate handoff can continue the same response.
 * A paused READY lease closes the body and keeps the existing prefix in memory;
 * foreground continuation uses the admitted source at the exact byte offset. */
internal class CompanionOpeningDataSource(
    private val response: Response,
    private val prefix: ByteArray,
    private val byteLength: Long,
    private val cancelResponse: (() -> Unit)? = null,
) : DataSource {
    private val listeners = mutableListOf<TransferListener>()
    private var spec: DataSpec? = null
    private var remaining = 0L
    private var offset = 0
    private var openedTail = false
    var preview: PausedPlaybackLease? = null
    var foregroundTail: DataSource.Factory? = null
    @Volatile private var sealed = false
    private var reopened: DataSource? = null

    fun cancelBody() {
        sealed = true
        cancelResponse?.invoke()
        response.close()
    }

    override fun open(dataSpec: DataSpec): Long {
        check(spec == null)
        remaining = if (dataSpec.length == C.LENGTH_UNSET.toLong()) byteLength else minOf(dataSpec.length, byteLength)
        spec = dataSpec
        listeners.forEach { it.onTransferInitializing(this, dataSpec, false) }
        listeners.forEach { it.onTransferStart(this, dataSpec, false) }
        return remaining
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        val active = checkNotNull(spec)
        if (length == 0) return 0
        if (remaining == 0L) return C.RESULT_END_OF_INPUT
        val requested = minOf(length.toLong(), remaining).toInt()
        val isTail = this.offset == prefix.size
        val count = if (isTail) {
            preview?.awaitPromotion()
            if (!openedTail) {
                openedTail = true
                listeners.forEach { it.onTransferInitializing(this, active, true) }
                listeners.forEach { it.onTransferStart(this, active, true) }
            }
            if (sealed && reopened == null) {
                val reader = checkNotNull(foregroundTail).createDataSource()
                val tail = active.subrange(prefix.size.toLong(), remaining)
                try {
                    val resolved = reader.open(tail)
                    if (resolved != C.LENGTH_UNSET.toLong() && resolved != remaining)
                        throw EOFException("Incomplete companion Music continuation.")
                    validatePausedContinuation(reader.responseHeaders, tail.position until tail.position + remaining, byteLength)
                } catch (error: IOException) {
                    reader.close()
                    throw error
                }
                reopened = reader
            }
            val count = reopened?.read(buffer, offset, requested)
                ?: checkNotNull(response.body).byteStream().read(buffer, offset, requested)
            if (count <= 0) throw EOFException("Incomplete companion Music response.")
            count
        } else {
            minOf(requested, prefix.size - this.offset).also {
                prefix.copyInto(buffer, offset, this.offset, this.offset + it)
                this.offset += it
            }
        }
        remaining -= count
        listeners.forEach { it.onBytesTransferred(this, active, isTail, count) }
        return count
    }

    override fun getUri(): Uri = Uri.parse(response.request.url.toString())
    override fun getResponseHeaders(): Map<String, List<String>> = response.headers.toMultimap()
    override fun addTransferListener(transferListener: TransferListener) { listeners.add(transferListener) }

    override fun close() {
        val active = spec
        spec = null
        try {
            try { reopened?.close() } finally { response.close() }
        } finally {
            if (active != null) {
                if (openedTail) listeners.forEach { it.onTransferEnd(this, active, true) }
                listeners.forEach { it.onTransferEnd(this, active, false) }
            }
        }
    }
}
