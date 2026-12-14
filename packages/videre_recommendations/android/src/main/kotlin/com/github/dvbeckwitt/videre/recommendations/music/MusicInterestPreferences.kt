package com.github.dvbeckwitt.videre.recommendations.music

import com.github.dvbeckwitt.videre.recommendations.InterestLabels
import com.github.dvbeckwitt.videre.recommendations.InterestMatch
import java.text.Normalizer
import java.util.Locale

/** Matches editable music interests against the current candidate batch only. */
internal class MusicInterestPreferences(explicit: List<String>, subscriptions: List<String>) {
    private val active = explicit.isNotEmpty() || subscriptions.isNotEmpty()
    private val chosen = InterestLabels(explicit, 0.40, ::fold)
    private val imported = InterestLabels(subscriptions, 0.20, ::fold)

    fun match(title: String, artist: String, genre: String?): InterestMatch? {
        if (!active) return null
        // Separate fields after folding so a phrase cannot span a title and artist.
        val text = "${fold(title)}\n${fold(artist)}\n${fold(genre.orEmpty())}"
        return chosen.match(text) ?: imported.match(text)
    }

    private companion object {
        val whitespace = Regex("[\\p{Z}\\s]+")

        fun fold(input: String): String =
            Normalizer.normalize(input, Normalizer.Form.NFKC).lowercase(Locale.ROOT).trim().replace(whitespace, " ")
    }
}
