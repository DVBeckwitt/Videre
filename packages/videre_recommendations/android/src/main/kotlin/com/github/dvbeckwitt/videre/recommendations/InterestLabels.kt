package com.github.dvbeckwitt.videre.recommendations

internal data class InterestMatch(val label: String, val boost: Double)

/** One bounded literal matcher per source, shared by video and music. */
internal class InterestLabels(labels: List<String>, boost: Double, fold: (String) -> String) {
    private val byText = buildMap<String, InterestMatch> {
        for (label in labels) {
            val key = fold(label)
            if (key.isNotBlank() && key !in this) put(key, InterestMatch(label, boost))
        }
    }
    val interests = byText.values
    val labels = interests.map { it.label }
    private val pattern = if (byText.isEmpty()) null else {
        // Longer phrases win when two preferences start at the same word.
        val alternatives = byText.keys.sortedByDescending { it.length }.joinToString("|", transform = Regex::escape)
        Regex("(?<![\\p{L}\\p{M}\\p{N}])(?:$alternatives)(?![\\p{L}\\p{M}\\p{N}])")
    }

    fun match(text: String): InterestMatch? = pattern?.find(text)?.let { byText[it.value] }
}
