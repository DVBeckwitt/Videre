package ir.r3r.river_player

import androidx.media3.common.C
import androidx.media3.common.Timeline
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.LoadControl
import androidx.media3.exoplayer.analytics.PlayerId
import androidx.media3.exoplayer.source.MediaSource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

@UnstableApi
class RewindResumeLoadControlTest {
    private val loadControl = RewindResumeLoadControl(
        CustomDefaultLoadControl(25_000, 6_553_600, 3_000, 6_000)
    ).apply { onPrepared(PlayerId.UNSET) }

    @Test
    fun media3CanInitializeTheStandardBackBufferHooks() {
        assertEquals(0L, loadControl.getBackBufferDurationUs(PlayerId.UNSET))
        assertFalse(loadControl.retainBackBufferFromKeyframe(PlayerId.UNSET))
    }

    @Test
    fun touchReleaseCanResumeOnceWithOneSecondOfPlaybackBuffered() {
        assertFalse(loadControl.shouldStartPlayback(buffer(1_000)))
        loadControl.setRewindResumePending(true)
        assertFalse(loadControl.shouldStartPlayback(buffer(999)))
        assertTrue(loadControl.shouldStartPlayback(buffer(1_000)))
        assertFalse(loadControl.shouldStartPlayback(buffer(1_000)))
        assertTrue(loadControl.shouldStartPlayback(buffer(3_000)))
    }

    @Test
    fun fastResumeAccountsForPlaybackSpeed() {
        loadControl.setRewindResumePending(true)
        assertFalse(loadControl.shouldStartPlayback(buffer(1_999, speed = 2f)))
        assertTrue(loadControl.shouldStartPlayback(buffer(2_000, speed = 2f)))
    }

    @Test
    fun pauseCancellationAndRealRebufferUseNormalThresholds() {
        loadControl.setRewindResumePending(true)
        assertFalse(loadControl.shouldStartPlayback(buffer(1_000, playing = false)))
        assertFalse(loadControl.shouldStartPlayback(buffer(1_000, rebuffering = true)))
        loadControl.cancelRewindResume()
        assertFalse(loadControl.shouldStartPlayback(buffer(1_000)))
        assertTrue(loadControl.shouldStartPlayback(buffer(6_000, rebuffering = true)))
    }

    private fun buffer(
        milliseconds: Long,
        speed: Float = 1f,
        playing: Boolean = true,
        rebuffering: Boolean = false
    ) = LoadControl.Parameters(
        PlayerId.UNSET,
        Timeline.EMPTY,
        MediaSource.MediaPeriodId("video"),
        0L,
        milliseconds * 1_000L,
        speed,
        playing,
        rebuffering,
        C.TIME_UNSET
    )
}
