package ir.r3r.river_player

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import android.os.Process
import android.os.SystemClock
import android.util.Log
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.AudioAttributes as Media3AudioAttributes
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.ForwardingAudioSink
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.ShortBuffer
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.roundToLong

/**
 * Records a bounded history of decoded movie audio before the forward player's
 * rate and volume changes. Rewind uses a separate output so it never feeds
 * reversed PCM into the forward player or changes its clock.
 */
@UnstableApi
internal class VideoRewindAudio(captureEnabled: Boolean = true) {
    private val lock = Any()
    private var history: RewindPcmHistory? = null
    private val backfilled = ArrayDeque<RewindPcmHistory>()
    private var captureEpoch = 0
    private var currentSession: Session? = null
    private var volume = 1f
    private var attributes = Media3AudioAttributes.DEFAULT

    @Volatile
    var captureEnabled = captureEnabled
        set(value) {
            field = value
            if (!value) clear()
        }

    fun wrapAudioSink(sink: AudioSink): AudioSink = object : ForwardingAudioSink(sink) {
        private var sampleRate = 0
        private var channels = 0
        private var streamOffsetUs = C.TIME_UNSET
        private var pendingBuffer: ByteBuffer? = null

        override fun configure(format: Format, bufferSize: Int, outputChannels: IntArray?) {
            super.configure(format, bufferSize, outputChannels)
            if (format.pcmEncoding != C.ENCODING_PCM_16BIT ||
                format.channelCount !in 1..2 || format.sampleRate !in 8000..192000
            ) {
                sampleRate = 0
                channels = 0
                clear()
                return
            }
            if (sampleRate != format.sampleRate || channels != format.channelCount) {
                clear()
                sampleRate = format.sampleRate
                channels = format.channelCount
            }
        }

        override fun setOutputStreamOffsetUs(offsetUs: Long) {
            super.setOutputStreamOffsetUs(offsetUs)
            if (streamOffsetUs != offsetUs) {
                clear()
                streamOffsetUs = offsetUs
            }
        }

        override fun setAudioAttributes(audioAttributes: Media3AudioAttributes) {
            super.setAudioAttributes(audioAttributes)
            synchronized(lock) { attributes = audioAttributes }
        }

        override fun handleBuffer(
            buffer: ByteBuffer,
            presentationTimeUs: Long,
            encodedAccessUnitCount: Int
        ): Boolean {
            if (buffer !== pendingBuffer && captureEnabled && sampleRate != 0 &&
                streamOffsetUs != C.TIME_UNSET && presentationTimeUs != C.TIME_UNSET
            ) {
                pendingBuffer = buffer
                val samples = readPcm(buffer)
                val positionUs = presentationTimeUs - streamOffsetUs
                append(samples, positionUs, sampleRate, channels)
            }
            return super.handleBuffer(buffer, presentationTimeUs, encodedAccessUnitCount).also {
                if (it) pendingBuffer = null
            }
        }

        override fun flush() {
            super.flush()
            pendingBuffer = null
            // A same-source seek can return to audio already in the ring.
            // Keep it until the next decoded batch establishes the position.
        }

        override fun reset() {
            super.reset()
            pendingBuffer = null
            clear()
        }

        override fun release() {
            super.release()
            pendingBuffer = null
            clear()
        }
    }

    private fun append(buffer: ShortBuffer, positionUs: Long, sampleRate: Int, channels: Int) {
        synchronized(lock) {
            if (!captureEnabled || buffer.remaining() < channels) return
            val pcm = history ?: RewindPcmHistory(
                sampleRate,
                channels,
                (MAX_HISTORY_BYTES / (channels * Short.SIZE_BYTES))
                    .coerceAtMost(sampleRate * MAX_HISTORY_SECONDS)
            ).also { history = it }
            pcm.append(positionUs, buffer)
        }
    }

    fun beginBackfill(startUs: Long, endUs: Long): Backfill = synchronized(lock) {
        Backfill(startUs, endUs, captureEpoch)
    }

    /** Collects a predecessor independently of the currently audible window. */
    inner class Backfill(
        private val startUs: Long,
        private val endUs: Long,
        private val epoch: Int
    ) {
        private var window: RewindPcmHistory? = null
        private var closed = false

        fun handleBuffer(buffer: ByteBuffer, mediaPtsUs: Long, format: Format) =
            synchronized(lock) {
                val rate = format.sampleRate
                val channels = format.channelCount
                if (closed || epoch != captureEpoch || !captureEnabled ||
                    format.pcmEncoding != C.ENCODING_PCM_16BIT || channels !in 1..2 ||
                    rate !in 8000..192000 || mediaPtsUs >= endUs
                ) return@synchronized
                val samples = readPcm(buffer)
                val frames = samples.remaining() / channels
                val startFrame = ceil((startUs - mediaPtsUs) * (rate / 1_000_000.0))
                    .toInt().coerceIn(0, frames)
                val endFrame = ceil((endUs - mediaPtsUs) * (rate / 1_000_000.0))
                    .toInt().coerceIn(startFrame, frames)
                if (startFrame == endFrame) return@synchronized
                samples.position(startFrame * channels)
                samples.limit(endFrame * channels)
                val pcm = window?.takeIf { it.sampleRate == rate && it.channels == channels }
                    ?: RewindPcmHistory(
                        rate,
                        channels,
                        ceil((endUs - startUs) * (rate / 1_000_000.0)).toInt()
                            .coerceIn(1, MAX_HISTORY_BYTES / (channels * Short.SIZE_BYTES))
                    ).also { window = it }
                pcm.append(mediaPtsUs + (startFrame * 1_000_000L / rate), samples)
            }

        fun commit() = synchronized(lock) {
            val pcm = window
            if (!closed && captureEpoch == epoch && pcm != null) {
                backfilled.addFirst(pcm)
                if (backfilled.size > MAX_BACKFILL_WINDOWS) backfilled.removeLast()
            }
            close()
        }

        fun close() = synchronized(lock) {
            closed = true
            window = null
        }
    }

    private fun readPcm(buffer: ByteBuffer): ShortBuffer =
        buffer.asReadOnlyBuffer().order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()

    private fun findHistory(
        positionUs: Long,
        current: RewindPcmHistory? = null
    ): RewindPcmHistory? {
        fun covers(pcm: RewindPcmHistory): Boolean {
            if (pcm === current || (current != null &&
                    (pcm.sampleRate != current.sampleRate || pcm.channels != current.channels))
            ) return false
            return pcm.cursorAt(positionUs) != null
        }
        return history?.takeIf(::covers) ?: backfilled.firstOrNull(::covers)
    }

    /** The supplied position reads the reverse clock and must be safe on a worker thread. */
    fun start(positionUs: () -> Long, rate: Double, volume: Float): Boolean {
        val startUs = positionUs()
        synchronized(lock) {
            stopLocked()
            if (Build.VERSION.SDK_INT < 24 || !rate.isFinite() || rate !in 1.0..4.0) return false
            val pcm = findHistory(startUs) ?: return false
            this.volume = volume.coerceIn(0f, 1f)
            val session = Session(pcm, positionUs, rate, attributes)
            currentSession = session
            session.thread.start()
            return true
        }
    }

    fun setVolume(volume: Float) = synchronized(lock) {
        this.volume = volume.coerceIn(0f, 1f)
        currentSession?.track?.setVolume(this.volume)
    }

    fun stop() = synchronized(lock) { stopLocked() }

    fun clear() = synchronized(lock) {
        stopLocked()
        history = null
        backfilled.clear()
        captureEpoch++
    }

    private fun stopLocked() {
        val session = currentSession ?: return
        currentSession = null
        // Pause and flush synchronously so an outgoing gesture cannot leak
        // queued reverse audio after forward playback resumes.
        session.track?.let { track ->
            runCatching {
                track.pause()
                track.flush()
            }.onFailure { Log.w(TAG, "Could not flush reversed audio output", it) }
        }
        session.thread.interrupt()
    }

    private inner class Session(
        private var pcm: RewindPcmHistory,
        private val positionUs: () -> Long,
        private val rate: Double,
        private val attributes: Media3AudioAttributes
    ) {
        val thread = Thread(::play, "Videre-rewind-audio")
        var track: AudioTrack? = null

        private fun play() {
            var output: AudioTrack? = null
            try {
                Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
                val opened = createTrack() ?: return
                output = opened
                val cursor = synchronized(lock) {
                    if (currentSession !== this) return
                    track = opened
                    val mediaPositionUs = positionUs()
                    val candidate = findHistory(mediaPositionUs)
                    if (candidate != null && pcm.sampleRate == candidate.sampleRate &&
                        pcm.channels == candidate.channels
                    ) pcm = candidate
                    pcm.cursorAt(mediaPositionUs) ?: return
                }
                var nextCursor = cursor
                val samples = ShortArray((pcm.sampleRate / 100) * pcm.channels)
                var writtenFrames = 0L
                var playing = false
                while (!Thread.currentThread().isInterrupted) {
                    val count = synchronized(lock) {
                        if (currentSession !== this) return
                        val count = pcm.readBackwards(nextCursor, rate, samples)
                        if (count != 0) count else {
                            val mediaPositionUs = pcm.positionOf(nextCursor)
                            val previous = findHistory(mediaPositionUs, pcm)
                            val previousCursor = previous?.cursorAt(mediaPositionUs)
                            if (previous == null || previousCursor == null) 0 else {
                                pcm = previous
                                nextCursor = previousCursor
                                pcm.readBackwards(nextCursor, rate, samples)
                            }
                        }
                    }
                    // Let the final queued samples drain while the hold is active.
                    if (count == 0) {
                        val deadline = SystemClock.elapsedRealtime() + 250
                        while (opened.playbackHeadPosition.toLong() < writtenFrames &&
                            SystemClock.elapsedRealtime() < deadline
                        ) {
                            Thread.sleep(5)
                        }
                        break
                    }
                    var writtenSamples = 0
                    while (writtenSamples < count && !Thread.currentThread().isInterrupted) {
                        val result = synchronized(lock) {
                            if (currentSession !== this) return
                            val result = opened.write(
                                samples,
                                writtenSamples,
                                count - writtenSamples,
                                AudioTrack.WRITE_NON_BLOCKING
                            )
                            if (!playing && result > 0) {
                                opened.setVolume(volume)
                                opened.play()
                                playing = true
                            }
                            result
                        }
                        if (result < 0) return
                        if (result == 0) Thread.sleep(4)
                        writtenSamples += result
                    }
                    writtenFrames += writtenSamples / pcm.channels
                }
            } catch (_: InterruptedException) {
                // Release immediately when the gesture ends.
            } catch (error: RuntimeException) {
                Log.w(TAG, "Could not play reversed video audio", error)
            } finally {
                synchronized(lock) {
                    if (currentSession === this) currentSession = null
                    track = null
                }
                output?.release()
            }
        }

        private fun createTrack(): AudioTrack? {
            val channelMask = if (pcm.channels == 1) AudioFormat.CHANNEL_OUT_MONO
                else AudioFormat.CHANNEL_OUT_STEREO
            val minBytes = AudioTrack.getMinBufferSize(
                pcm.sampleRate,
                channelMask,
                AudioFormat.ENCODING_PCM_16BIT
            )
            if (minBytes <= 0) return null
            val androidAttributes = AudioAttributes.Builder()
                .setUsage(attributes.usage)
                .setContentType(attributes.contentType)
                .setFlags(attributes.flags)
                .build()
            return AudioTrack.Builder()
                .setAudioAttributes(androidAttributes)
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(pcm.sampleRate)
                        .setChannelMask(channelMask)
                        .build()
                )
                .setBufferSizeInBytes(minBytes)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .setPerformanceModeIfSupported()
                .build()
        }

        private fun AudioTrack.Builder.setPerformanceModeIfSupported(): AudioTrack.Builder {
            if (Build.VERSION.SDK_INT >= 26) {
                setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
            }
            return this
        }
    }

    companion object {
        private const val TAG = "VideoRewindAudio"
        private const val MAX_HISTORY_SECONDS = 30
        private const val MAX_HISTORY_BYTES = 6 * 1024 * 1024
        private const val MAX_BACKFILL_WINDOWS = 3
    }
}

/**
 * A sample frame is the audio for all channels at one media timestamp.
 * Callers serialize access to the buffer and its cursors.
 */
internal class RewindPcmHistory(
    val sampleRate: Int,
    val channels: Int,
    private val capacity: Int
) {
    private val samples = ShortArray(capacity * channels)
    private var originUs = 0L
    private var oldest = 0L
    private var end = 0L
    private var epoch = 0

    internal class Cursor(var frame: Double, val epoch: Int)

    fun append(positionUs: Long, input: ShortBuffer) {
        val count = input.remaining() / channels
        if (count == 0) return
        var frame = toFrame(positionUs)
        when {
            end == oldest || frame < oldest || frame > end + 2 -> {
                originUs = positionUs
                frame = 0
                oldest = 0
                end = 0
                epoch++
            }
            frame >= end - 2 -> {
                // Timestamp rounding can differ by a sample or two.
                frame = end
            }
            // A backward seek within the ring preserves preceding frames and
            // replaces any overlapping forward frames with the new decode.
            else -> epoch++
        }
        end = frame + count
        oldest = maxOf(oldest, end - capacity)
        input.position(input.position() + ((oldest - frame).coerceAtLeast(0) * channels).toInt())
        frame = maxOf(frame, oldest)
        while (frame < end) {
            val index = (frame % capacity).toInt() * channels
            val frames = minOf(end - frame, capacity - frame % capacity).toInt()
            input.get(samples, index, frames * channels)
            frame += frames
        }
    }

    /** Select the frame immediately before the playhead. */
    fun cursorAt(positionUs: Long): Cursor? {
        val frame = toFrame(positionUs)
        if (frame <= oldest || frame > end) return null
        return Cursor((frame - 1).toDouble(), epoch)
    }

    fun positionOf(cursor: Cursor): Long =
        originUs + ((cursor.frame + 1) * (1_000_000.0 / sampleRate)).roundToLong()

    fun readBackwards(cursor: Cursor, rate: Double, output: ShortArray): Int {
        if (cursor.epoch != epoch) return 0
        val outputFrames = output.size / channels
        var produced = 0
        while (produced < outputFrames && cursor.frame >= oldest && cursor.frame < end) {
            val last = floor(cursor.frame).toLong()
            val first = maxOf(oldest, floor(cursor.frame - rate).toLong() + 1)
            // Average each source interval when reducing the sample count at
            // higher speeds, keeping channels paired as time runs backward.
            for (channel in 0 until channels) {
                var sum = 0
                for (frame in first..last) {
                    sum += samples[(frame % capacity).toInt() * channels + channel]
                }
                output[produced * channels + channel] = (sum / (last - first + 1)).toShort()
            }
            produced++
            cursor.frame -= rate
        }
        return produced * channels
    }

    private fun toFrame(positionUs: Long): Long =
        ((positionUs - originUs) * (sampleRate / 1_000_000.0)).roundToLong()
}
