package ir.r3r.river_player

import android.media.AudioTimestamp
import android.media.AudioTrack
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.media3.common.AudioAttributes
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Util
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink

@UnstableApi
internal class WatchAudioTrackProvider(
    private val isWatchVod: () -> Boolean
) : DefaultAudioSink.AudioTrackProvider {
    override fun getAudioTrack(
        config: AudioSink.AudioTrackConfig, attributes: AudioAttributes, sessionId: Int
    ): AudioTrack {
        if (Build.VERSION.SDK_INT < 24 || config.tunneling || config.offload ||
            !Util.isEncodingLinearPcm(config.encoding) || !isWatchVod()
        ) {
            return DefaultAudioSink.AudioTrackProvider.DEFAULT.getAudioTrack(config, attributes, sessionId)
        }
        return WatchPcmTrack(config, attributes, sessionId, isWatchVod)
    }
}

@RequiresApi(24)
@UnstableApi
private class WatchPcmTrack(
    config: AudioSink.AudioTrackConfig, attributes: AudioAttributes, sessionId: Int,
    private val isWatchVod: () -> Boolean
) : AudioTrack(
    attributes.getAudioAttributesV21().audioAttributes,
    Util.getAudioFormat(config.sampleRate, config.channelConfig, config.encoding),
    config.bufferSize, MODE_STREAM, sessionId
) {
    private val validation = WatchTimestampValidation(config.sampleRate)

    override fun getTimestamp(timestamp: AudioTimestamp): Boolean {
        if (!isWatchVod()) {
            validation.reset()
            return super.getTimestamp(timestamp)
        }
        if (!super.getTimestamp(timestamp) || playState != PLAYSTATE_PLAYING) {
            validation.unavailable()
            return false
        }
        // False asks Media3 to use its native playback-head fallback, including latency and speed handling.
        return validation.accepts(timestamp.framePosition, timestamp.nanoTime, playbackParams.speed,
            routedDevice?.id ?: 0, underrunCount, System.nanoTime())
    }

    override fun play() {
        if (playState != PLAYSTATE_PLAYING) validation.reset()
        super.play()
    }

    override fun pause() {
        super.pause()
        validation.reset()
    }

    override fun stop() {
        super.stop()
        validation.reset()
    }

    override fun flush() {
        super.flush()
        validation.reset()
    }
}
