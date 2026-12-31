package com.github.dvbeckwitt.videre.recommendations

import com.google.gson.GsonBuilder
import com.google.gson.ToNumberPolicy

private val json = GsonBuilder()
    .setObjectToNumberStrategy(ToNumberPolicy.LONG_OR_DOUBLE)
    .serializeNulls()
    .disableHtmlEscaping()
    .create()

internal fun evaluateLine(line: String): String = try {
    json.toJson(RecommendationEvaluator.evaluate(json.fromJson(line, Any::class.java)))
} catch (_: IllegalArgumentException) {
    """{"error":"invalid_recommendation_input"}"""
} catch (_: Exception) {
    """{"error":"recommendation_failed"}"""
}

fun main() {
    val output = System.out.bufferedWriter(Charsets.UTF_8)
    System.`in`.bufferedReader(Charsets.UTF_8).forEachLine { line ->
        output.write(evaluateLine(line))
        output.newLine()
        output.flush()
    }
}
