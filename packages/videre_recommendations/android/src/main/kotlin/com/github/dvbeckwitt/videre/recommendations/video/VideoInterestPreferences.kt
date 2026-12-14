package com.github.dvbeckwitt.videre.recommendations.video

import com.github.dvbeckwitt.videre.recommendations.InterestLabels
import com.github.dvbeckwitt.videre.recommendations.InterestMatch

/** Editable interests guide this evaluation without creating playback events or changing learned state. */
internal class VideoInterestPreferences(
    explicit: List<String>,
    subscriptions: List<String>,
    private val tokenizer: NeuroTokenizer,
    allowed: (String) -> Boolean,
) {
    private class Group(input: List<String>, boost: Double, tokenizer: NeuroTokenizer) {
        private val literals = InterestLabels(input, boost) { tokenizer.fold(it) }
        val labels = literals.labels
        // A phrase can match a single complete feature. One of its component words is insufficient.
        private val byKey = literals.interests.mapNotNull { interest ->
            val key = tokenizer.keysOf(interest.label).singleOrNull() ?: return@mapNotNull null
            if (' ' in interest.label && ' ' !in key) null else key to interest
        }.toMap()
        fun match(text: String, topics: Set<String>): InterestMatch? =
            topics.firstNotNullOfOrNull(byKey::get) ?: literals.match(text)
    }

    private val chosen = Group(explicit.filter(allowed), NeuroScoring.ONBOARDING_MAX_BOOST, tokenizer)
    private val imported = Group(subscriptions.filter(allowed), NeuroScoring.ONBOARDING_MAX_BOOST / 2, tokenizer)

    fun match(video: Video, vector: ContentVector): InterestMatch? {
        if (chosen.labels.isEmpty() && imported.labels.isEmpty()) return null
        val text = buildString {
            append(tokenizer.fold(video.title))
            for (tag in video.tags) append('\n').append(tokenizer.fold(tag))
        }
        val topics = vector.topics.keys.mapTo(HashSet(), NeuroScoring::stripDomainTag)
        return chosen.match(text, topics) ?: imported.match(text, topics)
    }

    fun discoveryQueries(learned: List<String>, nowMs: Long): List<String> {
        if (chosen.labels.isEmpty() && imported.labels.isEmpty()) return learned.take(6)
        // The host fetches at most three queries. Give each available source a turn,
        // and rotate saved phrases so preferences beyond the first page are reachable.
        fun rotated(group: List<String>): List<String> {
            if (group.isEmpty()) return emptyList()
            val start = (nowMs / 3_600_000L % group.size).toInt()
            return group.indices.map { group[(start + it) % group.size] }
        }
        val sources = listOf(rotated(chosen.labels), rotated(imported.labels), learned)
        val rows = (0 until sources.maxOf { it.size }).flatMap { index -> sources.mapNotNull { it.getOrNull(index) } }
        return rows.distinctBy { it.lowercase() }.take(6)
    }
}
