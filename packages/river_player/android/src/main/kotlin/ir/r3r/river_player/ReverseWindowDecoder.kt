package ir.r3r.river_player

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.view.Surface
import androidx.annotation.MainThread
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.util.Util
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.MediaClock
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.audio.AudioOffloadSupport
import androidx.media3.exoplayer.audio.AudioRendererEventListener
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.audio.ForwardingAudioSink
import androidx.media3.exoplayer.audio.MediaCodecAudioRenderer
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.source.ClippingMediaSource
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.video.MediaCodecVideoRenderer
import androidx.media3.exoplayer.video.VideoRendererEventListener
import java.nio.ByteBuffer

/**
 * Decodes a short preceding range into the rewind buffers while the Watch decoder stays paused.
 * The source factory retains the active player's media admissions and any inline manifest.
 */
internal class ReverseWindowDecoder(
    context: Context,
    private val createMediaSource: () -> MediaSource,
) {
    private val context = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val workerHandler = lazy {
        Handler(HandlerThread("Videre reverse decode").apply { start() }.looper)
    }
    private val worker by workerHandler

    @Volatile private var generation = 0L
    private var closed = false
    private var released = false
    private val closeCallbacks = ArrayList<() -> Unit>()

    // Owned by the worker looper, along with the auxiliary ExoPlayer.
    private var active: Request? = null

    private class Request(
        val generation: Long,
        val callback: (Boolean) -> Unit,
    ) {
        var player: ExoPlayer? = null
        var video: WindowVideoRenderer? = null
        var timeout: Runnable? = null
    }

    @MainThread
    fun request(
        startMs: Long,
        endMs: Long,
        parameters: DefaultTrackSelector.Parameters,
        surface: Surface,
        tryQueueFrame: (positionUs: Long) -> Boolean,
        audio: VideoRewindAudio.Backfill?,
        periodPositionInWindowUs: Long = 0L,
        onComplete: (Boolean) -> Unit,
    ) {
        if (closed) return
        val request = Request(++generation, onComplete)
        worker.post {
            if (request.generation != generation) return@post
            releaseActive()
            active = request
            if (startMs < 0 || endMs <= startMs || endMs - startMs > MAX_WINDOW_MS) {
                finish(request, false)
                return@post
            }
            val startUs = Util.msToUs(startMs)
            val endUs = Util.msToUs(endMs)
            val renderers = WindowRenderers(
                context, startUs, endUs, periodPositionInWindowUs, tryQueueFrame, audio,
                onVideo = { request.video = it },
            ).forceDisableMediaCodecAsynchronousQueueing()
            try {
                val selector = DefaultTrackSelector(context)
                val builder = parameters.buildUpon()
                    .setTunnelingEnabled(false)
                    .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
                    .setTrackTypeDisabled(C.TRACK_TYPE_METADATA, true)
                if (audio == null) builder.setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, true)
                selector.parameters = builder.build()

                val source = ClippingMediaSource(createMediaSource(), startUs, endUs)
                val player = ExoPlayer.Builder(context, renderers)
                    .setLooper(worker.looper)
                    .setTrackSelector(selector)
                    .setLoadControl(
                        DefaultLoadControl.Builder()
                            .setBufferDurationsMs(500, 2_000, 0, 0)
                            .build()
                    )
                    .build()
                request.player = player
                player.addListener(object : Player.Listener {
                    override fun onPlaybackStateChanged(playbackState: Int) {
                        if (playbackState == Player.STATE_ENDED) {
                            finish(request, request.video?.producedFrame == true)
                        }
                    }

                    override fun onPlayerError(error: PlaybackException) {
                        Log.w(TAG, "Reverse decode failed (${error.errorCodeName}, ${error.cause?.javaClass?.simpleName})")
                        finish(request, false)
                    }
                })
                request.timeout = Runnable {
                    Log.d(TAG, "Reverse decode window timed out")
                    finish(request, false)
                }.also { worker.postDelayed(it, DECODE_TIMEOUT_MS) }
                player.setVideoSurface(surface)
                player.playbackParameters = PlaybackParameters(4f)
                player.setMediaSource(source, 0L)
                player.prepare()
                player.playWhenReady = true
            } catch (error: Exception) {
                // Source exceptions may contain signed media addresses.
                Log.w(TAG, "Could not prepare reverse decode (${error.javaClass.simpleName})")
                finish(request, false)
            }
        }
    }

    @MainThread
    fun cancel(onReleased: (() -> Unit)? = null) {
        if (closed) {
            close(onReleased)
            return
        }
        ++generation
        if (!workerHandler.isInitialized()) {
            onReleased?.invoke()
            return
        }
        worker.post {
            releaseActive()
            if (onReleased != null) main.post(onReleased)
        }
    }

    @MainThread
    fun close(onReleased: (() -> Unit)? = null) {
        if (released) {
            onReleased?.invoke()
            return
        }
        if (onReleased != null) closeCallbacks.add(onReleased)
        if (closed) return
        closed = true
        ++generation
        if (!workerHandler.isInitialized()) {
            notifyReleased()
            return
        }
        worker.post {
            releaseActive()
            worker.looper.quitSafely()
            main.post(::notifyReleased)
        }
    }

    private fun notifyReleased() {
        released = true
        closeCallbacks.forEach { it() }
        closeCallbacks.clear()
    }

    private fun finish(request: Request, success: Boolean) {
        if (active !== request) return
        releaseActive()
        main.post {
            if (request.generation == generation) request.callback(success)
        }
    }

    private fun releaseActive() {
        val request = active ?: return
        active = null
        request.timeout?.let(worker::removeCallbacks)
        request.player?.release()
    }

    private companion object {
        const val TAG = "VidereReverseDecode"
        const val MAX_WINDOW_MS = 8_500L
        const val DECODE_TIMEOUT_MS = 8_000L
    }
}

private class WindowRenderers(
    context: Context,
    private val startUs: Long,
    private val endUs: Long,
    private val periodPositionInWindowUs: Long,
    private val tryQueueFrame: (Long) -> Boolean,
    private val audio: VideoRewindAudio.Backfill?,
    private val onVideo: (WindowVideoRenderer) -> Unit,
) : DefaultRenderersFactory(context) {
    override fun buildVideoRenderers(
        context: Context,
        extensionRendererMode: Int,
        mediaCodecSelector: MediaCodecSelector,
        enableDecoderFallback: Boolean,
        eventHandler: Handler,
        eventListener: VideoRendererEventListener,
        allowedVideoJoiningTimeMs: Long,
        out: ArrayList<Renderer>,
    ) {
        val renderer = WindowVideoRenderer(
            context, getCodecAdapterFactory(), mediaCodecSelector, eventHandler, eventListener,
            startUs, endUs, periodPositionInWindowUs, tryQueueFrame,
        )
        out.add(renderer)
        onVideo(renderer)
    }

    override fun buildAudioSink(
        context: Context,
        enableFloatOutput: Boolean,
        enableAudioTrackPlaybackParams: Boolean,
    ): AudioSink? {
        val capture = audio ?: return null
        return CaptureAudioSink(context, periodPositionInWindowUs, capture)
    }

    override fun buildAudioRenderers(
        context: Context,
        extensionRendererMode: Int,
        mediaCodecSelector: MediaCodecSelector,
        enableDecoderFallback: Boolean,
        audioSink: AudioSink,
        eventHandler: Handler,
        eventListener: AudioRendererEventListener,
        out: ArrayList<Renderer>,
    ) {
        out.add(object : MediaCodecAudioRenderer(
            context, getCodecAdapterFactory(), mediaCodecSelector, /* enableDecoderFallback= */ true,
            eventHandler, eventListener, audioSink,
        ) {
            // This audio sink acknowledges decoded buffers without playing them.
            override fun getMediaClock(): MediaClock? = null
        })
    }
}

private class WindowVideoRenderer(
    context: Context,
    codecAdapterFactory: MediaCodecAdapter.Factory,
    selector: MediaCodecSelector,
    eventHandler: Handler,
    eventListener: VideoRendererEventListener,
    private val startUs: Long,
    private val endUs: Long,
    private val periodPositionInWindowUs: Long,
    private val tryQueueFrame: (Long) -> Boolean,
) : MediaCodecVideoRenderer(
    context, codecAdapterFactory, selector, /* allowedJoiningTimeMs= */ 0L,
    /* enableDecoderFallback= */ true, eventHandler, eventListener,
    /* maxDroppedFramesToNotify= */ 0,
) {
    @Volatile var producedFrame = false
        private set

    override fun processOutputBuffer(
        positionUs: Long,
        elapsedRealtimeUs: Long,
        codec: MediaCodecAdapter?,
        buffer: ByteBuffer?,
        bufferIndex: Int,
        bufferFlags: Int,
        sampleCount: Int,
        bufferPresentationTimeUs: Long,
        isDecodeOnlyBuffer: Boolean,
        isLastBuffer: Boolean,
        format: Format,
    ): Boolean {
        val videoCodec = checkNotNull(codec)
        // Clipping preserves sample timestamps in the original period.
        val periodPositionUs = bufferPresentationTimeUs - outputStreamOffsetUs
        val mediaPositionUs = periodPositionUs + periodPositionInWindowUs
        if (isDecodeOnlyBuffer || mediaPositionUs < startUs || mediaPositionUs >= endUs) {
            skipOutputBuffer(videoCodec, bufferIndex, periodPositionUs)
            return true
        }
        // A SurfaceTexture can coalesce consecutive queued frames. Wait for the GL
        // frame sink to finish copying this one before releasing another.
        if (!tryQueueFrame(mediaPositionUs)) return false
        if (Util.SDK_INT >= 21) {
            renderOutputBufferV21(videoCodec, bufferIndex, periodPositionUs, System.nanoTime())
        } else {
            renderOutputBuffer(videoCodec, bufferIndex, periodPositionUs)
        }
        producedFrame = true
        return true
    }
}

private class CaptureAudioSink(
    context: Context,
    private val periodPositionInWindowUs: Long,
    private val capture: VideoRewindAudio.Backfill,
) : ForwardingAudioSink(DefaultAudioSink.Builder(context).build()) {
    private var format: Format? = null
    private var streamOffsetUs = C.TIME_UNSET

    override fun supportsFormat(format: Format): Boolean = format.sampleMimeType == MimeTypes.AUDIO_RAW

    override fun getFormatSupport(format: Format): Int =
        if (supportsFormat(format)) AudioSink.SINK_FORMAT_SUPPORTED_DIRECTLY else AudioSink.SINK_FORMAT_UNSUPPORTED

    override fun getFormatOffloadSupport(format: Format): AudioOffloadSupport =
        AudioOffloadSupport.DEFAULT_UNSUPPORTED

    override fun setOutputStreamOffsetUs(outputStreamOffsetUs: Long) {
        streamOffsetUs = outputStreamOffsetUs
    }

    override fun configure(inputFormat: Format, specifiedBufferSize: Int, outputChannels: IntArray?) {
        format = inputFormat
    }

    override fun handleBuffer(buffer: ByteBuffer, presentationTimeUs: Long, encodedAccessUnitCount: Int): Boolean {
        if (presentationTimeUs != C.TIME_UNSET && streamOffsetUs != C.TIME_UNSET) {
            format?.let {
                capture.handleBuffer(buffer, presentationTimeUs - streamOffsetUs + periodPositionInWindowUs, it)
            }
        }
        buffer.position(buffer.limit())
        return true
    }

    override fun hasPendingData(): Boolean = false

    override fun isEnded(): Boolean = true

    override fun playToEndOfStream() = Unit
}
