package ir.r3r.river_player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class RewindHoldClockTest {
    private val startedAtNanos = 5_000_000_000L

    @Test
    fun releasingBeforeAnyFramesArriveUsesTheRewindTarget() {
        val clock = RewindHoldClock(120_000L, 2.0, startedAtNanos)

        assertEquals(
            119_000L,
            clock.settlePositionMs(startedAtNanos + 500_000_000L, null, commitTarget = true)
        )
    }

    @Test
    fun rewindKeepsMovingPastTheOldestCachedFrame() {
        val clock = RewindHoldClock(120_000L, 4.0, startedAtNanos)
        val lastFrameMs = 118_000L

        assertEquals(lastFrameMs, clock.positionMs(startedAtNanos + 500_000_000L))
        assertEquals(117_000L, clock.positionMs(startedAtNanos + 750_000_000L))
        assertEquals(
            115_000L,
            clock.settlePositionMs(startedAtNanos + 1_250_000_000L, lastFrameMs, commitTarget = true)
        )
    }

    @Test
    fun cancelUsesOnlyTheLastFrameThatWasDisplayed() {
        val clock = RewindHoldClock(120_000L, 2.0, startedAtNanos)
        val canceledAtNanos = startedAtNanos + 2_000_000_000L

        assertNull(clock.settlePositionMs(canceledAtNanos, null, commitTarget = false))
        assertEquals(119_200L, clock.settlePositionMs(canceledAtNanos, 119_200L, commitTarget = false))
    }

    @Test
    fun rewindStopsAtTheStartOfTheVideo() {
        val clock = RewindHoldClock(1_000L, 4.0, startedAtNanos)
        val endedAtNanos = startedAtNanos + 500_000_000L

        assertEquals(0L, clock.positionUs(endedAtNanos))
        assertEquals(0L, clock.positionMs(endedAtNanos))
        assertEquals(0L, clock.settlePositionMs(endedAtNanos, 200L, commitTarget = true))
    }

    @Test
    fun audioUsesMicrosecondPositionsAtFractionalRates() {
        val clock = RewindHoldClock(24_000L, 2.5, startedAtNanos)

        assertEquals(24_000_000L, clock.positionUs(startedAtNanos - 1_000_000L))
        assertEquals(23_996_250L, clock.positionUs(startedAtNanos + 1_500_000L))
    }
}
