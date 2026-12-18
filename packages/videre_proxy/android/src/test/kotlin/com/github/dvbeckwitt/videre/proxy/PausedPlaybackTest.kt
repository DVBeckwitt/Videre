package com.github.dvbeckwitt.videre.proxy

import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

class PausedPlaybackTest {
    private val uri = "https://media.invalid/videoplayback?id=123"
    private val values = mapOf("representation" to "audio-140", "accountId" to "owner")

    private fun lease(music: Boolean = false, route: () -> Boolean = { true }) =
        PausedPlaybackLease("token", Any(), uri, values, null, setOf(uri), "profile", "owner", music, route) {}

    @Test fun rangeReservationsShareOneByteAndRequestBudget() {
        val playback = lease()
        val maxExchange = 768L * 1024
        assertEquals(maxExchange, playback.reserve(0L, Long.MAX_VALUE))
        assertEquals(maxExchange, playback.reserve(100L, Long.MAX_VALUE))
        assertEquals(512L * 1024, playback.reserve(1000L, Long.MAX_VALUE))
        assertEquals(0L, playback.reserve(0L, 1L))
        val small = lease()
        repeat(12) { assertEquals(1L, small.reserve(it.toLong(), 1L)) }
        assertEquals(0L, small.reserve(12L, 1L))
    }

    @Test fun musicUsesOnlyBoundedExistingBytesUntilPromotion() {
        val playback = lease(music = true)
        assertEquals(0L, playback.reserve(0L, 1024L))
        assertEquals(64, playback.readLimit(CachedMusicSong.OPENING_LIMIT - 64L, 128))
        assertEquals(0, playback.readLimit(CachedMusicSong.OPENING_LIMIT, 128))
        assertTrue(playback.promote())
        assertEquals(128, playback.readLimit(CachedMusicSong.OPENING_LIMIT, 128))
        assertEquals(0L, playback.reserve(0L, 1024L))
    }

    @Test fun adoptionUsesExactSourceAndAccountMetadata() {
        val playback = lease()
        assertTrue(playback.admitsSource(uri, values + (PausedPlayback.TOKEN to playback.token), null))
        assertFalse(playback.admitsSource(uri + "&other=1", values, null))
        assertFalse(playback.admitsSource(uri, values + ("accountId" to "other"), null))
        assertFalse(playback.admitsSource(uri, values + ("representation" to "audio-251"), null))
    }

    @Test fun cancellationWakesWaitingReaderAndBlocksAdoption() {
        val playback = lease()
        val waiting = CountDownLatch(1)
        val read = FutureTask {
            waiting.countDown()
            runCatching { playback.awaitPromotion() }.exceptionOrNull()
        }
        Thread(read).start()
        assertTrue(waiting.await(1, TimeUnit.SECONDS))
        playback.cancel()
        assertTrue(read.get(1, TimeUnit.SECONDS) is IOException)
        assertFalse(playback.promote())
    }

    @Test fun routeChangesRevokePreviewAndCannotStopAdoptedPlayback() {
        var unmetered = true
        val waiting = lease(route = { unmetered })
        val adopted = lease(route = { unmetered })
        assertTrue(adopted.promote())
        unmetered = false
        assertFalse(waiting.routeStillAllowed())
        assertFalse(waiting.promote())
        assertTrue(adopted.routeStillAllowed())
        assertFalse(adopted.readingSpeculatively())
    }

    @Test fun tinyParserReadsDoNotQueryTheSystemNetwork() {
        val queries = AtomicInteger()
        val playback = lease(route = { queries.incrementAndGet(); true })
        repeat(10_000) {
            playback.admit()
            assertTrue(playback.readingSpeculatively())
            assertEquals(1, playback.readLimit(0L, 1))
            playback.releaseReadLimit(1)
        }
        assertEquals(0, queries.get())
        assertTrue(playback.routeStillAllowed()) // actual HTTP exchange
        assertEquals(1, queries.get())
        assertTrue(playback.markReady())
        assertEquals(2, queries.get())
        assertTrue(playback.promote())
        assertEquals(3, queries.get())
        repeat(10_000) {
            playback.admit()
            assertFalse(playback.readingSpeculatively())
            assertEquals(1, playback.readLimit(0L, 1))
        }
        assertEquals(3, queries.get())
    }

    @Test fun callbackImmediatelyRevokesBufferAndWaitingReads() {
        val queries = AtomicInteger()
        val playback = lease(route = { queries.incrementAndGet(); true })
        val waiting = CountDownLatch(1)
        val reader = FutureTask {
            waiting.countDown()
            runCatching { playback.awaitPromotion() }.exceptionOrNull()
        }
        Thread(reader).start()
        assertTrue(waiting.await(1, TimeUnit.SECONDS))
        playback.invalidateRoute()
        assertTrue(reader.get(1, TimeUnit.SECONDS) is IOException)
        assertTrue(runCatching { playback.admit() }.exceptionOrNull() is IOException)
        assertTrue(runCatching { playback.readLimit(0L, 1) }.exceptionOrNull() is IOException)
        assertFalse(playback.routeStillAllowed())
        assertEquals(0, queries.get())
        assertFalse(playback.markReady())
        assertFalse(playback.promote())
    }

    @Test fun aFreshNetworkCheckRejectsChangedRouteBeforeCallback() {
        var connected = true
        val playback = lease(route = { connected })
        connected = false
        assertFalse(playback.routeStillAllowed())
        assertTrue(runCatching { playback.readLimit(0L, 1) }.exceptionOrNull() is IOException)
        assertFalse(playback.markReady())
        assertFalse(playback.promote())
    }

    @Test fun readyClosesSpeculativeSocketsAndParksTheBudgetUntilAdoption() {
        val playback = lease()
        val cancelled = CountDownLatch(2)
        playback.track { cancelled.countDown() }
        val initialDeadline = playback.remainingNanos()
        assertTrue(playback.markReady())
        assertTrue(playback.previewClosed())
        assertFalse(playback.routeStillAllowed())
        playback.track { cancelled.countDown() } // a concurrent reserved call
        assertTrue(cancelled.await(1, TimeUnit.SECONDS))
        assertEquals(0L, playback.reserve(0L, 1L))
        assertEquals(0, playback.readLimit(0L, 100))
        assertTrue(playback.remainingNanos() <= TimeUnit.SECONDS.toNanos(PausedPlayback.READY_HOLD_SECONDS))
        assertTrue(initialDeadline > 0)
        val beforeRepeatedReady = playback.remainingNanos()
        assertTrue(playback.markReady()) // repeated events must not reopen traffic
        assertTrue(playback.remainingNanos() <= beforeRepeatedReady)
        assertTrue(playback.promote())
        assertEquals(100, playback.readLimit(0L, 100))
        assertEquals(0L, playback.reserve(0L, 1L))
        assertFalse(playback.routeStillAllowed()) // retired speculative calls stay invalid
    }

    @Test fun onlyExactRangeOrConfirmedShortWholeResponsesCanFeedPreview() {
        val expected = 50L..99L
        val headers = mapOf("Content-Length" to listOf("50"), "Content-Range" to listOf("bytes 50-99/500"))
        assertEquals(PausedRangeExtent(50, false, 500), pausedRangeExtent(headers, expected))
        assertEquals(PausedRangeExtent(50, false, 500),
            pausedRangeExtent(mapOf("Content-Range" to listOf("bytes 50-99/500")), expected))
        assertNull(pausedRangeExtent(mapOf("Content-Range" to listOf("bytes 50-90/500")), expected))
        assertEquals(PausedRangeExtent(25, true, 75), pausedRangeExtent(
            mapOf("Content-Length" to listOf("25"), "Content-Range" to listOf("bytes 50-74/75")), expected))
        assertNull(pausedRangeExtent(headers + ("Content-Range" to listOf("bytes 51-100/500")), expected))
        assertNull(pausedRangeExtent(headers + ("Content-Range" to listOf("bytes 50-99/*")), expected))
        assertNull(pausedRangeExtent(headers + ("Content-Length" to listOf("50", "51")), expected))
        assertNull(pausedRangeExtent(headers + ("Content-Encoding" to listOf("gzip")), expected))
        assertNull(pausedRangeExtent(headers + ("Content-Encoding" to listOf("identity", "identity")), expected))
        assertNull(pausedRangeExtent(mapOf("Content-Length" to listOf("50")), expected))
        assertEquals(PausedRangeExtent(25, true, 25), pausedRangeExtent(mapOf("Content-Length" to listOf("25")), 0L..49L))
    }

    @Test fun wholeStatusWithConflictingContentRangeIsRejectedBeforeMediaRead() {
        val response = Response.Builder().request(Request.Builder().url(uri).build()).protocol(Protocol.HTTP_1_1)
            .code(200).message("OK").addHeader("Content-Length", "3")
            .addHeader("Content-Range", "bytes 0-2/3").addHeader("Content-Range", "bytes 0-2/3")
            .body(byteArrayOf(1, 2, 3).toResponseBody()).build()
        assertTrue(runCatching { validatePausedRangeResponse(response, 0L..10L) }.exceptionOrNull() is IOException)
    }

    @Test fun foregroundContinuationRequiresTheExtentEstablishedByThePausedPrefix() {
        val expected = 50L..99L
        validatePausedContinuation(mapOf("Content-Range" to listOf("bytes 50-99/500")), expected, 500L)
        validatePausedContinuation(mapOf("Content-Length" to listOf("500")), expected, 500L)
        for (headers in listOf(
            mapOf("Content-Range" to listOf("bytes 50-99/501")),
            mapOf("Content-Range" to listOf("bytes 50-99/*")),
            mapOf("Content-Range" to listOf("bytes 50-98/500")),
            mapOf("Content-Range" to listOf("bytes 0-499/500")),
            mapOf("Content-Length" to listOf("501")),
        )) {
            assertTrue(runCatching { validatePausedContinuation(headers, expected, 500L) }.exceptionOrNull() is IOException)
        }
    }
}
