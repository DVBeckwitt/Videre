package ir.r3r.river_player

import androidx.media3.common.TrackSelectionParameters
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DashVideoHeightTest {
    private val heights = listOf(360, 720, 1080)
    private val initial = TrackSelectionParameters.DEFAULT_WITHOUT_CONTEXT.buildUpon()
        .setMaxAudioBitrate(128_000)
        .build()

    @Test
    fun manualQualityLeavesLowerRenditionsAvailableAndPreservesAudio() {
        val capped = requireNotNull(initial.withDashVideoHeight(720, heights))
        assertEquals(720, capped.maxVideoHeight)
        assertEquals(Int.MAX_VALUE, capped.maxVideoWidth)
        assertEquals(Int.MAX_VALUE, capped.maxVideoBitrate)
        assertTrue(capped.overrides.isEmpty())
        assertEquals(128_000, capped.maxAudioBitrate)

        val auto = requireNotNull(capped.withDashVideoHeight(0, heights))
        assertEquals(Int.MAX_VALUE, auto.maxVideoHeight)
        assertTrue(auto.overrides.isEmpty())
    }

    @Test
    fun absentSourceAndUnsupportedHeightDoNotChangeSelection() {
        assertNull(initial.withDashVideoHeight(0, null))
        assertNull(initial.withDashVideoHeight(480, heights))
    }
}
