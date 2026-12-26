package com.github.dvbeckwitt.videre.proxy

import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.datasource.ByteArrayDataSource
import androidx.media3.exoplayer.ExoPlaybackException
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.ExtractorsFactory
import androidx.media3.extractor.SeekMap
import androidx.media3.extractor.wav.WavExtractor
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.ryanheise.just_audio.AudioPlayer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class AudioErrorPositionDeviceTest {
    @Test(timeout = 20000)
    fun errorEventRetainsThePlayheadWherePlaybackFailed() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val events = PlaybackEvents()
        val failed = CountDownLatch(1)
        var atFailure = -1L
        lateinit var audio: AudioPlayer
        instrumentation.runOnMainSync {
            audio = object : AudioPlayer(instrumentation.targetContext, events, "test", null, emptyList(), null, false, false, null) {
                private var scheduled = false

                override fun onEvents(player: Player, changes: Player.Events) {
                    super.onEvents(player, changes)
                    if (player.isPlaying && !scheduled) {
                        scheduled = true
                        // Deliver the fault on Media3's playback thread after real output.
                        (player as ExoPlayer).createMessage { _, _ ->
                            throw ExoPlaybackException.createForSource(
                                IOException("fixture"), PlaybackException.ERROR_CODE_IO_UNSPECIFIED)
                        }.setPosition(3000L).send()
                    }
                    if (player.playbackState == Player.STATE_IDLE && player.playerError != null) {
                        atFailure = player.currentPosition
                        failed.countDown()
                    }
                }
            }
        }
        try {
            instrumentation.runOnMainSync {
                events.listen()
                val source = mapOf("id" to "pcm", "type" to "silence", "duration" to 15_000_000L)
                val queue = mapOf("children" to listOf(source), "shuffleOrder" to listOf(0))
                audio.onMethodCall(MethodCall("load", mapOf("audioSource" to queue)), Result())
                audio.play(Result())
            }
            assertTrue("Media3 reached the scheduled failure", failed.await(12, TimeUnit.SECONDS))
            assertTrue("Media3 played through the fixture", atFailure >= 2950)
            val event = checkNotNull(events.latest)
            assertEquals(ExoPlaybackException.TYPE_SOURCE, event["errorCode"])
            assertEquals(0, event["processingState"]) // idle
            val stoppedAt = (event["updatePosition"] as Long) / 1000
            assertEquals("Flutter error event position (ms)", atFailure, stoppedAt)
        } finally {
            instrumentation.runOnMainSync { audio.dispose() }
        }
    }

    @Test(timeout = 20000)
    fun seekToAnUnreadableItemReturnsTheMedia3Error() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val events = PlaybackEvents()
        val ready = CountDownLatch(1)
        val seek = CompletableFuture<Pair<String, Any?>>()
        lateinit var audio: AudioPlayer
        instrumentation.runOnMainSync {
            audio = AudioPlayer(instrumentation.targetContext, events, "test", null, emptyList(), null, false, true, null)
        }
        try {
            instrumentation.runOnMainSync {
                events.listen()
                val first = mapOf("id" to "pcm", "type" to "silence", "duration" to 180_000_000L)
                val missing = mapOf("id" to "missing", "type" to "progressive", "uri" to "file:///missing-seek-fixture.webm")
                val queue = mapOf("children" to listOf(first, missing), "shuffleOrder" to listOf(0, 1))
                audio.onMethodCall(MethodCall("load", mapOf("audioSource" to queue)), object : Result() {
                    override fun success(result: Any?) = ready.countDown()
                })
            }
            assertTrue("first item prepared", ready.await(5, TimeUnit.SECONDS))
            instrumentation.runOnMainSync {
                audio.seek(1000, 1, object : Result() {
                    override fun success(result: Any?) { seek.complete("success" to result) }
                    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                        seek.complete(errorCode to errorDetails)
                    }
                })
            }
            val (code, details) = seek.get(10, TimeUnit.SECONDS)
            assertEquals(ExoPlaybackException.TYPE_SOURCE.toString(), code)
            assertEquals(1, (details as Map<*, *>)["index"])
            assertEquals(false, details["backendRetryable"])
            assertEquals(ExoPlaybackException.TYPE_SOURCE, events.latest?.get("errorCode"))
        } finally {
            instrumentation.runOnMainSync { audio.dispose() }
        }
    }

    @Test(timeout = 20000)
    fun pausedAdjustedSeekReportsTheDecoderPosition() = checkPausedSeek(seekable = false)

    @Test(timeout = 20000)
    fun pausedSeekKeepsAnAcceptedPosition() = checkPausedSeek(seekable = true)

    private fun checkPausedSeek(seekable: Boolean) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val events = PlaybackEvents()
        val ready = CountDownLatch(1)
        val sought = CountDownLatch(1)
        val uri = "memory:///paused.wav"
        lateinit var audio: AudioPlayer
        instrumentation.runOnMainSync {
            audio = AudioPlayer(instrumentation.targetContext, events, "test", null, emptyList(), null, false, false, null)
        }
        try {
            instrumentation.runOnMainSync {
                events.listen()
                // Substitute only the input. Media3 drives the seek and all player callbacks.
                val field = AudioPlayer::class.java.getDeclaredField("mediaSources").apply { isAccessible = true }
                @Suppress("UNCHECKED_CAST")
                val sources = field.get(audio) as MutableMap<String, MediaSource>
                sources["fixture"] = silentWav(uri, seekable)
                val child = mapOf("id" to "fixture", "type" to "progressive", "uri" to uri)
                val queue = mapOf("children" to listOf(child), "shuffleOrder" to listOf(0))
                audio.onMethodCall(MethodCall("load", mapOf("audioSource" to queue)), object : Result() {
                    override fun success(result: Any?) = ready.countDown()
                })
            }
            assertTrue("PCM prepared", ready.await(7, TimeUnit.SECONDS))
            instrumentation.runOnMainSync {
                events.latest = null
                audio.seek(5000L, 0, object : Result() {
                    override fun success(result: Any?) = sought.countDown()
                })
            }
            assertTrue("Seek completed", sought.await(6, TimeUnit.SECONDS))
            lateinit var progress: Map<*, *>
            instrumentation.runOnMainSync {
                audio.onMethodCall(MethodCall("getPlaybackProgress", null), object : Result() {
                    override fun success(result: Any?) { progress = result as Map<*, *> }
                })
            }
            val event = checkNotNull(events.latest)
            val actual = progress["positionMillis"] as Long
            assertEquals(false, progress["playWhenReady"])
            assertEquals(false, progress["seekPending"])
            assertEquals(3, event["processingState"]) // ready
            assertEquals("Media3 position (ms)", if (seekable) 5000L else 0L, actual)
            assertEquals("Flutter paused position (us)", actual * 1000L, event["updatePosition"])
        } finally {
            instrumentation.runOnMainSync { audio.dispose() }
        }
    }

    // Twelve seconds of silent mono PCM. Only the seek map differs between the two cases.
    private fun silentWav(uri: String, seekable: Boolean): MediaSource {
        val length = 12 * 8000 * 2
        val bytes = ByteBuffer.allocate(44 + length).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray()).putInt(36 + length).put("WAVEfmt ".toByteArray())
            putInt(16).putShort(1).putShort(1).putInt(8000).putInt(16000)
            putShort(2).putShort(16).put("data".toByteArray()).putInt(length)
        }.array()
        return ProgressiveMediaSource.Factory({ ByteArrayDataSource(bytes) }, ExtractorsFactory {
            val wav = WavExtractor()
            arrayOf<Extractor>(object : Extractor by wav {
                override fun init(output: ExtractorOutput) {
                    wav.init(object : ExtractorOutput by output {
                        override fun seekMap(map: SeekMap) =
                            output.seekMap(if (seekable) map else SeekMap.Unseekable(map.durationUs))
                    })
                }
            })
        }).createMediaSource(MediaItem.fromUri(uri))
    }

    private open class Result : MethodChannel.Result {
        override fun success(result: Any?) {}
        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            throw AssertionError("Unexpected method error $errorCode")
        }
        override fun notImplemented() = throw AssertionError("Unimplemented audio method")
    }

    private class PlaybackEvents : BinaryMessenger {
        private val channel = "com.ryanheise.just_audio.events.test"
        private val codec = StandardMethodCodec.INSTANCE
        private var handler: BinaryMessenger.BinaryMessageHandler? = null
        var latest: Map<*, *>? = null

        fun listen() {
            val call = codec.encodeMethodCall(MethodCall("listen", null))
            call.flip()
            checkNotNull(handler).onMessage(call) {}
        }

        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            if (channel == this.channel) this.handler = handler
        }

        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            if (channel != this.channel || message == null) return
            val envelope = message.duplicate()
            envelope.flip()
            // The plugin emits a structured error followed by the playback state.
            if (envelope.get(0) == 0.toByte()) latest = codec.decodeEnvelope(envelope) as Map<*, *>
        }
    }
}
