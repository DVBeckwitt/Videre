package ir.r3r.river_player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class FrameTimestampsTest {
    @Test
    fun coalescedSurfaceFramesUseTheirOwnMediaTimestamp() {
        val frames = FrameTimestamps()
        frames.offer(100_000L, 25_000L)
        frames.offer(150_000L, 50_000L)
        frames.offer(200_000L, 75_000L)

        assertEquals(50_000L, frames.take(150_000L))
        assertNull(frames.take(100_000L))
        assertEquals(75_000L, frames.take(200_000L))
    }

    @Test
    fun immediateCodecFrameDoesNotInheritTheScheduledFramesPosition() {
        val frames = FrameTimestamps()
        frames.offer(150_000L, 50_000L)
        frames.offer(100_000L, 25_000L)

        assertEquals(25_000L, frames.take(100_000L))
        assertEquals(50_000L, frames.take(150_000L))
        frames.offer(200_000L, 75_000L)
        frames.clear()
        assertNull(frames.take(200_000L))
    }
}
