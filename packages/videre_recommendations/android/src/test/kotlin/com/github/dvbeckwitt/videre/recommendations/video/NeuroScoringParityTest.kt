/*
 * Copyright (C) 2025-2026 Flow | A-EDev
 *
 * This file is part of Flow (https://github.com/Flow-Tube/Flow).
 */

package com.github.dvbeckwitt.videre.recommendations.video

import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.Random

/** The per-rank indexes must score exactly as the per-candidate code did. */
class NeuroScoringParityTest {
    private val words =
        listOf("guitar", "metal", "rock", "comedy", "recipe", "pixel", "review", "drift", "phonk", "chess", "anime", "linux")
    private val domains = listOf("", ":music", ":craft", ":nature")

    @Test
    fun `rewatch scoring prefers supplied music metadata and falls back to wording`() {
        val watched = WatchEntry(percentWatched = 1f, timestamp = 0L)
        val video = Video(id = "video", title = "Track 7", duration = 480)
        fun penalty(item: Video) = NeuroScoring.calculateWatchedPenalty(item, watched)

        assertEquals(1.0, penalty(video.copy(isMusic = true)), 0.0)
        assertEquals(1.0, penalty(video.copy(isMusic = true, category = "Education")), 0.0)
        assertEquals(1.0, penalty(video.copy(category = "music")), 0.0)
        val interview = video.copy(title = "Lofi remix explained")
        assertEquals(NeuroScoring.WATCHED_PENALTY_FULL, penalty(interview.copy(category = "Education")), 0.0)
        assertEquals(1.0, penalty(interview.copy(category = " ")), 0.0)
        assertEquals(NeuroScoring.WATCHED_PENALTY_FULL, penalty(video.copy(isMusic = true, duration = 481)), 0.0)
    }

    @Test
    fun musicFallbackMatchesWholeKeywordsInTitlesAndChannelNames() {
        val video = Video(id = "video", title = "Track 7", duration = 240)
        val watched = WatchEntry(percentWatched = 1f, timestamp = 0L)
        fun checkWording(text: String, expected: Double) {
            assertEquals(text, expected, NeuroScoring.calculateWatchedPenalty(video.copy(title = text), watched), 0.0)
            assertEquals(text, expected, NeuroScoring.calculateWatchedPenalty(video.copy(channelName = text), watched), 0.0)
        }

        for (text in listOf("Photography basics", "Rocket launch", "Phone features", "Discover Antarctica", "Population trends")) {
            checkWording(text, NeuroScoring.WATCHED_PENALTY_FULL)
        }
        for (text in listOf("Rap", "(ROCK)", "Hip Hop", "Track feat. Ana", "Track ft. Ana", "Songs", "Beats", "Covers", "Mixes", "Remixes")) {
            checkWording(text, 1.0)
        }
    }

    @Test
    fun titleSimilarityMatchesIntersectionOverUnion() {
        val titles = listOf(emptySet(), setOf("rock"), setOf("guitar"), words.take(3).toSet(), words.drop(2).toSet())
        for (left in titles) {
            for (right in titles) {
                val union = left.union(right)
                val expected = if (union.isEmpty()) 0.0 else left.intersect(right).size.toDouble() / union.size
                assertEquals(expected, NeuroVectorMath.calculateTitleSimilarity(left, right), 0.0)
            }
        }
    }

    private fun vector(
        random: Random,
        size: Int,
    ): ContentVector {
        val topics = LinkedHashMap<String, Double>()
        while (topics.size < size) {
            val word = words[random.nextInt(words.size)]
            val key =
                if (random.nextInt(4) ==
                    0
                ) {
                    "$word ${words[random.nextInt(words.size)]}"
                } else {
                    word + domains[random.nextInt(domains.size)]
                }
            topics[key] = random.nextDouble()
        }
        return ContentVector(topics, random.nextDouble(), random.nextDouble(), random.nextDouble())
    }

    @Test
    fun `prepared cosine equals the plain cosine`() {
        val random = Random(7)
        repeat(500) {
            val user = vector(random, 1 + random.nextInt(30))
            val content = vector(random, random.nextInt(25))
            val prepared = NeuroVectorMath.PreparedVector(user)

            assertEquals(NeuroVectorMath.calculateCosineSimilarity(user, content), NeuroVectorMath.calculateCosineSimilarity(prepared, content), 0.0)
        }
    }

    @Test
    fun `affinity boost matches the pairwise lookup`() {
        val random = Random(11)
        repeat(200) {
            val affinities = HashMap<String, Double>()
            repeat(40) {
                affinities[NeuroScoring.makeAffinityKey(words[random.nextInt(words.size)], words[random.nextInt(words.size)])] =
                    random.nextDouble()
            }
            val brain = UserBrain(totalInteractions = 500, globalVector = vector(random, 20), topicAffinities = affinities)
            val videoVector = vector(random, 8)
            val topics =
                videoVector.topics.keys
                    .map(NeuroScoring::stripDomainTag)
                    .distinct()
            var expected = 0.0
            for (i in topics.indices) {
                for (j in i + 1 until topics.size) {
                    expected +=
                        (affinities[NeuroScoring.makeAffinityKey(topics[i], topics[j])] ?: 0.0) * NeuroScoring.AFFINITY_BOOST_PER_PAIR
                }
            }

            assertEquals(expected.coerceAtMost(NeuroScoring.AFFINITY_MAX_BOOST_PER_VIDEO), NeuroScoring.affinityBoost(videoVector, params(brain)), 0.0)
        }
    }

    private fun params(brain: UserBrain) =
        ScoringParams(
            brain = brain,
            userSubs = emptySet(),
            timeContextVector = brain.globalVector,
            wPersonality = 0.4,
            wContext = 0.4,
            wNovelty = 0.2,
            isColdStart = false,
            isOnboarding = false,
            onboardingWarmup = 0.5,
            lemmatizedPreferred = emptySet(),
            sessionTopics = emptyList(),
            sessionVideoCount = 0,
            impressions = emptyMap(),
            watchHistory = emptyMap(),
            recentInteractions = emptyList(),
            candidatePoolSize = 100,
            now = 1_800_000_000_000L,
        )
}
