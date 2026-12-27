package ir.r3r.river_player

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class InitialSeekTest {
    @Test
    fun onlyAnExplicitSeekToTheEndCanFinishBeforeReady() {
        assertFalse(startsAtEnd(null, 5000))
        assertFalse(startsAtEnd(0, 0))
        assertFalse(startsAtEnd(0, 5000))
        assertFalse(startsAtEnd(4900, 5000))
        assertFalse(startsAtEnd(5000, -1))
        assertTrue(startsAtEnd(5000, 5000))
        assertTrue(startsAtEnd(5100, 5000))
    }
}
