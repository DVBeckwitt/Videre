package com.github.dvbeckwitt.videre.proxy

import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.ParsableByteArray
import androidx.media3.datasource.ByteArrayDataSource
import androidx.media3.exoplayer.DecoderCounters
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorInput
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.ExtractorsFactory
import androidx.media3.extractor.OpusUtil
import androidx.media3.extractor.PositionHolder
import androidx.media3.extractor.SeekMap
import androidx.media3.extractor.TrackOutput
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.filters.SdkSuppress
import androidx.test.platform.app.InstrumentationRegistry
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
@SdkSuppress(minSdkVersion = 36)
class AudioTimestampDeviceTest {
    @Test(timeout = 20000)
    fun malformedTimestampDoesNotReachPlatformOpusDecoder() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val terminal = CountDownLatch(1)
        var playbackError: PlaybackException? = null
        var initializedDecoderName: String? = null
        var counters: DecoderCounters? = null
        lateinit var player: ExoPlayer
        instrumentation.runOnMainSync {
            val context = instrumentation.targetContext
            player = ExoPlayer.Builder(context, AudioTimestampRenderersFactory(context)).build()
            player.addAnalyticsListener(object : AnalyticsListener {
                override fun onAudioDecoderInitialized(
                    eventTime: AnalyticsListener.EventTime,
                    decoderName: String,
                    initializedTimestampMs: Long,
                    initializationDurationMs: Long,
                ) {
                    initializedDecoderName = decoderName
                }
            })
            player.addListener(object : Player.Listener {
                override fun onPlaybackStateChanged(playbackState: Int) {
                    if (playbackState == Player.STATE_ENDED) terminal.countDown()
                }

                override fun onPlayerError(error: PlaybackException) {
                    playbackError = error
                    terminal.countDown()
                }
            })
        }
        try {
            instrumentation.runOnMainSync {
                val bytes = ByteArray((NORMAL_PACKET_COUNT + 1) * SILENCE_PACKET.size) {
                    SILENCE_PACKET[it % SILENCE_PACKET.size]
                }
                val source = ProgressiveMediaSource.Factory(
                    { ByteArrayDataSource(bytes) },
                    ExtractorsFactory { arrayOf(OpusFixtureExtractor()) },
                ).createMediaSource(MediaItem.fromUri("memory:///timestamp-fixture.opus"))
                player.setMediaSource(source)
                player.volume = 0f
                player.prepare()
                player.play()
            }
            assertTrue("Playback reached a terminal state", terminal.await(12, TimeUnit.SECONDS))
            assertNull("Playback error", playbackError)

            var positionMs = 0L
            var state = Player.STATE_IDLE
            instrumentation.runOnMainSync {
                positionMs = player.currentPosition
                state = player.playbackState
                counters = player.audioDecoderCounters?.also { it.ensureUpdated() }
            }
            assertTrue("Selected an Opus decoder ($initializedDecoderName)",
                initializedDecoderName?.contains("opus", ignoreCase = true) == true)
            assertEquals(Player.STATE_ENDED, state)
            assertTrue("Playback advanced to the end of the fixture", positionMs >= DURATION_US / 1000 - 20)
            val decoderCounters = checkNotNull(counters)
            // The malformed packet must actually reach the renderer and be rejected there.
            assertEquals(1, decoderCounters.skippedInputBufferCount)
            assertEquals(NORMAL_PACKET_COUNT, decoderCounters.queuedInputBufferCount)
            assertTrue("Decoder produced audio", decoderCounters.renderedOutputBufferCount > 0)
        } finally {
            // On affected Android builds, releasing a codec fed the malformed timestamp can abort.
            instrumentation.runOnMainSync { player.release() }
        }
        val releasedCounters = checkNotNull(counters)
        releasedCounters.ensureUpdated()
        assertTrue("Platform decoder was released", releasedCounters.decoderReleaseCount > 0)
    }

    private class OpusFixtureExtractor : Extractor {
        private lateinit var track: TrackOutput
        private var packetIndex = 0

        override fun sniff(input: ExtractorInput) = true

        override fun init(output: ExtractorOutput) {
            val opusHead = "OpusHead".toByteArray(Charsets.US_ASCII) + byteArrayOf(
                1, 1, // version, channel count
                0, 0, // pre-skip
                0x80.toByte(), 0xbb.toByte(), 0, 0, // input sample rate, 48 kHz
                0, 0, // output gain
                0, // channel mapping family
            )
            track = output.track(0, C.TRACK_TYPE_AUDIO)
            track.format(Format.Builder()
                .setSampleMimeType(MimeTypes.AUDIO_OPUS)
                .setSampleRate(48000)
                .setChannelCount(1)
                .setInitializationData(OpusUtil.buildInitializationData(opusHead))
                .build())
            output.endTracks()
            output.seekMap(SeekMap.Unseekable(DURATION_US))
        }

        override fun read(input: ExtractorInput, seekPosition: PositionHolder): Int {
            if (packetIndex > NORMAL_PACKET_COUNT) return Extractor.RESULT_END_OF_INPUT
            val packet = ByteArray(SILENCE_PACKET.size)
            input.readFully(packet, 0, packet.size)
            val timestampUs = when {
                packetIndex == MALFORMED_PACKET_INDEX -> C.TIME_UNSET + 10_000
                packetIndex > MALFORMED_PACKET_INDEX -> (packetIndex - 1) * PACKET_DURATION_US
                else -> packetIndex * PACKET_DURATION_US
            }
            track.sampleData(ParsableByteArray(packet), packet.size)
            track.sampleMetadata(timestampUs, C.BUFFER_FLAG_KEY_FRAME, packet.size, 0, null)
            packetIndex++
            return Extractor.RESULT_CONTINUE
        }

        override fun seek(position: Long, timeUs: Long) {
            packetIndex = (position / SILENCE_PACKET.size).toInt()
        }

        override fun release() {}
    }

    companion object {
        // One valid 20 ms Opus silence packet, reused for the whole fixture.
        private val SILENCE_PACKET = byteArrayOf(0xf8.toByte(), 0xff.toByte(), 0xfe.toByte())
        private const val PACKET_DURATION_US = 20_000L
        private const val NORMAL_PACKET_COUNT = 100
        private const val MALFORMED_PACKET_INDEX = 10
        private const val DURATION_US = NORMAL_PACKET_COUNT * PACKET_DURATION_US
    }
}
