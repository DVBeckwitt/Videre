package ir.r3r.river_player

import androidx.media3.common.TrackSelectionParameters
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class PausedVideoReadinessTest {
    @Test
    fun sourceAndRealOutputAreRequiredBeforePreparingTheDecoder() {
        val readiness = PausedVideoReadiness()
        readiness.configureSource()
        assertFalse(readiness.beginPreparation())
        readiness.recordRenderedFrame()
        assertFalse(readiness.hasRenderedFrame)

        readiness.attachOutput(Any())
        assertTrue(readiness.beginPreparation())
        assertFalse(readiness.beginPreparation())
        assertFalse(readiness.hasRenderedFrame)
        readiness.recordRenderedFrame()
        assertTrue(readiness.hasRenderedFrame)
    }

    @Test
    fun aRealFrameFromAReplacedOutputCannotBeUsedForAdoption() {
        val readiness = PausedVideoReadiness()
        val initialOutput = Any()
        readiness.attachOutput(initialOutput)
        assertFalse(readiness.beginPreparation())
        readiness.configureSource()
        assertTrue(readiness.beginPreparation())
        readiness.recordRenderedFrame()
        assertTrue(readiness.hasRenderedFrame)
        readiness.attachOutput(initialOutput)
        assertTrue(readiness.hasRenderedFrame)

        readiness.attachOutput(Any())
        assertFalse(readiness.hasRenderedFrame)
        assertFalse(readiness.beginPreparation())
        readiness.recordRenderedFrame()
        assertTrue(readiness.hasRenderedFrame)
        readiness.attachOutput(null)
        readiness.recordRenderedFrame()
        assertFalse(readiness.hasRenderedFrame)
    }

    @Test
    fun manualQualityWarmUsesExactHeightAndRestoresOnlyTheTemporaryMinimum() {
        val normal = TrackSelectionParameters.DEFAULT_WITHOUT_CONTEXT.buildUpon()
            .setMaxVideoSize(Int.MAX_VALUE, 480)
            .setMaxAudioBitrate(128_000)
            .build()
        val floor = PausedDashHeightFloor(normal, 480)
        val warm = floor.select(normal)
        assertEquals(480, warm.minVideoHeight)
        assertEquals(480, warm.maxVideoHeight)
        assertFalse(floor.allowNormalFallback(listOf(240, 360, 480, 720)))
        assertFalse(floor.acceptsDecodedHeight(360))
        assertTrue(floor.acceptsDecodedHeight(480))

        val active = floor.restore(warm)
        assertEquals(normal.minVideoHeight, active.minVideoHeight)
        assertEquals(normal.maxVideoHeight, active.maxVideoHeight)
        assertEquals(normal.maxAudioBitrate, active.maxAudioBitrate)
    }

    @Test
    fun aCroppedInlineManifestUsesTheNormalCapBeforeStartingAnyLoads() {
        val normal = TrackSelectionParameters.DEFAULT_WITHOUT_CONTEXT.buildUpon()
            .setMaxVideoSize(Int.MAX_VALUE, 480)
            .build()
        val floor = PausedDashHeightFloor(normal, 480)
        val selected = floor.select(normal, listOf(144, 240, 360, 436, 720))
        assertSame(normal, selected)
        // The first mapped-track event must not request re-selection.
        assertFalse(floor.allowNormalFallback(listOf(144, 240, 360, 436, 720)))
        assertTrue(floor.acceptsDecodedHeight(436))
        assertFalse(floor.acceptsDecodedHeight(720))
    }

    @Test
    fun absentExactHeightKeepsTheOrdinaryLowerQualityFallback() {
        val normal = TrackSelectionParameters.DEFAULT_WITHOUT_CONTEXT.buildUpon()
            .setMaxVideoSize(Int.MAX_VALUE, 480)
            .build()
        val floor = PausedDashHeightFloor(normal, 480)
        assertFalse(floor.allowNormalFallback(emptyList()))
        assertTrue(floor.allowNormalFallback(listOf(360, 720)))
        assertFalse(floor.allowNormalFallback(listOf(360, 720)))
        assertTrue(floor.acceptsDecodedHeight(360))
        assertFalse(floor.acceptsDecodedHeight(720))
        assertFalse(floor.acceptsDecodedHeight(0))
        assertEquals(normal, floor.restore(floor.select(normal)))
    }
}
