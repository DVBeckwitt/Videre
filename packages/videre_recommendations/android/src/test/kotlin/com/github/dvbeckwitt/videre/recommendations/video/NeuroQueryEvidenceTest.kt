/*
 * Copyright (C) 2025-2026 Flow | A-EDev
 *
 * Adapted from Flow Android Client at 80a3ee129d3cf5d5430fe126bce706181b06736b.
 * https://github.com/Flow-Tube/Flow
 * SPDX-License-Identifier: GPL-3.0-only
 */

package com.github.dvbeckwitt.videre.recommendations.video

import org.junit.Assert.assertTrue
import org.junit.Assert.assertFalse
import org.junit.Test

/** When a topic has earned a search of its own (#2735). */
class NeuroQueryEvidenceTest {
    private val oneFullWatch =
        TopicEvidence(positiveSignals = 2, watchSignals = 1, positiveScore = 1.7, videoIds = setOf("a"), channelIds = setOf("c"))
    private val twoVideos = oneFullWatch.copy(positiveSignals = 4, watchSignals = 2, positiveScore = 3.4, videoIds = setOf("a", "b"))

    @Test
    fun `one watched video does not make a bare word a search for a viewer with history`() {
        assertFalse(NeuroQueryEvidence.earnsSearch("regatta", oneFullWatch, matureBrain = true))
    }

    @Test
    fun `a second video with the word makes it a search`() {
        assertTrue(NeuroQueryEvidence.earnsSearch("regatta", twoVideos, matureBrain = true))
    }

    @Test
    fun `watching the same video twice is still one video`() {
        val rewatched = oneFullWatch.copy(positiveSignals = 4, watchSignals = 2, positiveScore = 3.4)

        assertFalse(NeuroQueryEvidence.earnsSearch("regatta", rewatched, matureBrain = true))
    }

    @Test
    fun `a phrase from one video keeps today's rule`() {
        assertTrue(NeuroQueryEvidence.earnsSearch("sailing regatta", oneFullWatch, matureBrain = true))
    }

    @Test
    fun `a new viewer keeps today's rule, so the first watches still give searches`() {
        assertTrue(NeuroQueryEvidence.earnsSearch("regatta", oneFullWatch, matureBrain = false))
    }

    @Test
    fun `a like, a save or a typed search is enough for one word`() {
        val liked = oneFullWatch.copy(explicitSignals = 1)
        val typed = TopicEvidence(positiveSignals = 1, explicitSignals = 1, positiveScore = 1.0)

        assertTrue(NeuroQueryEvidence.earnsSearch("regatta", liked, matureBrain = true))
        assertTrue(NeuroQueryEvidence.earnsSearch("regatta", typed, matureBrain = true))
    }

    @Test
    fun `a topic turned down as often as chosen is not searched`() {
        val turnedDown = twoVideos.copy(negativeSignals = 4)

        assertTrue(NeuroQueryEvidence.isTurnedDown(turnedDown))
        assertFalse(NeuroQueryEvidence.earnsSearch("regatta", turnedDown, matureBrain = true))
        assertFalse(NeuroQueryEvidence.earnsSearch("sailing regatta", turnedDown, matureBrain = false))
        assertFalse(NeuroQueryEvidence.earnsSearch("regatta", turnedDown.copy(explicitSignals = 1), matureBrain = true))
    }

    @Test
    fun `a topic chosen more often than turned down is still searched`() {
        val mostlyWanted = twoVideos.copy(negativeSignals = 3)

        assertFalse(NeuroQueryEvidence.isTurnedDown(mostlyWanted))
        assertTrue(NeuroQueryEvidence.earnsSearch("regatta", mostlyWanted, matureBrain = true))
    }

    @Test
    fun `no rejection is not a turn down`() {
        assertFalse(NeuroQueryEvidence.isTurnedDown(TopicEvidence()))
    }

    @Test
    fun `thin evidence earns nothing, as before`() {
        val oneClick = TopicEvidence(positiveSignals = 1, positiveScore = 0.2, videoIds = setOf("a"))

        assertFalse(NeuroQueryEvidence.earnsSearch("sailing regatta", oneClick, matureBrain = true))
        assertFalse(NeuroQueryEvidence.earnsSearch("sailing regatta", oneClick, matureBrain = false))
    }

    @Test
    fun `exploration skips a passing word and a turned-down topic for a viewer with history`() {
        assertFalse(NeuroQueryEvidence.earnsExploration("regatta", oneFullWatch, matureBrain = true))
        assertTrue(NeuroQueryEvidence.earnsExploration("regatta", twoVideos, matureBrain = true))
        assertTrue(NeuroQueryEvidence.earnsExploration("sailing regatta", null, matureBrain = true))
        assertFalse(
            NeuroQueryEvidence.earnsExploration("sailing regatta", twoVideos.copy(negativeSignals = 4), matureBrain = true),
        )
    }

    @Test
    fun `exploration still guesses at a topic nothing is recorded about`() {
        assertTrue(NeuroQueryEvidence.earnsExploration("regatta", null, matureBrain = true))
        assertTrue(NeuroQueryEvidence.earnsExploration("sailing regatta", null, matureBrain = true))
    }

    @Test
    fun `exploration is unchanged for a new viewer`() {
        assertTrue(NeuroQueryEvidence.earnsExploration("regatta", null, matureBrain = false))
        assertTrue(NeuroQueryEvidence.earnsExploration("regatta", oneFullWatch, matureBrain = false))
    }

    @Test
    fun `a viewer has history past fifty interactions`() {
        assertFalse(NeuroQueryEvidence.isMature(UserBrain(totalInteractions = 50)))
        assertTrue(NeuroQueryEvidence.isMature(UserBrain(totalInteractions = 51)))
    }

    @Test
    fun `a high-scoring cluster cannot reintroduce a rejected bare query`() {
        val discovery = NeuroDiscovery(emptyList(), NeuroTokenizer())
        val topic = "regatta"
        val viewer = UserBrain(
            totalInteractions = 51,
            globalVector = ContentVector(topics = mapOf(topic to 0.8)),
            topicEvidence = mapOf(topic to oneFullWatch),
        )
        fun proposes(brain: UserBrain) =
            discovery.generateQueries(brain, now = 1_800_000_000_000L) { FlowPersona.EXPLORER }
                .any { it.query == topic }

        assertFalse(proposes(viewer))
        assertTrue(proposes(viewer.copy(totalInteractions = 50)))
        assertTrue(proposes(viewer.copy(topicEvidence = mapOf(topic to twoVideos))))
        assertTrue(proposes(viewer.copy(topicEvidence = mapOf(topic to oneFullWatch.copy(explicitSignals = 1)))))
        assertTrue(proposes(viewer.copy(preferredTopics = setOf(topic))))
        assertFalse(proposes(viewer.copy(topicEvidence = mapOf(topic to twoVideos.copy(negativeSignals = 4)))))
    }

    @Test
    fun `a retained single-word chip stays selectable without starting a weak background search`() {
        val now = 1_800_000_000_000L
        fun canPrepare(topic: String, evidence: TopicEvidence, interactions: Int = 51, picks: Set<String> = emptySet()): Boolean {
            val viewer = UserBrain(
                totalInteractions = interactions,
                globalVector = ContentVector(topics = mapOf(topic to 0.8)),
                topicEvidence = mapOf(topic to evidence),
                interestChips = InterestChipSet(mapOf(topic to 0.8), now - 1),
                preferredTopics = picks,
            )
            val chip = interestChips(viewer, NeuroTokenizer(), now, { null }, emptyMap()).second.single()
            assertTrue((chip["queries"] as List<*>).contains(topic))
            return chip["canPrefetch"] == true
        }

        assertFalse(canPrepare("regatta", oneFullWatch))
        assertTrue(canPrepare("regatta", twoVideos))
        assertTrue(canPrepare("regatta", oneFullWatch, picks = setOf("regatta")))
        assertTrue(canPrepare("regatta", oneFullWatch, interactions = 50))
        assertTrue(canPrepare("sailing regatta", oneFullWatch))
    }
}
