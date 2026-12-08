package ir.r3r.river_player

import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Util
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.LoadControl
import androidx.media3.exoplayer.upstream.DefaultAllocator
import java.util.concurrent.atomic.AtomicBoolean

/** Lets a touch rewind start once the decoders are ready and one second is buffered. */
@UnstableApi
internal class RewindResumeLoadControl(config: CustomDefaultLoadControl) : DefaultLoadControl(
    DefaultAllocator(true, C.DEFAULT_BUFFER_SEGMENT_SIZE),
    config.minBufferMs,
    config.maxBufferMs,
    config.bufferForPlaybackMs,
    config.bufferForPlaybackAfterRebufferMs,
    DefaultLoadControl.DEFAULT_TARGET_BUFFER_BYTES,
    DefaultLoadControl.DEFAULT_PRIORITIZE_TIME_OVER_SIZE_THRESHOLDS,
    DefaultLoadControl.DEFAULT_BACK_BUFFER_DURATION_MS,
    DefaultLoadControl.DEFAULT_RETAIN_BACK_BUFFER_FROM_KEYFRAME
) {
    private val rewindResumePending = AtomicBoolean(false)

    fun setRewindResumePending(pending: Boolean) = rewindResumePending.set(pending)

    fun cancelRewindResume() = setRewindResumePending(false)

    override fun shouldStartPlayback(parameters: LoadControl.Parameters): Boolean {
        if (super.shouldStartPlayback(parameters)) {
            cancelRewindResume()
            return true
        }
        if (!rewindResumePending.get() || !parameters.playWhenReady || parameters.rebuffering) {
            return false
        }
        val playableUs = Util.getPlayoutDurationForMediaDuration(
            parameters.bufferedDurationUs,
            parameters.playbackSpeed
        )
        return playableUs >= 1_000_000L && rewindResumePending.compareAndSet(true, false)
    }
}
