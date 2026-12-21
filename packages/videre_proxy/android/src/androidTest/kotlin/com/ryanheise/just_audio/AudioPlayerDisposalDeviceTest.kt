package com.ryanheise.just_audio

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.FlutterException
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import java.util.concurrent.FutureTask
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class AudioPlayerDisposalDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val messenger = RecordingMessenger()
    private val plugin = MainMethodCallHandler(instrumentation.targetContext, messenger)

    @Test(timeout = 30000)
    fun releasingOneHundredPlayersRestoresHandlerCountAndRejectsLateCalls(): Unit = onMain {
        val baseline = messenger.handlers.keys.toSet()
        init("retained")
        command("retained", "pause").assertSuccess()
        val retained = messenger.handlers.toMap()
        try {
            repeat(100) { cycle ->
                val id = "decoder-$cycle"
                init(id)
                assertEquals(retained.size + 3, messenger.handlers.size)
                val queued = messenger.handlers.getValue(channel("methods", id))
                manager("disposePlayer", mapOf("id" to id)).assertSuccess()
                assertEquals(retained, messenger.handlers)
                invoke(queued, "pause").assertError("player_disposed")
                manager("disposePlayer", mapOf("id" to id)).assertSuccess()
            }
            assertNotNull(command("retained", "getPlaybackProgress").assertSuccess())
        } finally {
            manager("disposeAllPlayers").assertSuccess()
        }
        assertEquals(baseline, messenger.handlers.keys)
    }

    @Test(timeout = 15000)
    fun malformedInitAndEngineDetachLeaveNoPlayerChannels(): Unit = onMain {
        val baseline = messenger.handlers.keys.toSet()
        // Configure an Android load control that Media3 rejects in its constructor.
        val loadControl = mapOf("minBufferDuration" to -1000L, "maxBufferDuration" to 1000L,
            "bufferForPlaybackDuration" to 0L, "bufferForPlaybackAfterRebufferDuration" to 0L,
            "backBufferDuration" to 0L, "prioritizeTimeOverSizeThresholds" to true)
        val managerChannel = MethodChannel(messenger, "manager")
        managerChannel.setMethodCallHandler(plugin)
        val capturedManager = messenger.handlers.getValue("manager")
        val rejected = invoke(capturedManager, "init", args("reuse") +
            ("audioLoadConfiguration" to mapOf("androidLoadControl" to loadControl)))
        rejected.assertError("initialization_failure")
        assertEquals("IllegalArgumentException", rejected.message)
        assertEquals(baseline + "manager", messenger.handlers.keys)
        init("reuse")
        init("other")
        assertEquals(baseline + "manager" + listOf("reuse", "other").flatMap { id ->
            listOf("methods", "events", "data").map { channel(it, id) }
        }, messenger.handlers.keys)
        plugin.detach()
        managerChannel.setMethodCallHandler(null)
        invoke(capturedManager, "init", args("late")).assertError("plugin_detached")
        assertEquals(baseline, messenger.handlers.keys)
        rejected.assertError("initialization_failure")
    }

    @Test(timeout = 15000)
    fun releasingDuringPreparationCompletesLoadAndPlayAndClosesBothStreamsOnce(): Unit = onMain {
        val id = "opening"
        init(id)
        val streams = listOf(channel("events", id), channel("data", id))
        for (stream in streams) invoke(messenger.handlers.getValue(stream), "listen").assertSuccess()
        val load = command(id, "load", queue())
        val play = command(id, "play")
        assertEquals(0, load.count)
        assertEquals(0, play.count)
        manager("disposePlayer", mapOf("id" to id)).assertSuccess()
        manager("disposePlayer", mapOf("id" to id)).assertSuccess()
        load.assertError(AudioPlayer.ERROR_ABORT.toString())
        play.assertSuccess()
        assertEquals(streams.sorted(), messenger.closed.sorted())
    }

    @Test(timeout = 15000)
    fun disposalDrainsAnOutstandingSeekReplyOnce(): Unit = onMain {
        val audio = AudioPlayer(instrumentation.targetContext, messenger, "seeking", null,
            emptyList(), null, false, true, null)
        val reply = Reply()
        // Media3 may complete real seeks synchronously. Seed the pending
        // callback to exercise disposal between seekTo and its completion.
        // AudioErrorPositionDeviceTest covers the real seek and error path.
        setPendingSeek(audio, reply)
        audio.dispose()
        audio.dispose()
        reply.assertSuccess()
    }

    @Test(timeout = 15000)
    fun failedSeekReplyStillReleasesTheDecoderAndEndsBothStreams(): Unit = onMain {
        val id = "failed-reply"
        val audio = AudioPlayer(instrumentation.targetContext, messenger, id, null,
            emptyList(), null, false, true, null)
        val queued = messenger.handlers.getValue(channel("methods", id))
        invoke(queued, "pause").assertSuccess()
        val decoder = AudioPlayer::class.java.getDeclaredField("player").apply { isAccessible = true }
        assertNotNull(decoder.get(audio))
        val streams = listOf(channel("events", id), channel("data", id))
        for (stream in streams) invoke(messenger.handlers.getValue(stream), "listen").assertSuccess()

        var replies = 0
        val failure = IllegalStateException("Reply channel closed")
        setPendingSeek(audio, object : Reply() {
            override fun success(result: Any?) {
                replies++
                throw failure
            }
        })
        assertSame(failure, assertThrows(IllegalStateException::class.java) { audio.dispose() })
        audio.dispose()
        invoke(queued, "pause").assertError("player_disposed")
        assertNull(decoder.get(audio))
        assertEquals(1, replies)
        assertTrue(messenger.handlers.isEmpty())
        assertEquals(streams.sorted(), messenger.closed.sorted())
    }

    private fun setPendingSeek(audio: AudioPlayer, reply: MethodChannel.Result) {
        AudioPlayer::class.java.getDeclaredField("seekResult").apply {
            isAccessible = true
            set(audio, reply)
        }
    }

    @Test(timeout = 15000)
    fun invalidInitialIndexRepliesOnceAndTheNextLoadCanStart(): Unit = onMain {
        val id = "invalid-index"
        init(id)
        try {
            val rejected = command(id, "load", queue() + ("initialIndex" to 100))
            assertEquals(1, rejected.count)
            assertNotNull(rejected.code)
            val next = command(id, "load", queue())
            assertEquals(0, next.count)
            manager("disposePlayer", mapOf("id" to id)).assertSuccess()
            next.assertError(AudioPlayer.ERROR_ABORT.toString())
            assertEquals(1, rejected.count)
        } finally {
            manager("disposePlayer", mapOf("id" to id)).assertSuccess()
        }
    }

    private fun args(id: String) = mapOf("id" to id, "useLazyPreparation" to true,
        "androidOffloadSchedulingEnabled" to false, "androidAudioEffects" to emptyList<Any>())

    private fun init(id: String) { manager("init", args(id)).assertSuccess() }

    private fun manager(method: String, args: Any? = null): Reply = Reply().also {
        plugin.onMethodCall(MethodCall(method, args), it)
    }

    private fun queue(): Map<String, Any> {
        val silence = mapOf("id" to "silence", "type" to "silence", "duration" to 60_000_000L)
        return mapOf("audioSource" to mapOf("children" to listOf(silence), "shuffleOrder" to listOf(0)))
    }

    private fun channel(type: String, id: String) = "com.ryanheise.just_audio.$type.$id"

    private fun command(id: String, method: String, args: Any? = null) =
        invoke(messenger.handlers.getValue(channel("methods", id)), method, args)

    private fun invoke(handler: BinaryMessenger.BinaryMessageHandler, method: String, args: Any? = null): Reply {
        val codec = StandardMethodCodec.INSTANCE
        val call = codec.encodeMethodCall(MethodCall(method, args))
        call.flip()
        return Reply().also { result ->
            handler.onMessage(call) { reply ->
                if (reply == null) {
                    result.notImplemented()
                } else {
                    reply.flip()
                    try { result.success(codec.decodeEnvelope(reply)) }
                    catch (e: FlutterException) { result.error(e.code, e.message, e.details) }
                }
            }
        }
    }

    private fun <T> onMain(block: () -> T): T {
        val task = FutureTask(java.util.concurrent.Callable { block() })
        instrumentation.runOnMainSync(task)
        return task.get()
    }

    private open class Reply : MethodChannel.Result {
        var count = 0
        var code: String? = null
        var message: String? = null
        var value: Any? = null
        override fun success(result: Any?) { value = result; count++ }
        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            code = errorCode
            message = errorMessage
            count++
        }
        override fun notImplemented() = error("notImplemented", null, null)
        fun assertSuccess(): Any? { assertEquals(1, count); assertNull(code); return value }
        fun assertError(expected: String) { assertEquals(1, count); assertEquals(expected, code) }
    }

    private class RecordingMessenger : BinaryMessenger {
        val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler>()
        val closed = mutableListOf<String>()
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            if (handler == null) handlers.remove(channel) else handlers[channel] = handler
        }
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            if (message == null) closed.add(channel)
        }
    }
}
