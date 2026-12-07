package ir.r3r.river_player

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test
import java.nio.ShortBuffer

class RewindPcmHistoryTest {
    @Test
    fun readsStereoFramesInReverseOrderWithoutSwappingChannels() {
        val pcm = RewindPcmHistory(1000, 2, 8)
        pcm.append(4_000_000, ShortBuffer.wrap(shortArrayOf(1, 11, 2, 12)))
        pcm.append(4_002_000, ShortBuffer.wrap(shortArrayOf(3, 13, 4, 14)))

        val cursor = requireNotNull(pcm.cursorAt(4_004_000))
        val output = ShortArray(8)
        assertEquals(8, pcm.readBackwards(cursor, 1.0, output))
        assertArrayEquals(shortArrayOf(4, 14, 3, 13, 2, 12, 1, 11), output)
        assertEquals(0, pcm.readBackwards(cursor, 1.0, output))
        assertEquals(4_000_000L, pcm.positionOf(cursor))
    }

    @Test
    fun resamplesAtTheSelectedReverseRateAcrossAudioWrites() {
        val pcm = RewindPcmHistory(1000, 2, 16)
        pcm.append(0, ShortBuffer.wrap(shortArrayOf(
            0, 10, 2, 12, 4, 14, 6, 16, 8, 18, 10, 20, 12, 22, 14, 24
        )))

        val double = requireNotNull(pcm.cursorAt(8000))
        val chunk = ShortArray(4)
        assertEquals(4, pcm.readBackwards(double, 2.0, chunk))
        assertArrayEquals(shortArrayOf(13, 23, 9, 19), chunk)
        assertEquals(4000L, pcm.positionOf(double))
        assertEquals(4, pcm.readBackwards(double, 2.0, chunk))
        assertArrayEquals(shortArrayOf(5, 15, 1, 11), chunk)

        val quadruple = requireNotNull(pcm.cursorAt(8000))
        assertEquals(4, pcm.readBackwards(quadruple, 4.0, chunk))
        assertArrayEquals(shortArrayOf(11, 21, 3, 13), chunk)
        assertEquals(0L, pcm.positionOf(quadruple))
    }

    @Test
    fun retainsOnlyNewestFramesAsHistoryWraps() {
        val pcm = RewindPcmHistory(1000, 1, 4)
        pcm.append(0, ShortBuffer.wrap(shortArrayOf(1, 2, 3)))
        pcm.append(3000, ShortBuffer.wrap(shortArrayOf(4, 5, 6)))

        assertNull(pcm.cursorAt(2000))
        val cursor = requireNotNull(pcm.cursorAt(6000))
        val output = ShortArray(4)
        assertEquals(4, pcm.readBackwards(cursor, 1.0, output))
        assertArrayEquals(shortArrayOf(6, 5, 4, 3), output)
    }

    @Test
    fun discontinuousInputInvalidatesOldCursorsAndRejectsUnknownPositions() {
        val pcm = RewindPcmHistory(1000, 1, 4)
        pcm.append(0, ShortBuffer.wrap(shortArrayOf(1, 2)))
        val beforeSeek = requireNotNull(pcm.cursorAt(2000))
        pcm.append(100_000, ShortBuffer.wrap(shortArrayOf(3, 4)))

        assertEquals(0, pcm.readBackwards(beforeSeek, 1.0, ShortArray(4)))
        assertNull(pcm.cursorAt(2000))
        assertNull(pcm.cursorAt(103_000))
        assertNotNull(pcm.cursorAt(102_000))
    }

    @Test
    fun seekingWithinBufferedHistoryKeepsEarlierAudioForAnImmediateSecondHold() {
        val pcm = RewindPcmHistory(1000, 1, 8)
        pcm.append(0, ShortBuffer.wrap(shortArrayOf(1, 2, 3, 4, 5, 6)))
        pcm.append(3000, ShortBuffer.wrap(shortArrayOf(4, 5)))

        val cursor = requireNotNull(pcm.cursorAt(4000))
        val output = ShortArray(4)
        assertEquals(4, pcm.readBackwards(cursor, 1.0, output))
        assertArrayEquals(shortArrayOf(4, 3, 2, 1), output)
    }

    @Test
    fun overlappingDecodedWindowContinuesFromPreviousReadPosition() {
        val newer = RewindPcmHistory(1000, 1, 5)
        newer.append(3_000, ShortBuffer.wrap(shortArrayOf(4, 5, 6, 7, 8)))
        val older = RewindPcmHistory(1000, 1, 5)
        older.append(0, ShortBuffer.wrap(shortArrayOf(1, 2, 3, 4, 5)))

        val newCursor = requireNotNull(newer.cursorAt(8_000))
        val output = ShortArray(5)
        assertEquals(5, newer.readBackwards(newCursor, 1.0, output))
        assertArrayEquals(shortArrayOf(8, 7, 6, 5, 4), output)

        val oldCursor = requireNotNull(older.cursorAt(newer.positionOf(newCursor)))
        assertEquals(3, older.readBackwards(oldCursor, 1.0, output))
        assertArrayEquals(shortArrayOf(3, 2, 1), output.copyOf(3))
    }
}
