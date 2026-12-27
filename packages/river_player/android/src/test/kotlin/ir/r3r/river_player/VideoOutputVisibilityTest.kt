package ir.r3r.river_player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class VideoOutputVisibilityTest {
    private var interactive = true
    private var locked = false
    private var checks = 0
    private val transitions = mutableListOf<Boolean>()
    private val output = VideoOutputVisibility({
        checks++
        interactive && !locked
    }) { transitions.add(it) }

    @Test
    fun restoresOnReturnWhenTheUnlockBroadcastIsMissing() {
        output.refresh()
        interactive = false
        output.refresh()
        output.restore()
        interactive = true
        locked = true
        output.refresh()
        output.restore()
        assertFalse(output.enabled)
        locked = false
        output.restore()
        output.refresh()
        assertEquals(listOf(true, false, true), transitions)
    }

    @Test
    fun playChecksOnlyDetachedOutputAndNeverEnablesItBehindTheLock() {
        locked = true
        output.refresh()
        output.restore()
        assertFalse(output.enabled)
        locked = false
        output.restore()
        repeat(3) { output.restore() }
        assertEquals(listOf(true), transitions)
        assertEquals(3, checks)
    }
}
