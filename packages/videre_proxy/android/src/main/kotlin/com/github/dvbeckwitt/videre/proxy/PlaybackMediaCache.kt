package com.github.dvbeckwitt.videre.proxy

import android.content.Context
import android.net.Uri
import android.os.SystemClock
import androidx.media3.common.C
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.ByteArrayDataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.PlaceholderDataSource
import androidx.media3.datasource.TransferListener
import androidx.media3.datasource.cache.Cache
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.CacheDataSink
import androidx.media3.datasource.cache.ContentMetadataMutations
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import java.io.File
import java.io.IOException
import java.util.WeakHashMap
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** Request roles are supplied by Media3's source factories, never inferred from an opaque child URL. */
enum class PlaybackCacheRequest {
    PROGRESSIVE,
    ADAPTIVE_MEDIA,
    ADAPTIVE_UNTYPED,
    BYPASS,
}

/** One private byte-span cache shared by both native players; never downloaded files. */
object PlaybackMediaCache {
    private const val DEFAULT_BYTES = 512L * 1024 * 1024
    private const val MIN_BYTES = 64L * 1024 * 1024
    private const val MAX_BYTES = 4L * 1024 * 1024 * 1024
    private val lock = Any()
    private var application: Context? = null
    private var enabled = true
    private var maxBytes = DEFAULT_BYTES
    private var generation = 0L
    private var transitioning = false
    private val profileGenerations = mutableMapOf<String, Long>()
    private val accountGenerations = mutableMapOf<String, Long>()
    private var cache: SimpleCache? = null
    private val readers = mutableSetOf<GuardedSource>()
    // Guarded by lock. Decoder callbacks may outlive their readers.
    private val pendingMusicProofs = WeakHashMap<MusicProof, String>()
    private val musicProofWriter = ThreadPoolExecutor(0, 1, 15L, TimeUnit.SECONDS,
        ArrayBlockingQueue(32), { task -> Thread(task, "Videre Music cache proof") },
        ThreadPoolExecutor.DiscardPolicy())

    internal fun initialize(context: Context) = synchronized(lock) {
        if (application != null) return@synchronized
        application = context.applicationContext
        val store = context.getSharedPreferences("videre_playback_cache", Context.MODE_PRIVATE)
        try {
            enabled = store.getBoolean("enabled", true)
            maxBytes = store.getLong("maxBytes", DEFAULT_BYTES).coerceIn(MIN_BYTES, MAX_BYTES)
        } catch (_: Exception) {
            // Corrupt optional cache settings must not prevent player startup.
            enabled = false
            maxBytes = DEFAULT_BYTES
        }
    }

    private fun cacheLocked(): SimpleCache {
        cache?.let { return it }
        val context = checkNotNull(application)
        val next = SimpleCache(File(context.cacheDir, "videre-playback-v1"),
            LeastRecentlyUsedCacheEvictor(maxBytes), StandaloneDatabaseProvider(context))
        try {
            next.checkInitialization()
            // Unidentified representations are reusable only within their originating run.
            next.keys.filter { it.startsWith("s:") }.forEach(next::removeResource)
            cache = next
            return next
        } catch (error: Exception) {
            next.release()
            throw error
        }
    }

    /** No raw URLs, redirect metadata, headers or credentials are written to the index. */
    private fun withoutRedirectMetadata(delegate: Cache): Cache = object : Cache by delegate {
        override fun applyContentMetadataMutations(key: String, mutations: ContentMetadataMutations) {
            ContentMetadataMutations.setRedirectedUri(mutations, null)
            delegate.applyContentMetadataMutations(key, mutations)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun factory(context: Context, upstream: DataSource.Factory, sourceUri: String, values: Map<*, *>?,
                request: PlaybackCacheRequest = PlaybackCacheRequest.PROGRESSIVE,
                mediaCompanions: Map<*, *>? = null): DataSource.Factory {
        if (values == null && mediaCompanions == null) return upstream
        initialize(context)
        val companions = mediaCompanions?.let { MediaCompanions.parse(it, sourceUri) }
        val downloaded = DownloadedRenditionDescriptor.parse(values?.get("download"), sourceUri)
        require(companions == null || downloaded == null) { "Companion streaming requires a network source." }
        val networkUri = if (downloaded == null) sourceUri else downloaded.remoteUri
        val identity = values?.let { PlaybackCacheIdentity.parse(it, networkUri, companions) }
        val rendition = downloaded?.let { DownloadedRendition(context.applicationContext, checkNotNull(identity), it) }
        val admittedRequest = admittedRequest(request, values?.get("adaptiveVod"), values?.get("networkOnly") == true)
        val gateway = companions?.gateway ?: identity?.gateway
        val token = values?.get(PausedPlayback.TOKEN)
        val paused = token?.let {
            PausedPlayback.requirePending(it).also { lease ->
                require(downloaded == null && lease.admitsSource(sourceUri, checkNotNull(values), companions)) {
                    pausedProxyLog(lease.music, "source", "source_mismatch")
                    "Paused playback source changed."
                }
            }
        }
        val admission = ReaderAdmission(identity?.profileKey, gateway, networkSource = downloaded == null && paused == null)
        val metadata = values?.get("musicSong")
        val proof = if (identity != null && downloaded == null && companions == null &&
            admittedRequest == PlaybackCacheRequest.PROGRESSIVE && metadata != null) {
            CachedMusicSong.fromSource(metadata, identity, sourceUri)?.let { MusicProof(it, admission, paused) }
        } else null
        val openingId = values?.get("companionOpeningRequestId") as? Number
        val warmCompanion = if (openingId != null && values != null && companions != null && identity != null &&
            admittedRequest == PlaybackCacheRequest.PROGRESSIVE) {
            companionOpeningIdentity(values, identity, sourceUri)?.let { openingId.toLong() to it }
        } else null
        val sources = DataSource.Factory {
            GuardedSource(upstream, identity, admission, sourceUri, admittedRequest, rendition, companions,
                musicProof = proof, warmCompanion = warmCompanion, paused = paused)
        }
        return if (proof == null) sources else MusicAudioFactory(sources, proof)
    }

    /** Compatibility for callers without a typed adaptive request boundary. */
    @JvmStatic
    fun factory(context: Context, upstream: DataSource.Factory, sourceUri: String, values: Map<*, *>?, manifestSource: Boolean): DataSource.Factory =
        factory(context, upstream, sourceUri, values, if (manifestSource) PlaybackCacheRequest.ADAPTIVE_UNTYPED else PlaybackCacheRequest.PROGRESSIVE)

    /** Confirmation comes from Media3 after it selects audio and reaches READY. */
    @JvmStatic
    fun musicConfirmation(factory: DataSource.Factory): Runnable? =
        (factory as? MusicAudioFactory)?.let {
            Runnable { if (!it.proof.recorded) musicProofWriter.execute { confirmDecodedMusic(it) } }
        }

    internal fun confirmDecodedMusic(factory: DataSource.Factory) {
        (factory as? MusicAudioFactory)?.proof?.confirm()
    }

    /** Cache misses can only fail. There is no HTTP source or byte writer here. */
    @JvmStatic
    fun cachedMusicFactory(context: Context, sourceUri: String, value: Any?): DataSource.Factory {
        initialize(context)
        val selection = CachedMusicSelection.parse(value as? Map<*, *> ?: throw CachedMusicUnavailable(), sourceUri)
        val admission = ReaderAdmission(selection.owner.profileKey, selection.owner.gateway)
        return cachedMusicFactory(selection, admission)
    }

    private fun cachedMusicFactory(selection: CachedMusicSelection, admission: ReaderAdmission): DataSource.Factory =
        DataSource.Factory {
            GuardedSource(null, null, admission, selection.uri, PlaybackCacheRequest.PROGRESSIVE, null, null,
                cachedMusic = selection)
        }

    /** A short, complete verified rendition survives eviction without retaining a file path. */
    @JvmStatic
    fun cachedAlbumSnapshotFactory(context: Context, sourceUri: String, value: Any?): DataSource.Factory? {
        initialize(context)
        val selection = CachedMusicSelection.parse(value as? Map<*, *> ?: return null, sourceUri)
        val admission = ReaderAdmission(selection.owner.profileKey, selection.owner.gateway)
        admission.requireCurrent()
        val length = synchronized(lock) {
            admission.requireEpochLocked()
            if (!enabled) return null
            selection.completeIn(cacheLocked())?.byteLength
        } ?: return null
        if (length !in 1L..(8L * 1024 * 1024)) return null
        val deadline = SystemClock.elapsedRealtime() + 1000
        val data = ByteArray(length.toInt())
        val source = cachedMusicFactory(selection, admission).createDataSource()
        try {
            val request = DataSpec.Builder().setUri(selection.uri).setLength(length).build()
            if (source.open(request) != length) return null
            var offset = 0
            while (offset < data.size) {
                if (SystemClock.elapsedRealtime() >= deadline) return null
                val count = source.read(data, offset, minOf(64 * 1024, data.size - offset))
                if (count <= 0) return null
                offset += count
            }
        } finally {
            source.close()
        }
        admission.requireCurrent()
        return DataSource.Factory {
            val bytes = ByteArrayDataSource(data)
            object : DataSource by bytes {
                override fun open(dataSpec: DataSpec): Long {
                    admission.requireCurrent()
                    if (dataSpec.uri.toString() != selection.uri) throw CachedMusicUnavailable()
                    return bytes.open(dataSpec)
                }

                override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                    admission.requireCurrent()
                    return bytes.read(buffer, offset, length)
                }
            }
        }
    }

    internal fun cachedMusicSongs(values: Map<*, *>): List<Map<String, Any>> {
        val owner = PlaybackCacheOwner.parse(values)
        val admission = ReaderAdmission(owner.profileKey, owner.gateway)
        admission.requireCurrent()
        return synchronized(lock) {
            admission.requireEpochLocked()
            if (!enabled) return@synchronized emptyList()
            val current = cacheLocked()
            val prefix = "p:${owner.profileKey}:"
            current.keys.asSequence().filter { it.startsWith(prefix) &&
                (values["currentRangesOnly"] != true || PlaybackCacheOwner.usesGuardedRanges(it)) }
                .sortedWith(compareBy<String> { !PlaybackCacheOwner.usesGuardedRanges(it) }.thenBy { it })
                .mapNotNull { CachedMusicSong.complete(current, owner, it) }
                .distinctBy { it.selection.contentId }.map(CachedMusicSong::toMap).toList()
        }
    }

    /** Only inspect disk spans for the requested ID and quality. A newer
     * upload revision can leave two proven keys; resolve it online if ambiguous. */
    internal fun cachedMusicForPlayback(values: Map<*, *>): Map<String, Any>? {
        val contentId = values["contentId"] as? String ?: return null
        val preference = values["preference"] as? String ?: return null
        if (contentId.length !in 1..128 || preference.length != 64) return null
        val owner = PlaybackCacheOwner.parse(values)
        val admission = ReaderAdmission(owner.profileKey, owner.gateway)
        admission.requireCurrent()
        return synchronized(lock) {
            admission.requireEpochLocked()
            if (!enabled) return@synchronized null
            val local = cacheLocked()
            val prefix = owner.persistentKey(contentId, "")
            val key = local.keys.singleOrNull {
                it.startsWith(prefix) && CachedMusicSong.preferred(local, it, preference)
            } ?: return@synchronized null
            CachedMusicSong.complete(local, owner, key)?.toMap()
        }
    }

    /** Probe the owner's real spans before asking Invidious for a stream URL. */
    internal fun musicOpening(values: Map<*, *>, contentId: String): String {
        require(contentId.length in 1..4096)
        val owner = PlaybackCacheOwner.parse(values)
        val pinned = if (values.containsKey("rendition")) CachedMusicSelection.parse(values) else null
        val admission = ReaderAdmission(owner.profileKey, owner.gateway)
        admission.requireCurrent()
        return synchronized(lock) {
            admission.requireEpochLocked()
            if (!enabled) return@synchronized "unavailable"
            val local = cacheLocked()
            val prefix = "p:${owner.profileKey}:${owner.scope(contentId)}:"
            var found = "missing"
            for (key in pinned?.cacheKeys ?: local.keys) {
                if (!key.startsWith(prefix)) continue
                val guarded = PlaybackCacheOwner.usesGuardedRanges(key)
                // Only an explicitly selected offline song may use an older complete copy.
                if (!guarded && pinned == null) continue
                if (CachedMusicSong.complete(local, owner, key) != null) return@synchronized "complete"
                if (guarded && CachedMusicSong.hasOpening(local, key, owner)) found = "buffered"
            }
            found
        }
    }

    private class OpeningBusy : IOException("Playback cache is unavailable for preparation.")

    /** Read one bounded progressive audio range through the exact playback key
     * and LRU cache. No decoder is allocated or offline proof issued here. */
    private fun companionOpeningIdentity(values: Map<*, *>, identity: PlaybackCacheIdentity,
                                         uri: String): CompanionMusicOpeningIdentity? {
        if (values["networkOnly"] == true || values["download"] != null) return null
        val details = values["companionMusicOpening"] as? Map<*, *> ?: return null
        val size = details["byteLength"] as? Number ?: return null
        val byteLength = size.toLong()
        if (byteLength <= 0 || size.toDouble() != byteLength.toDouble()) return null
        return identity.companionMusicOpening(uri, byteLength)
    }

    internal fun beginPausedPlayback(owner: Any, wifi: MusicOpeningWifi, uri: String, values: Map<*, *>,
                                     music: Boolean, companionValues: Map<*, *>?, mediaUris: Set<String>?): String? {
        fun decline(reason: String): String? {
            pausedProxyLog(music, "begin", reason)
            return null
        }
        if (values[PausedPlayback.TOKEN] != null || values["download"] != null || values["cachedMusic"] != null ||
            values["networkOnly"] == true) return decline("unsupported_source")
        val companions = companionValues?.let { MediaCompanions.parse(it, uri) }
        val identity = PlaybackCacheIdentity.parse(values, uri, companions)
        val allowed = mediaUris ?: setOf(uri)
        if (allowed.isEmpty() || allowed.size > 64 || (music && allowed != setOf(uri)))
            return decline("media_not_admitted")
        if (allowed.any { child ->
            val url = child.toHttpUrlOrNull()
            url == null || !identity.knownMediaResource(child) || !wholeOpeningMedia(url) ||
                !sameOrigin(url, identity.owner.origin) || identity.key(child) == null
        }) return decline("media_not_admitted")
        val admission = ReaderAdmission(identity.profileKey, identity.gateway)
        fun admit() {
            admission.requireCurrent()
            companions?.let(MediaCompanionGrants::requireCurrent)
        }
        admit()
        if (music) {
            if (companions == null) {
                val key = identity.key(uri) ?: return decline("media_not_admitted")
                val cached = synchronized(lock) {
                    admission.requireEpochLocked()
                    enabled && CachedMusicSong.hasOpening(cacheLocked(), key, identity.owner)
                }
                if (!cached) return decline("missing_opening")
            } else if (values["companionOpeningRequestId"] !is Number ||
                companionOpeningIdentity(values, identity, uri) == null) return decline("missing_opening")
        }
        return PausedPlayback.begin(owner, wifi, uri, values, companions, allowed,
            identity.profileKey, admission.accountKey, music, ::admit)
    }

    internal fun probeCompanionMusicOpening(owner: MusicOpeningWorker, request: MusicOpeningRequest,
                                            uri: String, values: Map<*, *>,
                                            companionValues: Map<*, *>, watch: (() -> Unit) -> AutoCloseable): ByteArray? {
        val companions = MediaCompanions.parse(companionValues, uri)
        val source = uri.toHttpUrlOrNull() ?: throw SelectedOriginBlocked()
        if (!sameOrigin(source, companions.origin) || !wholeOpeningMedia(source)) return null
        if (isNerdVpnOrigin(companions.origin)) return null
        val identity = PlaybackCacheIdentity.parse(values, uri, companions)
        val match = companionOpeningIdentity(values, identity, uri) ?: return null
        val admission = ReaderAdmission(identity.profileKey, companions.gateway)
        fun admit() {
            MediaCompanionGrants.requireCurrent(companions)
            admission.requireCurrent()
            if (!GatewaySessions.allowsAnonymousMediaOpening(companions.gateway)) throw GatewayAuthenticationRequired()
        }
        fun checkOpening() {
            request.checkCurrent()
            admit()
        }
        val offer = CompanionMusicOpenings.Offer(owner, request, match, companions, ::admit)
        CompanionMusicOpenings.begin(offer)
        var response: okhttp3.Response? = null
        var completed = false
        try {
            CompanionMusicOpenings.watch(offer, watch { CompanionMusicOpenings.discard(offer) })
            checkOpening()
            val opened = ProxyDataSource.companionMusicOpeningCall(uri, companions, request).execute()
            response = opened
            val prefix = readCompanionMusicPrefix(opened, companions, match.byteLength, ::checkOpening) ?: return null
            if (!CompanionMusicOpenings.complete(offer, opened, prefix)) return null
            completed = true
            return prefix.copyOf(minOf(prefix.size, MusicOpeningSample.LIMIT))
        } catch (_: CompanionMusicEdgeCoolingDown) {
            return null
        } finally {
            if (!completed) {
                CompanionMusicOpenings.failed(offer)
                response?.close()
            }
        }
    }

    internal fun warmMusicOpening(uri: String, values: Map<*, *>, upstream: DataSource.Factory,
                                  cacheOnly: Boolean = false, allowKeyRefresh: Boolean = true,
                                  sample: MusicOpeningSample? = null,
                                  checkCurrent: () -> Unit = {}): String {
        checkCurrent()
        if (values["networkOnly"] == true) return "unavailable"
        val identity = PlaybackCacheIdentity.parse(values, uri)
        if (!identity.knownMediaResource(uri)) return "unavailable"
        val key = identity.key(uri) ?: return "unavailable"
        val opening = values["musicOpening"] as? Map<*, *>
        val declaredLength = if (opening != null) {
            val raw = opening["byteLength"]
            if (raw == null) null else {
                val number = raw as? Number ?: return "unavailable"
                val size = number.toLong()
                if (size <= 0 || number.toDouble() != size.toDouble()) return "unavailable"
                size
            }
        } else {
            CachedMusicSong.fromSource(values["musicSong"], identity, uri)?.byteLength ?: return "unavailable"
        }
        val admission = ReaderAdmission(identity.profileKey, identity.gateway)
        admission.requireCurrent()
        val length = minOf(declaredLength ?: CachedMusicSong.OPENING_LIMIT, CachedMusicSong.OPENING_LIMIT)
        fun inspect(expected: Long): String = synchronized(lock) {
            admission.requireEpochLocked()
            if (!enabled) return@synchronized "unavailable"
            val local = cacheLocked()
            if (key.startsWith("p:") && CachedMusicSong.complete(local, identity.owner, key) != null) {
                return@synchronized "complete"
            }
            val recorded = CachedMusicSong.hasOpening(local, key, identity.owner)
            if (declaredLength == null && recorded) return@synchronized "buffered"
            if (expected <= 0 || !CachedMusicSong.openingBytesIntact(local, key, expected)) {
                return@synchronized "missing"
            }
            if (!recorded) CachedMusicSong.recordOpening(local, key, identity.owner, expected)
            "buffered"
        }
        val existing = inspect(length)
        val cachedProbe = sample != null && (existing == "complete" || existing == "buffered")
        if (cacheOnly || (existing != "missing" && !cachedProbe)) return existing
        // Playback may already be writing this range. It always has priority.
        if (synchronized(lock) { readers.any { it.cacheKeyInUse == key } }) return "missing"
        // An intact opening only needs a local prefix read. If an eviction
        // races the read, never turn that cache hit into a network request.
        val factory = if (cachedProbe) PlaceholderDataSource.FACTORY else upstream
        val source = GuardedSource(factory, identity, admission, uri, PlaybackCacheRequest.PROGRESSIVE,
            null, null, openingOnly = true, allowKeyRefresh = allowKeyRefresh && sample == null)
        val buffer = ByteArray(16 * 1024)
        var expected = length
        try {
            checkCurrent()
            val limit = if (cachedProbe) minOf(length, MusicOpeningSample.LIMIT.toLong()) else length
            source.open(DataSpec.Builder().setUri(uri).setLength(limit).build())
            var remaining = limit
            while (remaining > 0) {
                checkCurrent()
                val count = source.read(buffer, 0, minOf(remaining, buffer.size.toLong()).toInt())
                if (count == C.RESULT_END_OF_INPUT) {
                    if (declaredLength == null && sample == null) expected = length - remaining
                    break
                }
                if (count <= 0) break
                sample?.capture(buffer, count)
                remaining -= count
            }
            if (sample != null && remaining != 0L) {
                if (cachedProbe) return "missing"
                // A valid-looking prefix from a truncated transfer is not proof.
                throw IOException("Incomplete Music opening.")
            }
        } catch (error: OpeningBusy) {
            if (sample != null) return "missing"
            throw error
        } finally {
            source.close()
        }
        checkCurrent()
        if (sample != null) admission.requireCurrent()
        return inspect(expected)
    }

    internal fun removeCachedMusicSong(values: Map<*, *>): String {
        val selection = CachedMusicSelection.parse(values)
        val admission = ReaderAdmission(selection.owner.profileKey, selection.owner.gateway)
        admission.requireCurrent()
        return synchronized(lock) {
            admission.requireEpochLocked()
            if (!enabled) return@synchronized "missing"
            val current = cacheLocked()
            val keys = selection.cacheKeys
            if (keys.none { CachedMusicSong.hasCatalogEntry(current, selection, it) &&
                    current.getCachedSpans(it).isNotEmpty() }) return@synchronized "missing"
            if (readers.any { it.cacheKeyInUse in keys }) return@synchronized "inUse"
            keys.forEach(current::removeResource)
            pendingMusicProofs.entries.removeAll { it.value in keys }
            "removed"
        }
    }

    /** Creates a private staging file from the exact, complete cache-only source. */
    internal fun copyCachedMusicSong(values: Map<*, *>): String? {
        val rendition = values["rendition"] as? String ?: return null
        val selection = try {
            CachedMusicSelection.parse(values, "videre-cache://music/$rendition")
        } catch (_: CachedMusicUnavailable) {
            return null
        }
        val admission = ReaderAdmission(selection.owner.profileKey, selection.owner.gateway)
        admission.requireCurrent()
        val length = synchronized(lock) {
            admission.requireEpochLocked()
            if (!enabled) return null
            selection.completeIn(cacheLocked())?.byteLength
        } ?: return null
        val request = DataSpec.Builder().setUri(selection.uri).setLength(length).build()
        val destination = File.createTempFile("videre-cached-song-", ".part", checkNotNull(application).cacheDir)
        var complete = false
        try {
            val source = cachedMusicFactory(selection, admission).createDataSource()
            try {
                val opened = try {
                    source.open(request)
                } catch (_: IOException) {
                    return null
                }
                if (opened != length) return null
                destination.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    var remaining = length
                    while (remaining > 0L) {
                        val count = try {
                            source.read(buffer, 0, minOf(remaining, buffer.size.toLong()).toInt())
                        } catch (_: IOException) {
                            return null
                        }
                        if (count <= 0) return null
                        output.write(buffer, 0, count)
                        remaining -= count
                    }
                }
            } finally {
                source.close()
            }
            complete = true
            return destination.absolutePath
        } finally {
            if (!complete) destination.delete()
        }
    }

    /** HLS playlists, encryption keys and every non-media request bypass the byte cache. */
    @JvmStatic
    fun requestForMedia3DataType(dataType: Int): PlaybackCacheRequest = when (dataType) {
        C.DATA_TYPE_MEDIA, C.DATA_TYPE_MEDIA_INITIALIZATION -> PlaybackCacheRequest.ADAPTIVE_MEDIA
        else -> PlaybackCacheRequest.BYPASS
    }

    // Missing live classification is not evidence of immutable segments.
    // Only positively identified VOD may cache previously unknown children;
    // other sources retain the earlier exact-representation-only behavior.
    internal fun admittedRequest(request: PlaybackCacheRequest, adaptiveVod: Any?,
                                 networkOnly: Boolean = false): PlaybackCacheRequest = when {
        networkOnly -> PlaybackCacheRequest.BYPASS
        request == PlaybackCacheRequest.ADAPTIVE_MEDIA && adaptiveVod != true -> PlaybackCacheRequest.ADAPTIVE_UNTYPED
        else -> request
    }

    private fun requireLocalAuthorization(context: GatewayContext?, deferKeyLookup: Boolean = false) {
        if (context != null && isNerdVpnOrigin(context.origin)) {
            val state = NerdVpnAccess.status(context)["state"] as? String
            if (deferKeyLookup && state == "rateLimited") return
            if (state != "ready") throw NerdVpnAccessRequired(state ?: "missing")
        }
    }

    /** Explicit key changes revoke readers without evicting another account. */
    internal fun revokeAccount(key: String) {
        val active = synchronized(lock) {
            accountGenerations[key] = (accountGenerations[key] ?: 0L) + 1
            readers.filter { it.accountKey == key }
        }
        PausedPlayback.revokeAccount(key)
        CompanionMusicOpenings.revokeAccount(key)
        if (active.isNotEmpty()) ProxyDataSource.cancelMediaCalls(key)
        active.forEach { try { it.close() } catch (_: IOException) {} }
    }

    internal fun closeRevokedCompanions(accounts: Set<MediaCompanionAccount>) {
        val active = synchronized(lock) { readers.filter { it.usesRevokedCompanion(accounts) } }
        active.forEach { try { it.close() } catch (_: IOException) {} }
    }

    /** Invalidates active readers before a profile, account or transport transition. */
    @JvmStatic
    fun invalidate() = transition { }

    internal fun <T> transition(operation: () -> T): T {
        val active = synchronized(lock) {
            if (transitioning) throw IOException("Playback cache is changing.")
            transitioning = true
            generation++
            readers.toList()
        }
        // Closing the source is serialized against read/open to avoid releasing
        // a cache during a write. Cancel sockets first so teardown cannot wait
        // for the ordinary media read timeout.
        try {
            PausedPlayback.invalidate()
            CompanionMusicOpenings.discardCurrent()
            if (active.isNotEmpty()) ProxyDataSource.cancelMediaCalls()
            active.forEach { try { it.close() } catch (_: IOException) {} }
            return synchronized(lock) { operation() }
        } finally {
            synchronized(lock) { transitioning = false }
        }
    }

    internal fun configure(values: Map<*, *>) {
        val nextEnabled = values["enabled"] as? Boolean ?: throw IllegalArgumentException()
        val nextBytes = (values["maxBytes"] as? Number)?.toLong() ?: throw IllegalArgumentException()
        require(nextBytes in MIN_BYTES..MAX_BYTES)
        transition {
            val context = checkNotNull(application)
            check(context.getSharedPreferences("videre_playback_cache", Context.MODE_PRIVATE).edit()
                .putBoolean("enabled", nextEnabled).putLong("maxBytes", nextBytes).commit())
            cache?.release()
            cache = null
            enabled = nextEnabled
            maxBytes = nextBytes
        }
    }

    internal fun clear() {
        transition { cacheLocked().let { current -> current.keys.toList().forEach(current::removeResource) } }
    }

    /** Deleting an inactive profile must not disturb another profile's playback. */
    internal fun removeProfile(profileId: String) {
        require(profileId.isNotEmpty() && profileId.length <= 4096)
        val profileKey = PlaybackCacheIdentity.digest(profileId)
        synchronized(lock) {
            if (transitioning) throw IOException("Playback cache is changing.")
            check(readers.none { it.profileKey == profileKey }) { "Stop this profile's playback before deleting it." }
            profileGenerations[profileKey] = (profileGenerations[profileKey] ?: 0L) + 1
            cacheLocked().let { current ->
                current.keys.filter { it.startsWith("p:$profileKey:") || it.startsWith("s:$profileKey:") }
                    .forEach(current::removeResource)
            }
        }
        PausedPlayback.revokeProfile(profileKey)
        CompanionMusicOpenings.revokeProfile(profileKey)
    }

    internal fun status(): Map<String, Any> = synchronized(lock) {
        mapOf("supported" to true, "enabled" to enabled, "maxBytes" to maxBytes,
            "usedBytes" to cacheLocked().cacheSpace)
    }

    private class ReaderAdmission(val profileKey: String?, val gateway: GatewayContext?, networkSource: Boolean = false) {
        val accountKey = gateway?.key
        private val gatewayRevision = gateway?.let(GatewaySessions::cacheAdmissionRevision)
        private val epochs: Triple<Long, Long, Long>

        init {
            requireLocalAuthorization(gateway, deferKeyLookup = networkSource)
            epochs = synchronized(lock) {
                if (transitioning) throw IOException("Playback cache is changing.")
                currentEpochs()
            }
        }

        private fun currentEpochs() = Triple(generation, profileGenerations[profileKey] ?: 0L,
            accountGenerations[accountKey] ?: 0L)

        fun requireEpochLocked() {
            if (transitioning || epochs.first != generation || epochs.second != (profileGenerations[profileKey] ?: 0L) ||
                epochs.third != (accountGenerations[accountKey] ?: 0L)) throw IOException("Playback context changed.")
        }

        fun requireCurrent() {
            // A cache hit must not evade failed startup/configuration admission.
            ProxyDataSource.requireConfiguration()
            gateway?.let {
                if (GatewaySessions.cacheAdmissionRevision(it) != gatewayRevision)
                    throw GatewayAuthenticationRequired()
            }
            synchronized(lock) { requireEpochLocked() }
        }
    }

    private class MusicAudioFactory(
        private val delegate: DataSource.Factory,
        val proof: MusicProof,
    ) : DataSource.Factory by delegate

    private class MusicProof(private val song: CachedMusicSong, private val admission: ReaderAdmission,
                             private val paused: PausedPlaybackLease?) {
        @Volatile private var opened: SimpleCache? = null
        @Volatile var recorded = false
            private set

        fun openedFrom(sourceCache: SimpleCache, key: String) {
            if (key != song.selection.key) return
            synchronized(lock) {
                opened = sourceCache
                if (!recorded) pendingMusicProofs[this] = key
            }
        }

        // The ordinary player is unaffected by optional catalog persistence.
        @Synchronized fun confirm() {
            val usedCache = opened ?: return
            if (recorded || (paused != null && !paused.canPromotePlayback())) return
            try {
                admission.requireCurrent()
                synchronized(lock) {
                    admission.requireEpochLocked()
                    if (enabled && usedCache === cache && this in pendingMusicProofs) {
                        song.recordIn(usedCache)
                        recorded = true
                        pendingMusicProofs.remove(this)
                    }
                }
            } catch (_: Exception) {}
        }
    }

    private class GuardedSource(
        private val upstream: DataSource.Factory?,
        private val identity: PlaybackCacheIdentity?,
        private val admission: ReaderAdmission,
        private val sourceUri: String,
        private val request: PlaybackCacheRequest,
        private val downloaded: DownloadedRendition?,
        private val companions: MediaCompanions?,
        private val musicProof: MusicProof? = null,
        private val cachedMusic: CachedMusicSelection? = null,
        private val openingOnly: Boolean = false,
        private val allowKeyRefresh: Boolean = true,
        private val warmCompanion: Pair<Long, CompanionMusicOpeningIdentity>? = null,
        private val paused: PausedPlaybackLease? = null,
    ) : DataSource {
        val profileKey: String? get() = admission.profileKey
        val accountKey: String? get() = admission.accountKey
        // Guarded by lock, from source admission through completion of close.
        var cacheKeyInUse: String? = null
            private set
        @Volatile private var delegate: DataSource? = null
        private val listeners = mutableListOf<TransferListener>()
        private var readPosition = 0L
        private var cancelClaimed: (() -> Unit)? = null

        fun usesRevokedCompanion(accounts: Set<MediaCompanionAccount>): Boolean = companions != null &&
            companions.account in accounts && !MediaCompanionGrants.isCurrent(companions)

        private fun admit() {
            companions?.let(MediaCompanionGrants::requireCurrent)
            admission.requireCurrent()
        }

        @Synchronized override fun open(dataSpec: DataSpec): Long {
            admit()
            val speculative = paused?.readingSpeculatively() == true
            if (speculative && (request !in setOf(PlaybackCacheRequest.PROGRESSIVE, PlaybackCacheRequest.ADAPTIVE_MEDIA) ||
                paused?.admitsRead(dataSpec) != true)) {
                pausedProxyLog(paused?.music, "source", "media_not_admitted")
                throw IOException("Unadmitted paused media request.")
            }
            val gateway = admission.gateway
            if (!speculative && allowKeyRefresh && upstream != null && downloaded == null && gateway != null && isNerdVpnOrigin(gateway.origin)) {
                // Opening a network-capable source can refresh a pending key,
                // even when every requested byte subsequently comes from cache.
                NerdVpnAccess.resolve(gateway, gateway.origin).error?.let { throw NerdVpnAccessRequired(it) }
            } else requireLocalAuthorization(gateway)
            val uri = dataSpec.uri.toString()
            if (downloaded != null && uri != sourceUri) throw LocalDownloadUnavailable()
            if (cachedMusic != null && (uri != sourceUri || dataSpec.httpMethod != DataSpec.HTTP_METHOD_GET ||
                dataSpec.httpBody != null)) throw CachedMusicUnavailable()
            // An in-origin URL may redirect to a companion. Bypass byte storage
            // for the entire opted-in source, including manifests and local URL
            // cache hits, but retain session admission on every open and read.
            companions?.requireDestination(uri.toHttpUrlOrNull() ?: throw SelectedOriginBlocked())
            val admittedKey = if (downloaded == null && companions == null) identity?.key(uri) else null
            // Typed chunk/media requests can safely use session-scoped unknown
            // child keys. Untyped adaptive requests may still be manifests or
            // keys, so preserve their conservative exact-resource admission.
            val key = when (request) {
                PlaybackCacheRequest.BYPASS -> null
                PlaybackCacheRequest.ADAPTIVE_UNTYPED -> if (uri == sourceUri || identity?.knownMediaResource(uri) != true) null else admittedKey
                PlaybackCacheRequest.PROGRESSIVE, PlaybackCacheRequest.ADAPTIVE_MEDIA -> admittedKey
            }
            val claimed = if (warmCompanion != null && companions != null && uri == sourceUri &&
                dataSpec.position == 0L && dataSpec.uriPositionOffset == 0L &&
                dataSpec.httpMethod == DataSpec.HTTP_METHOD_GET && dataSpec.httpBody == null &&
                companionOpeningDataSpecHeaders(dataSpec.httpRequestHeaders)) {
                CompanionMusicOpenings.take(warmCompanion.first, warmCompanion.second, companions)
            } else null
            if (speculative && claimed != null && paused != null) {
                claimed.preview = paused
                claimed.foregroundTail = checkNotNull(upstream)
                val cancel = claimed::cancelBody
                cancelClaimed = cancel
                paused.track(cancel)
            }
            var writingCache: SimpleCache? = null
            val selected = try { synchronized(lock) {
                admission.requireEpochLocked()
                if (openingOnly && (!enabled || key == null || readers.any { it.cacheKeyInUse == key })) {
                    throw OpeningBusy()
                }
                readers.add(this)
                if (cachedMusic != null) {
                    cachedSource(cachedMusic, dataSpec)
                } else if (downloaded != null) {
                    // A muxed saved rendition has its own byte offsets. It is
                    // always a complete progressive source, never cache spans
                    // under an original network representation's key.
                    downloaded.source(::admit)
                } else if (claimed != null) {
                    claimed
                } else if (enabled && key != null && dataSpec.httpMethod == DataSpec.HTTP_METHOD_GET) {
                    // Evictable storage is optional. A disk/index failure may
                    // use only the same guarded upstream, after admission above.
                    val localCache = if (openingOnly) cacheLocked() else try { cacheLocked() } catch (_: Exception) { null }
                    if (localCache == null) checkNotNull(upstream).createDataSource() else {
                        writingCache = localCache
                        CacheDataSource.Factory().setCache(withoutRedirectMetadata(localCache))
                            .setUpstreamDataSourceFactory(checkNotNull(upstream))
                            .setCacheWriteDataSinkFactory(CacheDataSink.Factory().setCache(localCache)
                                .setFragmentSize(2L * 1024 * 1024))
                            .setCacheKeyFactory { key }
                            .setFlags(if (openingOnly) 0 else CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
                            .createDataSource().also { cacheKeyInUse = key }
                    }
                } else checkNotNull(upstream).createDataSource()
            } } catch (error: Exception) {
                runCatching { claimed?.close() }
                untrackClaimed()
                releaseReader()
                throw error
            }
            delegate = selected
            readPosition = dataSpec.position
            return try {
                listeners.forEach(selected::addTransferListener)
                admit()
                val length = selected.open(if (selected is CacheDataSource && cachedMusic == null) dataSpec.buildUpon()
                    .setFlags(dataSpec.flags or DataSpec.FLAG_ALLOW_CACHE_FRAGMENTATION).build() else dataSpec)
                if (key != null && uri == sourceUri) writingCache?.let { musicProof?.openedFrom(it, key) }
                length
            } catch (error: Exception) {
                close()
                throw error
            }
        }

        private fun cachedSource(selection: CachedMusicSelection, dataSpec: DataSpec): DataSource {
            if (!enabled) throw CachedMusicUnavailable()
            val local = cacheLocked()
            val song = selection.completeIn(local) ?: throw CachedMusicUnavailable()
            if (dataSpec.position !in 0..song.byteLength ||
                (dataSpec.length != C.LENGTH_UNSET.toLong() && dataSpec.length > song.byteLength - dataSpec.position)) {
                throw CachedMusicUnavailable()
            }
            return CacheDataSource.Factory().setCache(withoutRedirectMetadata(local))
                .setUpstreamDataSourceFactory(null).setCacheWriteDataSinkFactory(null)
                .setCacheKeyFactory { song.cacheKey }.createDataSource().also { cacheKeyInUse = song.cacheKey }
        }

        @Synchronized override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
            admit()
            if (length == 0) return 0
            val speculative = paused?.readingSpeculatively() == true
            val limit = if (speculative) paused?.readLimit(readPosition, length) ?: length else length
            if (limit == 0) {
                paused?.awaitPromotion()
                admit()
            }
            var count = 0
            try {
                count = (delegate ?: throw IOException("Media source closed."))
                    .read(buffer, offset, if (limit == 0) length else limit)
                if (count > 0) {
                    // Cache hits and in-flight upstream reads also recheck
                    // the pending lease before handing bytes to Media3.
                    if (speculative) paused?.admit()
                    readPosition += count
                }
                return count
            } finally {
                if (speculative && limit > 0) paused?.releaseReadLimit(limit - maxOf(count, 0))
            }
        }
        override fun getUri(): Uri? = delegate?.uri
        override fun getResponseHeaders(): Map<String, List<String>> = delegate?.responseHeaders ?: emptyMap()
        override fun addTransferListener(transferListener: TransferListener) { listeners.add(transferListener) }
        @Synchronized override fun close() {
            val previous = delegate
            delegate = null
            try { previous?.close() } finally {
                untrackClaimed()
                releaseReader()
            }
        }

        private fun untrackClaimed() {
            cancelClaimed?.let { paused?.untrack(it) }
            cancelClaimed = null
        }

        private fun releaseReader() = synchronized(lock) {
            cacheKeyInUse = null
            readers.remove(this)
        }
    }
}
