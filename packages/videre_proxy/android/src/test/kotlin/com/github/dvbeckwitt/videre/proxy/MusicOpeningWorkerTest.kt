package com.github.dvbeckwitt.videre.proxy

import java.io.IOException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import okhttp3.OkHttpClient
import okhttp3.Request
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class MusicOpeningWorkerTest {
    @Test fun wifiWorkSkipsRollingAndItsCancelledWriterUntilClose() {
        val queue = MusicOpeningWorker()
        val browse = MusicOpeningWorker()
        val rolling = MusicOpeningRequest(1)
        val writing = CountDownLatch(1)
        val close = CountDownLatch(1)
        val done = enqueue(queue, rolling) {
            writing.countDown()
            check(close.await(5, TimeUnit.SECONDS))
            "buffered"
        }
        try {
            assertTrue(writing.await(5, TimeUnit.SECONDS))
            assertEquals("missing", enqueue(browse, MusicOpeningRequest(2) { true }) {
                error("Wi-Fi work started alongside rolling work")
            }.openingState())
            browse.cancel(rolling.id)
            assertFalse(rolling.cancelled)
            queue.cancel(rolling.id)
            assertFalse(done.isDone)
            assertEquals("missing", enqueue(browse, MusicOpeningRequest(3) { true }) {
                error("Wi-Fi work started before the cancelled cache writer closed")
            }.openingState())
        } finally {
            close.countDown()
        }
        assertEquals("missing", done.openingState())
        assertEquals("buffered", enqueue(browse, MusicOpeningRequest(4) { true }).openingState())
    }

    @Test fun rollingCancelsWifiAcrossEnginesAndWaitsForItsWriter() {
        val browse = MusicOpeningWorker()
        val queue = MusicOpeningWorker()
        val wifi = MusicOpeningRequest(1) { true }
        val writing = CountDownLatch(1)
        val close = CountDownLatch(1)
        val rollingStarted = CountDownLatch(1)
        val wifiDone = enqueue(browse, wifi) {
            writing.countDown()
            check(close.await(5, TimeUnit.SECONDS))
            "buffered"
        }
        val rollingDone: CompletableFuture<Result<String>>
        try {
            assertTrue(writing.await(5, TimeUnit.SECONDS))
            rollingDone = enqueue(queue, MusicOpeningRequest(2)) {
                rollingStarted.countDown()
                "buffered"
            }
            assertTrue(wifi.cancelled)
            assertEquals(1L, rollingStarted.count)
            assertFalse(wifiDone.isDone)
        } finally {
            close.countDown()
        }
        assertEquals("missing", wifiDone.openingState())
        assertEquals("buffered", rollingDone.openingState())
    }

    @Test fun routeLossCancelsTheScopedCallAndBlocksTheNextRange() {
        var onWifi = true
        val opening = MusicOpeningRequest(1) { onWifi }
        val transport = OkHttpClient()
        val request = Request.Builder().url("https://example.test/audio").build()
        val factory = opening.track(transport)
        val scoped = factory.newCall(request)
        val ordinary = transport.newCall(request)
        assertSame(opening, scoped.request().tag(MusicOpeningRequest::class.java))
        onWifi = false
        assertThrows(IOException::class.java) { opening.checkCurrent() }
        assertTrue(scoped.isCanceled())
        assertFalse(ordinary.isCanceled())
        assertThrows(IOException::class.java) { factory.newCall(request) }
    }

    @Test fun wifiOpeningCannotSendASecondExchangeOrFetchAnotherCacheHole() {
        val transport = OkHttpClient()
        val request = Request.Builder().url("https://example.test/audio").build()

        val followUp = MusicOpeningRequest(1) { true }
        val firstCall = followUp.track(transport).newCall(request)
        followUp.beginExchange()
        assertThrows(IOException::class.java) { followUp.beginExchange() }
        assertTrue(firstCall.isCanceled())

        val fragmented = MusicOpeningRequest(2) { true }
        val factory = fragmented.track(transport)
        val firstHole = factory.newCall(request)
        fragmented.beginExchange()
        assertThrows(IOException::class.java) { factory.newCall(request) }
        assertTrue(firstHole.isCanceled())
    }

    private fun enqueue(worker: MusicOpeningWorker, request: MusicOpeningRequest,
                        prepare: () -> String = { "buffered" }): CompletableFuture<Result<String>> {
        val reply = CompletableFuture<Result<String>>()
        worker.enqueue(request, prepare) { reply.complete(it) }
        return reply
    }

    private fun CompletableFuture<Result<String>>.openingState(): String = get(5, TimeUnit.SECONDS).getOrThrow()
}
