package com.github.dvbeckwitt.videre.proxy

import androidx.media3.datasource.cache.ContentMetadata
import androidx.media3.datasource.cache.ContentMetadataMutations
import androidx.media3.datasource.cache.SimpleCache
import java.io.IOException
import org.json.JSONArray

class CachedMusicUnavailable : IOException("The song is no longer available in the playback cache.")

private val contentIdPattern = Regex("[A-Za-z0-9_-]{1,128}")
private val renditionPattern = Regex("[0-9a-f]{64}")

/** An exact representation selection with no request URL or authorization header. */
internal data class CachedMusicSelection(
    val owner: PlaybackCacheOwner,
    val contentId: String,
    val rendition: String,
    val currentRangesOnly: Boolean = false,
    val preference: String? = null,
) {
    val uri = "videre-cache://music/$rendition"
    val key = owner.persistentKey(contentId, rendition)
    val cacheKeys = if (currentRangesOnly) listOf(key) else owner.offlineKeys(contentId, rendition)

    fun completeIn(cache: SimpleCache): CachedMusicSong? =
        cacheKeys.firstNotNullOfOrNull { key ->
            if (preference != null && !CachedMusicSong.preferred(cache, key, preference)) null
            else CachedMusicSong.complete(cache, owner, key)
        }

    companion object {
        fun parse(values: Map<*, *>, uri: String? = null): CachedMusicSelection {
            val contentId = values["contentId"] as? String ?: throw CachedMusicUnavailable()
            val rendition = values["rendition"] as? String ?: throw CachedMusicUnavailable()
            if (!contentIdPattern.matches(contentId) || !renditionPattern.matches(rendition)) {
                throw CachedMusicUnavailable()
            }
            val currentRangesOnly = values["currentRangesOnly"] ?: false
            if (currentRangesOnly !is Boolean) throw CachedMusicUnavailable()
            val preference = if ("preference" in values) {
                val value = values["preference"] as? String ?: throw CachedMusicUnavailable()
                if (!currentRangesOnly || !renditionPattern.matches(value)) throw CachedMusicUnavailable()
                value
            } else null
            return CachedMusicSelection(PlaybackCacheOwner.parse(values), contentId, rendition, currentRangesOnly, preference)
                .also { if (uri != null && it.uri != uri) throw CachedMusicUnavailable() }
        }
    }
}

/** Decoder-confirmed Music metadata kept on the evictable representation itself. */
internal data class CachedMusicSong(
    val selection: CachedMusicSelection,
    val title: String,
    val artist: String,
    val lengthSeconds: Int,
    val byteLength: Long,
    val cacheKey: String = selection.key,
    val preference: String? = null,
) {
    fun recordIn(cache: SimpleCache) {
        cache.applyContentMetadataMutations(selection.key, ContentMetadataMutations()
            .set(OWNER, selection.owner.catalogKey)
            .set(CONTENT, selection.contentId)
            .set(TITLE, title)
            .set(ARTIST, artist)
            .set(PREFERENCE, preference.orEmpty())
            .set(DURATION, lengthSeconds.toLong())
            .set(SIZE, byteLength))
    }

    fun toMap(): Map<String, Any> = mapOf(
        "videoId" to selection.contentId,
        "title" to title,
        "artist" to artist,
        "lengthSeconds" to lengthSeconds,
        "rendition" to selection.rendition,
    )

    companion object {
        private const val OWNER = "videre.music.owner"
        private const val CONTENT = "videre.music.content"
        private const val TITLE = "videre.music.title"
        private const val ARTIST = "videre.music.artist"
        private const val PREFERENCE = "videre.music.preferredAudio"
        private const val DURATION = "videre.music.duration"
        private const val SIZE = "videre.music.size"
        private const val MAX_DURATION_SECONDS = 604800L
        private const val MAX_BYTES = 4L * 1024 * 1024 * 1024
        private val controls = Regex("[\\x00-\\x1f\\x7f]")

        fun fromSource(value: Any?, identity: PlaybackCacheIdentity, uri: String): CachedMusicSong? {
            val fields = value as? Map<*, *> ?: return null
            val contentId = identity.contentId.takeIf(contentIdPattern::matches) ?: return null
            val title = text(fields["title"])?.takeIf(String::isNotEmpty) ?: return null
            val artist = text(fields["artist"]) ?: return null
            val duration = boundedInteger(fields["lengthSeconds"], 0L..MAX_DURATION_SECONDS) ?: return null
            val size = boundedInteger(fields["byteLength"], 1L..MAX_BYTES) ?: return null
            val representation = identity.persistentRepresentation(uri) ?: return null
            // Match the immutable representation's declared filesize, rather than
            // treating an arbitrary ranged response as the whole song.
            val key = runCatching { JSONArray(representation) }.getOrNull() ?: return null
            if (key.length() != 7 || key.optString(0) != "representation" ||
                key.optString(2).toLongOrNull() != size) return null
            val selection = CachedMusicSelection(identity.owner, contentId,
                PlaybackCacheIdentity.digest(representation))
            val preference = (fields["preference"] as? String)?.takeIf(renditionPattern::matches)
            return CachedMusicSong(selection, title, artist, duration.toInt(), size, preference = preference)
        }

        // Older recordings, private rows and fallback formats carry no proof
        // of the public catalog's preferred rendition. Keep them offline-only.
        fun preferred(cache: SimpleCache, key: String, preference: String): Boolean =
            renditionPattern.matches(preference) && PlaybackCacheOwner.usesGuardedRanges(key) &&
                cache.getContentMetadata(key).get(PREFERENCE, "") == preference

        fun hasCatalogEntry(cache: SimpleCache, selection: CachedMusicSelection, key: String): Boolean =
            selection.matches(cache.getContentMetadata(key))

        // Preparation only records an opening length. A decoder-confirmed
        // catalog entry remains the sole proof for full cache-only playback.
        private const val OPENING_OWNER = "videre.music.openingOwner"
        private const val OPENING_SIZE = "videre.music.openingSize"
        const val OPENING_LIMIT = 256L * 1024L

        fun recordOpening(cache: SimpleCache, key: String, owner: PlaybackCacheOwner, length: Long) {
            cache.applyContentMetadataMutations(key, ContentMetadataMutations()
                .set(OPENING_OWNER, owner.catalogKey).set(OPENING_SIZE, length))
        }

        fun hasOpening(cache: SimpleCache, key: String, owner: PlaybackCacheOwner): Boolean {
            val metadata = cache.getContentMetadata(key)
            val length = when (owner.catalogKey) {
                metadata.get(OPENING_OWNER, "") -> metadata.get(OPENING_SIZE, -1L)
                metadata.get(OWNER, "") -> metadata.get(SIZE, -1L).coerceAtMost(OPENING_LIMIT)
                else -> -1L
            }
            return length in 1L..OPENING_LIMIT && openingBytesIntact(cache, key, length)
        }

        fun openingBytesIntact(cache: SimpleCache, key: String, length: Long): Boolean =
            cache.isCached(key, 0L, length) && cache.getCachedSpans(key)
                .takeWhile { it.position < length }.all { it.file?.length() == it.length }

        private fun CachedMusicSelection.matches(values: ContentMetadata): Boolean =
            values.get(OWNER, "") == owner.catalogKey && values.get(CONTENT, "") == contentId

        fun complete(cache: SimpleCache, owner: PlaybackCacheOwner, key: String): CachedMusicSong? {
            val values = cache.getContentMetadata(key)
            val content = values.get(CONTENT, "") ?: return null
            val rendition = key.substringAfterLast(':')
            if (!contentIdPattern.matches(content) || !renditionPattern.matches(rendition)) return null
            val selection = CachedMusicSelection(owner, content, rendition)
            if (key !in selection.cacheKeys || !selection.matches(values)) return null
            val title = text(values.get(TITLE, ""))?.takeIf(String::isNotEmpty) ?: return null
            val artist = text(values.get(ARTIST, "")) ?: return null
            val duration = values.get(DURATION, -1L)
            val size = values.get(SIZE, -1L)
            if (duration !in 0L..MAX_DURATION_SECONDS || size !in 1L..MAX_BYTES ||
                ContentMetadata.getContentLength(values) != size || !cache.isCached(key, 0L, size)) return null
            val spans = cache.getCachedSpans(key)
            if (spans.isEmpty() || spans.any { it.file?.length() != it.length }) return null
            return CachedMusicSong(selection, title, artist, duration.toInt(), size, cacheKey = key)
        }

        private fun text(value: Any?): String? = (value as? String)
            ?.take(1024)?.replace(controls, " ")?.trim()

        private fun boundedInteger(value: Any?, range: LongRange): Long? {
            val number = value as? Number ?: return null
            val long = number.toLong()
            return long.takeIf { it in range && number.toDouble() == it.toDouble() }
        }
    }
}
