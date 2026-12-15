/*
 * Copyright (C) 2026 Videre contributors
 * Adapter for Flow Android Client's MusicBrain, pinned at
 * 565d1f7a3da4ca8e54463b029f151ef87415858a.
 * https://github.com/Flow-Tube/Flow
 * SPDX-License-Identifier: GPL-3.0-only
 */
package com.github.dvbeckwitt.videre.recommendations.music

import com.github.dvbeckwitt.videre.recommendations.SubscriptionChannel

/**
 * Stateless batch boundary around the upstream music algorithms. It performs no
 * I/O and does not own a player, network client, preferences or durable storage.
 * A listen event is one finalized playback occurrence, never a progress tick.
 */
object MusicEvaluator {
    fun evaluate(
        state: Map<String, Any?>,
        candidates: List<Map<String, Any?>>,
        events: List<Map<String, Any?>>,
        nowMs: Long,
        surface: String = MusicBrainRanker.SURFACE_QUICK_PICKS,
        subscriptionChannels: List<SubscriptionChannel> = emptyList(),
        explicitInterests: List<String> = emptyList(),
        subscriptionInterests: List<String> = emptyList(),
    ): Map<String, Any?> {
        require(candidates.size <= 1000 && events.size <= 1000) { "Music batch is oversized" }
        require(nowMs >= 0) { "Invalid evaluation time" }
        val brain = MusicStateCodec.decode(state)
        val processed = LinkedHashSet(MusicStateCodec.strings(state["processedEventIds"], MusicStateCodec.EVENT_LIMIT))
        // Retain the incoming snapshot throughout this batch, even if its oldest
        // ids leave the bounded persisted ring while newer events are applied.
        val deliveredThisBatch = HashSet(processed)
        val anchor = MusicStateCodec.entries(state["sessionAnchor"], 2)
        var previousArtist = MusicStateCodec.string(anchor["artistKey"], 512).takeIf { it.isNotEmpty() }
        var previousAt = MusicStateCodec.timestamp(anchor["atMs"])
        if (nowMs < previousAt || nowMs - previousAt >= MusicBrainParams.SESSION_GAP_MS) previousArtist = null
        var applied = 0
        var ignored = 0
        var searchKey: String? = null

        events.sortedBy { MusicStateCodec.timestamp(it["timeMs"], nowMs) }.forEach { event ->
            val eventId = MusicStateCodec.string(event["id"], 512)
            require(eventId.isNotBlank()) { "Music event needs a stable id" }
            if (!deliveredThisBatch.add(eventId)) return@forEach
            processed.add(eventId)
            while (processed.size > MusicStateCodec.EVENT_LIMIT) processed.remove(processed.first())
            val type = MusicStateCodec.string(event["type"], 40)
            val at = MusicStateCodec.timestamp(event["timeMs"], nowMs).coerceAtMost(nowMs)
            val autoplay = event["source"] == "autoplay"
            if (type == "search" || type == "genreListen") {
                val learned = if (type == "search") {
                    val queryHash = event["queryHash"] as? String
                        ?: MusicActionSignals.queryKey(MusicStateCodec.string(event["query"], 400))
                    searchKey = queryHash
                    queryHash != null && brain.actions.recordSearchKey(queryHash, at)
                } else {
                    val (played, duration) = playbackTime(event)
                    val genre = MusicStateCodec.string(event["genre"], 80).trim().lowercase()
                    event["candidate"] == null && duration > 0.0 && played / duration >= MusicBrainParams.COUNT_MILESTONE &&
                        brain.actions.recordGenre(genre, at, if (autoplay) MusicBrainParams.AUTOPLAY_LEARNING_WEIGHT else 1.0)
                }
                if (learned) applied++ else ignored++
                return@forEach
            }
            val candidate = MusicStateCodec.entries(event["candidate"], 40)
            val track = parseTrack(candidate, brain)
            if (track.artistKey.isEmpty() || (track.id.isEmpty() && type in trackEvents)) {
                ignored++
                return@forEach
            }
            val signal = MusicSignal(
                trackId = track.id,
                artistKey = track.artistKey,
                artistDisplay = track.artist,
                genre = track.genre,
                percentPlayed = 0.0,
                title = track.title,
                thumbnail = "",
                uploaderKey = track.uploaderKey,
                creditedArtist = track.creditedArtist,
            )
            when (type) {
                "listen", "like" -> {
                    val (played, duration) = playbackTime(event)
                    val fraction = if (type == "listen" && duration > 0) (played / duration).coerceIn(0.0, 1.0) else 0.0
                    val crossed = MusicBrainLearn.newlyCrossed(0.0, fraction)
                    if (crossed.isEmpty() && type != "like") {
                        ignored++
                        return@forEach
                    }
                    // Imported counters must not overflow the upstream Int counters.
                    // A name-key entry may be folded into the explicit id during learning.
                    val nameKey = track.artist.trim().lowercase()
                    val oldNamePlays = if (isIdKeyedArtist(track.artistKey) &&
                        !track.artistKey.startsWith("uploader:") && nameKey != track.artistKey
                    ) {
                        brain.artistAffinity[nameKey]?.plays ?: 0
                    } else 0
                    val combinedPlays = (brain.artistAffinity[track.artistKey]?.plays ?: 0).toLong() + oldNamePlays
                    val willCount = type == "like" || crossed.any { it >= MusicBrainParams.COUNT_MILESTONE }
                    require(combinedPlays + (if (willCount) 1 else 0) <= Int.MAX_VALUE && (!willCount || brain.totalPlays < Int.MAX_VALUE)) {
                        "Music play counter is out of range"
                    }
                    val coArtist = previousArtist?.takeIf {
                        it != track.artistKey && at >= previousAt && at - previousAt < MusicBrainParams.SESSION_GAP_MS
                    }
                    val counted = MusicBrainLearn.applyMusicSignal(
                        brain,
                        signal.copy(percentPlayed = fraction, isExplicitLike = type == "like", autoplay = autoplay && type == "listen"),
                        crossed,
                        at,
                        // Upstream explicit likes update the anchor but do not create a co-listen edge.
                        if (type == "like") null else coArtist,
                    )
                    if (counted && (!autoplay || type == "like")) {
                        previousArtist = track.artistKey
                        previousAt = at
                    }
                    applied++
                }
                "dislike", "notInterested", "not_interested" -> {
                    MusicBrainLearn.applyDislike(brain, track.artistKey, at)
                    applied++
                }
                "block" -> {
                    MusicBrainLearn.blockArtist(brain, track.artistKey)
                    applied++
                }
                "unblock" -> {
                    MusicBrainLearn.unblockArtist(brain, track.artistKey)
                    applied++
                }
                "save", "playlistAdd" -> {
                    if (track.artistKey.length <= 512 &&
                        brain.actions.recordSave(track.id, track.artistKey, at, playlist = type == "playlistAdd")) {
                        applied++
                    } else ignored++
                }
                "skip" -> {
                    val (played, duration) = playbackTime(event)
                    if (event["source"] == "selected" && event["intentional"] == true && duration > 0.0 &&
                        played in 1_000.0..30_000.0 && played / duration < MusicBrainParams.milestones.first() &&
                        brain.actions.recordSkip(track.id, at)) {
                        applied++
                    } else ignored++
                }
                else -> throw IllegalArgumentException("Unsupported music event type: $type")
            }
        }

        MusicBrainLearn.decayRotationIfDue(brain, nowMs)
        MusicBrainLearn.prune(brain)
        brain.actions.prune(nowMs)
        // Bound per-bucket genre evidence at the same genre cap as the upstream global model.
        brain.timeBuckets.values.forEach { genres ->
            if (genres.size > MusicBrainParams.GENRE_AFFINITY_MAX) {
                genres.keys.retainAll(genres.entries.sortedByDescending { it.value }.take(MusicBrainParams.GENRE_AFFINITY_MAX).map { it.key }.toSet())
            }
        }

        // The upstream facade filters blocked singletons before calling rank(), which short-circuits.
        val tracks = candidates.map { parseTrack(it, brain) }.filter { it.id.isNotEmpty() }
            .distinctBy { it.id }.filterNot { track ->
                brain.isArtistBlocked(track.artistKey) ||
                    track.uploaderKey?.let(brain::isArtistBlocked) == true ||
                    track.creditedUploaderArtist?.let(brain::isArtistBlocked) == true
            }
        val preferences = MusicInterestPreferences(explicitInterests, subscriptionInterests)
        val matches = tracks.map { preferences.match(it.title, it.artist, it.genre) }
        val actionScorer = brain.actions.forRanking(nowMs)
        val actionMatches = tracks.map { actionScorer.match(it.id, it.artistKey, it.artist, it.title, it.genre) }
        val inputs = tracks.mapIndexed { index, track ->
            MusicRankInput(track.id, track.artistKey, track.genre, matches[index]?.boost ?: 0.0, actionMatches[index].adjustment)
        }
        val next = MusicStateCodec.encode(brain)
        val hidden = MusicBrainLearn.hiddenArtistKeys(brain, nowMs)
        // The caller sends only followed channels with verified Music metadata.
        // Use Flow's favourite-artist affinity floor in a temporary ranking model.
        val rankedArtists = tracks.map { it.artistKey }.toSet()
        val followed = buildMap {
            subscriptionChannels.forEach { channel ->
                put("uploader:${channel.id}", channel.name)
                val creditedKey = "artist:${channel.id}"
                if (creditedKey in rankedArtists) put(creditedKey, channel.name)
            }
        }.filterKeys { it !in hidden }
        val rankingBrain = if (followed.isEmpty()) brain else MusicStateCodec.decode(next).also { copy ->
            followed.forEach { (key, name) -> MusicBrainLearn.setFavouriteArtist(copy, key, name, favourite = true) }
        }
        val order = MusicBrainRanker.rank(rankingBrain, inputs, surface, nowMs)
        val weights = MusicBrainRanker.surfaceWeights(surface)
        val anchors = rankingBrain.topArtists(MusicBrainParams.COOC_ANCHOR_ARTISTS).map { it.first }
        val bucket = MusicTimeBucket.fromTimestamp(nowMs)
        val ranked = order.map { index ->
            val track = tracks[index]
            linkedMapOf<String, Any?>(
                "id" to track.id,
                // This is the upstream score before novelty composition and artist spreading.
                "score" to MusicBrainRanker.scoreCandidate(rankingBrain, inputs[index], weights, anchors, bucket, nowMs),
                "reason" to reason(brain, inputs[index], anchors, nowMs, track.artistKey in followed, matches[index]?.label, actionMatches[index].reason),
            )
        }
        next["processedEventIds"] = processed.toList()
        if (previousArtist != null && nowMs >= previousAt && nowMs - previousAt < MusicBrainParams.SESSION_GAP_MS) {
            next["sessionAnchor"] = linkedMapOf("artistKey" to previousArtist, "atMs" to previousAt)
        }
        return linkedMapOf(
            "state" to next,
            "ranked" to ranked,
            "summary" to linkedMapOf(
                "domain" to "music",
                "totalPlays" to brain.totalPlays,
                "artistCount" to brain.artistAffinity.size,
                "discoveryAppetite" to brain.discoveryAppetite,
                "appliedEvents" to applied,
                "ignoredEvents" to ignored,
                "searchKey" to searchKey,
                "scoresArePreDiversity" to true,
                "topArtists" to brain.topArtists(12).map { (key, score) ->
                    linkedMapOf("key" to key, "name" to (brain.artistAffinity[key]?.display ?: ""), "score" to score)
                },
                "blockedArtists" to brain.blockedArtists.sorted(),
                "hiddenArtists" to hidden.sorted(),
                "genrePreferences" to MusicActionSignals.exploreGenres
                    .map { it to MusicBrainRanker.genreAffinity(brain, it, nowMs) }
                    .filter { it.second >= 0.02 }.sortedByDescending { it.second }.map { it.first },
                "onRepeat" to MusicBrainRanker.heavyRotation(brain, nowMs, 16).filterNot { brain.trackMeta[it]?.artistKey in hidden },
                "rediscover" to MusicBrainRanker.rediscover(brain, nowMs, 12),
                "timeOfDay" to MusicBrainRanker.timeOfDayRotation(brain, nowMs, 12),
                "timeBucket" to bucket.wireName,
                "dailyMixes" to MusicBrainMixes.dailyMixes(brain, nowMs, 3).map {
                    linkedMapOf("label" to it.label, "seedTrackIds" to it.seedTrackIds)
                },
            ),
        )
    }

    private val trackEvents = setOf("listen", "like", "save", "playlistAdd", "skip")

    private fun playbackTime(event: Map<String, Any?>): Pair<Double, Double> =
        MusicStateCodec.number(event["playedMs"], 0.0, 0.0, 1.0e12) to
            MusicStateCodec.number(event["durationMs"], 0.0, 0.0, 1.0e12)

    private data class Track(
        val id: String,
        val title: String,
        val artist: String,
        val artistKey: String,
        val uploaderKey: String?,
        val creditedArtist: Boolean,
        val genre: String?,
    ) {
        val creditedUploaderArtist: String?
            get() = artistKey.takeIf { creditedArtist && musicUploaderKey.matches(it) }
                ?.let { "artist:${it.removePrefix("uploader:")}" }
    }

    private val artistCreditKey = Regex("^artist:UC[A-Za-z0-9_-]{22}$")

    private fun parseTrack(candidate: Map<String, Any?>, brain: MusicBrain): Track {
        val id = MusicStateCodec.string(candidate["id"], 512).trim()
        val artist = MusicStateCodec.string(candidate["artist"]).trim()
        val provided = MusicStateCodec.string(candidate["artistKey"], 512)
        val known = brain.trackMeta[id]
        // Recover an uploader only from the same track. A verified performer
        // credit still takes priority for artist affinity.
        val suppliedUploader = provided.takeIf(musicUploaderKey::matches)
            ?: (candidate["authorId"] as? String)?.let { "uploader:$it" }?.takeIf(musicUploaderKey::matches)
        val knownUploader = known?.uploaderKey ?: known?.artistKey?.takeIf(musicUploaderKey::matches)
        val uploader = suppliedUploader ?: knownUploader
        val credited = candidate["creditedArtist"] == true && artist.isNotEmpty() &&
            (artistCreditKey.matches(provided) || musicUploaderKey.matches(provided) || provided.startsWith("name:"))
        val knownCredit = known?.takeIf {
            !credited && it.creditedArtist && (suppliedUploader == null || suppliedUploader == knownUploader)
        }
        val display = knownCredit?.artist ?: artist
        val key = musicArtistKey(if (credited) provided else knownCredit?.artistKey ?: uploader ?: provided, display)
        return Track(
            id = id,
            title = MusicStateCodec.string(candidate["title"]),
            artist = display,
            artistKey = key,
            uploaderKey = uploader?.takeIf { it != key },
            creditedArtist = credited || knownCredit != null,
            genre = MusicStateCodec.string(candidate["genre"], 512).trim().lowercase().takeIf { it.isNotEmpty() },
        )
    }

    private fun reason(
        brain: MusicBrain,
        input: MusicRankInput,
        anchors: List<String>,
        nowMs: Long,
        followed: Boolean,
        interest: String?,
        actionReason: String?,
    ): String = when {
        MusicBrainRanker.isInDislikeCooldown(brain, input.artistKey, nowMs) -> "Lower priority after your feedback"
        interest != null -> "Related to $interest"
        // Flow records a counted occurrence for either a listen or an explicit like.
        MusicBrainRanker.baseLevelActivation(brain, input.trackId, nowMs) > 0.0 -> "A song you have listened to or liked"
        actionReason != null -> actionReason
        followed -> "From a music creator you follow"
        (brain.artistAffinity[input.artistKey]?.score ?: 0.0) > 0.0 -> "An artist you have listened to or liked"
        MusicBrainRanker.coocScore(brain, input.artistKey, anchors) > 0.0 -> "An artist linked to others you listen to or like"
        (input.genre?.let { MusicBrainRanker.genreAffinity(brain, it, nowMs) } ?: 0.0) > 0.0 -> "A genre from your listens or likes"
        input.artistKey.isNotEmpty() && input.artistKey !in brain.seenArtists -> "A new artist to explore"
        else -> "From the available music candidates"
    }
}
