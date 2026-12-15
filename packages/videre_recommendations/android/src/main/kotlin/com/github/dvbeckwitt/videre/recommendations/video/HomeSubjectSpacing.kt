/*
 * Copyright (C) 2025-2026 Flow | A-EDev
 * Copyright (C) 2026 Videre contributors
 * Adapted from Flow Android Client, HomeSubjectSpacing.kt and HomeFeedAssembly.kt
 * at 80a3ee129d3cf5d5430fe126bce706181b06736b (https://github.com/Flow-Tube/Flow).
 * SPDX-License-Identifier: GPL-3.0-only
 */
package com.github.dvbeckwitt.videre.recommendations.video

private const val SUBJECT_RUN = 2
private const val SUBJECT_LOOKAHEAD = 12
private const val HOME_CHANNEL_GAP = 10

internal fun homeSubjectKeys(query: String?, seed: String?, topic: String?): Set<String> =
    buildSet {
        if (!query.isNullOrBlank()) add("search:$query")
        if (!seed.isNullOrBlank()) add("seed:$seed")
        if (!topic.isNullOrBlank()) add("topic:$topic")
    }

/** Space an already admitted Home ranking. Keep every card when alternatives run out. */
internal fun spaceHomeSubjects(
    videos: List<Video>,
    subjectsById: Map<String, Set<String>>,
    previous: List<Video> = emptyList(),
): List<Video> {
    if (videos.size < 2) return videos
    val remaining = videos.toMutableList()
    val result = ArrayList<Video>(videos.size)
    val channels = ArrayDeque<String>()
    val subjects = ArrayDeque<Set<String>>()
    previous.takeLast(HOME_CHANNEL_GAP).forEach { channels.addLast(it.channelId) }
    previous.takeLast(SUBJECT_RUN).forEach { subjects.addLast(subjectsById[it.id].orEmpty()) }

    fun channelFree(video: Video) = video.channelId.isBlank() || video.channelId !in channels
    fun subjectFree(video: Video) = subjects.size < SUBJECT_RUN ||
        subjectsById[video.id].orEmpty().none { key -> subjects.all { key in it } }

    while (remaining.isNotEmpty()) {
        val near = minOf(remaining.size, SUBJECT_LOOKAHEAD)
        val index = (0 until near).firstOrNull { channelFree(remaining[it]) && subjectFree(remaining[it]) }
            ?: remaining.indexOfFirst(::channelFree)
        val pick = remaining.removeAt(index.coerceAtLeast(0))
        result.add(pick)
        if (pick.channelId.isNotBlank()) {
            channels.addLast(pick.channelId)
            if (channels.size > HOME_CHANNEL_GAP) channels.removeFirst()
        }
        subjects.addLast(subjectsById[pick.id].orEmpty())
        if (subjects.size > SUBJECT_RUN) subjects.removeFirst()
    }
    return result
}
