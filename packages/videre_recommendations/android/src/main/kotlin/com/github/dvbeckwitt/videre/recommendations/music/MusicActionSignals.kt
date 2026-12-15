/*
 * Copyright (C) 2026 Videre contributors
 * SPDX-License-Identifier: GPL-3.0-only
 */
package com.github.dvbeckwitt.videre.recommendations.music

import java.security.MessageDigest
import java.text.Normalizer
import kotlin.math.pow

/** Recent Music actions contribute to ranking without creating plays or feedback. */
internal class MusicActionSignals {
    data class TrackAction(val artistKey: String, val at: Long)
    data class GenreAction(val affinity: Double, val at: Long)
    data class Match(val adjustment: Double, val reason: String?)

    val saves = mutableMapOf<String, TrackAction>()
    val playlistAdds = mutableMapOf<String, TrackAction>()
    val searches = mutableMapOf<String, List<Long>>()
    val earlySkips = mutableMapOf<String, List<Long>>()
    val taggedGenres = mutableMapOf<String, GenreAction>()

    fun recordSave(trackId: String, artistKey: String, at: Long, playlist: Boolean): Boolean {
        val actions = if (playlist) playlistAdds else saves
        val previous = actions[trackId]
        if (previous != null && at - previous.at < SAVE_LIFETIME) return false
        actions[trackId] = TrackAction(artistKey, at)
        return true
    }

    fun recordSearch(query: String, at: Long): Boolean {
        val key = queryKey(query) ?: return false
        return recordSearchKey(key, at)
    }

    fun recordSearchKey(key: String, at: Long): Boolean =
        searchHash.matches(key) &&
            recordRepeat(searches, key, at, SEARCH_LIFETIME, 60_000)

    fun recordSkip(trackId: String, at: Long): Boolean =
        recordRepeat(earlySkips, trackId, at, SKIP_LIFETIME, 1)

    fun recordGenre(genre: String, at: Long, weight: Double): Boolean {
        if (genre !in exploreGenres) return false
        val previous = taggedGenres[genre]
        if (previous != null && at < previous.at) return false
        taggedGenres[genre] = GenreAction(
            MusicBrainLearn.ema(genreAffinity(genre, at), 1.0, MusicBrainParams.ALPHA_LONG * weight),
            at,
        )
        return true
    }

    fun genreAffinity(genre: String, now: Long): Double =
        taggedGenres[genre]?.let { it.affinity * decay(now, it.at, SAVE_LIFETIME) } ?: 0.0

    private fun recordRepeat(
        actions: MutableMap<String, List<Long>>,
        key: String,
        at: Long,
        lifetime: Long,
        interval: Long,
    ): Boolean {
        val previous = actions[key].orEmpty()
        if (previous.lastOrNull()?.let { at - it < interval } == true) return false
        actions[key] = (previous.filter { at - it < lifetime } + at).takeLast(REPEAT_LIMIT)
        return true
    }

    fun prune(now: Long) {
        saves.pruneTo(TRACK_LIMIT) { it.at.takeIf { at -> age(now, at) < SAVE_LIFETIME } }
        playlistAdds.pruneTo(TRACK_LIMIT) { it.at.takeIf { at -> age(now, at) < SAVE_LIFETIME } }
        pruneRepeats(searches, SEARCH_LIMIT, now, SEARCH_LIFETIME)
        pruneRepeats(earlySkips, TRACK_LIMIT, now, SKIP_LIFETIME)
        taggedGenres.pruneTo(exploreGenres.size) { it.at.takeIf { at -> age(now, at) < SAVE_LIFETIME } }
    }

    private fun pruneRepeats(actions: MutableMap<String, List<Long>>, cap: Int, now: Long, lifetime: Long) {
        actions.replaceAll { _, times -> times.filter { age(now, it) < lifetime } }
        actions.pruneTo(cap) { it.lastOrNull() }
    }

    private fun <T> MutableMap<String, T>.pruneTo(cap: Int, latest: (T) -> Long?) {
        entries.removeAll { latest(it.value) == null }
        if (size > cap) {
            val retained = entries.sortedWith(compareByDescending<Map.Entry<String, T>> { latest(it.value) }.thenBy { it.key })
                .take(cap).map { it.key }.toSet()
            keys.retainAll(retained)
        }
    }

    /** The saved-track and saved-artist weights use the same age curve. */
    fun forRanking(now: Long): Scorer = Scorer(now)

    inner class Scorer(private val now: Long) {
        private val savedArtists = artistWeights(saves)
        private val playlistArtists = artistWeights(playlistAdds)
        private val queryKeys = mutableMapOf<String, String?>()

        fun match(trackId: String, artistKey: String, artist: String, title: String, genre: String?): Match {
            val nameKey = musicArtistKey(null, artist)
            val save = exactWeight(saves[trackId]) * 0.05
            val playlist = exactWeight(playlistAdds[trackId]) * 0.05
            // Only a name-only observation may match a name-only alias. Equal
            // display text never equates two tracks with conflicting explicit IDs.
            val relatedSave = maxOf(savedArtists[artistKey] ?: 0.0, savedArtists[nameKey] ?: 0.0) * 0.025
            val relatedPlaylist = maxOf(playlistArtists[artistKey] ?: 0.0, playlistArtists[nameKey] ?: 0.0) * 0.025
            val search = if (searches.isEmpty()) 0.0 else listOfNotNull(artist, title, genre)
                .maxOf { label ->
                    val k = if (label in queryKeys) queryKeys[label] else queryKey(label).also { queryKeys[label] = it }
                    repeatWeight(searches[k].orEmpty(), now, SEARCH_LIFETIME) * 0.025
                }
            val skip = repeatWeight(earlySkips[trackId].orEmpty(), now, SKIP_LIFETIME) * 0.04
            val score = ((maxOf(save, relatedSave) + maxOf(playlist, relatedPlaylist) + search).coerceAtMost(0.10) - skip)
            val reason = when {
                score < 0.0 -> "You skipped this song early more than once"
                score == 0.0 -> null
                save > 0.0 -> "A song you saved"
                playlist > 0.0 -> "A song you added to a playlist"
                relatedSave > 0.0 -> "An artist whose music you saved"
                relatedPlaylist > 0.0 -> "An artist you added to a playlist"
                search > 0.0 -> "Matches your recent Music searches"
                else -> null
            }
            return Match(score, reason)
        }

        private fun exactWeight(action: TrackAction?): Double =
            action?.let { decay(now, it.at, SAVE_LIFETIME) } ?: 0.0

        private fun artistWeights(actions: Map<String, TrackAction>): Map<String, Double> {
            val weights = mutableMapOf<String, Double>()
            actions.values.forEach { action ->
                weights.merge(action.artistKey, exactWeight(action), ::maxOf)
            }
            return weights
        }
    }

    companion object {
        const val TRACK_LIMIT = 200
        const val SEARCH_LIMIT = 80
        const val REPEAT_LIMIT = 3
        private const val DAY = 86_400_000L
        private const val SAVE_LIFETIME = 90 * DAY
        private const val SEARCH_LIFETIME = 14 * DAY
        private const val SKIP_LIFETIME = 21 * DAY
        private val whitespace = Regex("\\s+")
        val digestKey = Regex("[0-9a-f]{64}")
        val exploreGenres = setOf("pop", "jazz", "classical", "electronic")
        private const val HEX = "0123456789abcdef"

        private val searchHash = Regex("[0-9a-f]{64}")

        internal fun queryKey(label: String): String? {
            val normalized = Normalizer.normalize(label, Normalizer.Form.NFKC).lowercase().trim().replace(whitespace, " ")
            if (normalized.length !in 2..400 || normalized.none(Char::isLetterOrDigit)) return null
            val bytes = MessageDigest.getInstance("SHA-256").digest(normalized.toByteArray(Charsets.UTF_8))
            return buildString(64) {
                bytes.forEach {
                    val byte = it.toInt() and 0xff
                    append(HEX[byte ushr 4])
                    append(HEX[byte and 0xf])
                }
            }
        }

        private fun age(now: Long, at: Long): Long = (now - at).coerceAtLeast(0)

        private fun decay(now: Long, at: Long, lifetime: Long): Double {
            val elapsed = age(now, at)
            if (elapsed >= lifetime) return 0.0
            return 0.5.pow(4.0 * elapsed / lifetime)
        }

        private fun repeatWeight(times: List<Long>, now: Long, lifetime: Long): Double {
            // The newest repeat does not turn an already stale observation into fresh evidence.
            return times.dropLast(1).sumOf { decay(now, it, lifetime) } / (REPEAT_LIMIT - 1)
        }
    }
}
