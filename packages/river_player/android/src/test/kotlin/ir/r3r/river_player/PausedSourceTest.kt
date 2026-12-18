package ir.r3r.river_player

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PausedSourceTest {
    private val prepared = mapOf(
        "key" to "load:1",
        "pausedPlaybackToken" to "test-lease",
        "uri" to "https://instance.example/watch.mpd",
        "formatHint" to "dash",
        "inlineDashManifest" to "validated manifest",
        "initialPositionMs" to 20000,
        "initialDashHeight" to 480,
        "headers" to mapOf("private-header" to "first account"),
        "playbackCache" to mapOf("sessionId" to "playback-session"),
        "showNotification" to false,
    )

    @Test
    fun aSelectedSourceMaySupplyItsNotificationMetadata() {
        val selected = prepared + mapOf("showNotification" to true, "title" to "Selected video")
        assertTrue(matchesPausedSource(prepared, selected))
    }

    @Test
    fun changesToDecoderSourceOrTransportRefuseTheHandoff() {
        val replacements = mapOf(
            "key" to "load:2",
            "pausedPlaybackToken" to "another-lease",
            "uri" to "https://another.example/watch.mpd",
            "inlineDashManifest" to "different manifest",
            "initialPositionMs" to 0,
            "initialDashHeight" to 720,
            "headers" to mapOf("private-header" to "another account"),
            "playbackCache" to mapOf("sessionId" to "other-playback-session"),
        )
        for ((key, value) in replacements) {
            assertFalse(key, matchesPausedSource(prepared, prepared + Pair(key, value)))
        }
    }
}
