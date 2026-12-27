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
    // Allow Media3 to reach its configured startup threshold and decode the
    // first frame before pausing loading. The speculative transport has its
    // own hard byte, exchange and time limits.
    private val pausedPreviewBufferUs = maxOf(
        2_750_000L,
        config.bufferForPlaybackMs * 1_000L + 750_000L,
    ).coerceAtMost(config.maxBufferMs * 1_000L)
    private val pausedBufferUs = maxOf(
        config.bufferForPlaybackMs,
        config.bufferForPlaybackAfterRebufferMs
    ) * 1_000L
    @Volatile private var pausedPreview = false
    @Volatile private var pausedFrameReady = false

    fun beginPausedPreview() {
        pausedFrameReady = false
        pausedPreview = true
    }

    fun finishPausedPreview() {
        pausedPreview = false
    }

    fun holdPausedPreview() {
        pausedFrameReady = true
    }

    override fun shouldContinueLoading(parameters: LoadControl.Parameters): Boolean {
        if (pausedPreview) return !pausedFrameReady && parameters.bufferedDurationUs < pausedPreviewBufferUs
        if (!parameters.playWhenReady && pausedBufferUs > 0 && parameters.playoutUs >= pausedBufferUs) {
            return false
        }
        return super.shouldContinueLoading(parameters)
    }

    private val LoadControl.Parameters.playoutUs: Long
        get() = Util.getPlayoutDurationForMediaDuration(bufferedDurationUs, playbackSpeed)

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
        return parameters.playoutUs >= 1_000_000L && rewindResumePending.compareAndSet(true, false)
    }
}
