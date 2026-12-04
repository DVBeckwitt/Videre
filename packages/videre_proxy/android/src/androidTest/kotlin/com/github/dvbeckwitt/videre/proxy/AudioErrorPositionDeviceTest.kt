package com.github.dvbeckwitt.videre.proxy

import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlaybackException
import androidx.media3.exoplayer.ExoPlayer
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.ryanheise.just_audio.AudioPlayer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.IOException
import java.nio.ByteBuffer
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

    private class Result : MethodChannel.Result {
        override fun success(result: Any?) {}
        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) =
            throw AssertionError("Unexpected method error $errorCode")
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
