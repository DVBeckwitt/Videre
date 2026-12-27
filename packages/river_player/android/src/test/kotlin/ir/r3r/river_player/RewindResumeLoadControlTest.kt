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
        CustomDefaultLoadControl(25_000, 50_000, 3_000, 6_000)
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

    @Test
    fun normalPlaybackStopsAtTheConfiguredMaximum() {
        assertTrue(loadControl.shouldContinueLoading(buffer(0)))
        assertTrue(loadControl.shouldContinueLoading(buffer(49_999)))
        assertFalse(loadControl.shouldContinueLoading(buffer(50_000)))
    }

    @Test
    fun normalPauseStopsAtTheRebufferTargetAndResumeKeepsLoading() {
        assertTrue(loadControl.shouldContinueLoading(buffer(5_999, playing = false)))
        assertFalse(loadControl.shouldContinueLoading(buffer(6_000, playing = false)))
        assertTrue(loadControl.shouldContinueLoading(buffer(6_000)))
        assertTrue(loadControl.shouldContinueLoading(buffer(11_999, speed = 2f, playing = false)))
        assertFalse(loadControl.shouldContinueLoading(buffer(12_000, speed = 2f, playing = false)))
    }

    @Test
    fun normalPauseCanReachStartupEvenWhenTheRebufferTargetIsLower() {
        val custom = RewindResumeLoadControl(
            CustomDefaultLoadControl(7_000, 12_000, 5_000, 2_000)
        ).apply { onPrepared(PlayerId.UNSET) }
        assertTrue(custom.shouldContinueLoading(buffer(4_999, playing = false)))
        assertFalse(custom.shouldContinueLoading(buffer(5_000, playing = false)))
    }

    @Test
    fun zeroStartupThresholdsStillAllowAnInitialPausedFrame() {
        val custom = RewindResumeLoadControl(
            CustomDefaultLoadControl(3_000, 8_000, 0, 0)
        ).apply { onPrepared(PlayerId.UNSET) }
        assertTrue(custom.shouldContinueLoading(buffer(0, playing = false)))
    }

    @Test
    fun pausedPreviewCanReachTheConfiguredStartupThresholdWithHeadroom() {
        loadControl.beginPausedPreview()
        val approachingStartup = buffer(2_999, playing = false)
        val enoughForStartup = buffer(3_000, playing = false)
        assertTrue(loadControl.shouldContinueLoading(approachingStartup))
        assertFalse(loadControl.shouldStartPlayback(approachingStartup))
        assertTrue(loadControl.shouldContinueLoading(enoughForStartup))
        assertTrue(loadControl.shouldStartPlayback(enoughForStartup))
        assertTrue(loadControl.shouldContinueLoading(buffer(3_749, playing = false)))
        assertFalse(loadControl.shouldContinueLoading(buffer(3_750, playing = false)))
    }

    @Test
    fun pausedPreviewHonorsOtherConfiguredStartupAndMaximumBuffers() {
        val custom = RewindResumeLoadControl(
            CustomDefaultLoadControl(5_000, 5_250, 5_000, 5_000)
        ).apply { onPrepared(PlayerId.UNSET) }
        custom.beginPausedPreview()
        assertTrue(custom.shouldContinueLoading(buffer(5_000, playing = false)))
        assertTrue(custom.shouldStartPlayback(buffer(5_000, playing = false)))
        assertTrue(custom.shouldContinueLoading(buffer(5_249, playing = false)))
        assertFalse(custom.shouldContinueLoading(buffer(5_250, playing = false)))
    }

    @Test
    fun pausedPreviewStopsLoadingOnReadinessOrExpiryAndRestoresNormalBufferingOnAdoption() {
        loadControl.beginPausedPreview()
        // Both first-frame readiness and expiry hold the speculative load.
        loadControl.holdPausedPreview()
        assertFalse(loadControl.shouldContinueLoading(buffer(0, playing = false)))
        loadControl.finishPausedPreview()
        assertTrue(loadControl.shouldContinueLoading(buffer(3_750, playing = false)))

        loadControl.beginPausedPreview()
        assertTrue(loadControl.shouldContinueLoading(buffer(0, playing = false)))
        loadControl.holdPausedPreview()
        assertFalse(loadControl.shouldContinueLoading(buffer(300, playing = false)))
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
