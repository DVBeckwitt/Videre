package com.github.dvbeckwitt.videre.proxy

import androidx.media3.common.C
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.TransferListener
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.test.ext.junit.runners.AndroidJUnit4
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class PausedPlaybackDataSourceDeviceTest {
    private val uri = "https://media.invalid/videoplayback?id=123"

    @Test fun openEndedRequestContinuesAtExactOffsetAfterPromotion() {
        val lease = PausedPlaybackLease("token", Any(), uri, emptyMap<String, Any>(), null, setOf(uri),
            "profile", null, false, { true }, {})
        val request = DataSpec.Builder().setUri(uri).setPosition(20L).build()
        val rangeSize = 768 * 1024
        val tailStarted = CountDownLatch(1)
        val bytes = ByteArray(rangeSize + 1) { (it % 251).toByte() }
        val active = DataSource.Factory { fixture(bytes, 20L, mapOf(
            "Content-Range" to listOf("bytes ${rangeSize + 20}-${rangeSize + 20}/${rangeSize + 21}"),
        ), onOpen = {
            assertEquals(20L + rangeSize, it.position)
            tailStarted.countDown()
        }) }
        val data = PausedPlaybackDataSource(lease, active) { opening ->
            assertEquals(20L until 20L + rangeSize, opening.pausedRange)
            DataSource.Factory { fixture(bytes, 20L, mapOf(
                "Content-Length" to listOf(rangeSize.toString()),
                "Content-Range" to listOf("bytes 20-${rangeSize + 19}/${rangeSize + 21}"),
            )) }
        }
        data.useSource {
            assertEquals((rangeSize + 1).toLong(), data.open(request))
            val buffer = ByteArray(rangeSize)
            var count = 0
            while (count < rangeSize) count += data.read(buffer, count, rangeSize - count)
            assertArrayEquals(bytes.copyOf(rangeSize), buffer)
            assertTrue(lease.markReady())
            val tail = ByteArray(1)
            val next = FutureTask { data.read(tail, 0, tail.size) }
            Thread(next).start()
            assertFalse(tailStarted.await(100, TimeUnit.MILLISECONDS))
            assertTrue(lease.promote())
            assertEquals(1, next.get(2, TimeUnit.SECONDS))
            assertEquals(bytes.last(), tail[0])
            assertEquals(C.RESULT_END_OF_INPUT, data.read(tail, 0, tail.size))
        }
    }

    @Test fun secondContiguousRangeIsAllowedBeforeReadyUnderSameBudget() {
        val lease = PausedPlaybackLease("token", Any(), uri, emptyMap<String, Any>(), null, setOf(uri),
            "profile", null, false, { true }, {})
        val requested = 768 * 1024 + 11
        val bytes = ByteArray(requested) { (it % 251).toByte() }
        val ranges = mutableListOf<LongRange>()
        val data = PausedPlaybackDataSource(lease, DataSource.Factory { error("No foreground request expected.") }) { opening ->
            val range = checkNotNull(opening.pausedRange).also { ranges.add(it) }
            val end = minOf(range.last, bytes.size.toLong() - 1)
            DataSource.Factory {
                fixture(bytes, 0L, mapOf("Content-Range" to listOf("bytes ${range.first}-$end/${bytes.size}")))
            }
        }
        data.useSource {
            val spec = DataSpec.Builder().setUri(uri).build()
            assertEquals(requested.toLong(), data.open(spec))
            val actual = ByteArray(requested)
            var count = 0
            while (count < actual.size) count += data.read(actual, count, actual.size - count)
            assertArrayEquals(bytes, actual)
            assertEquals(C.RESULT_END_OF_INPUT, data.read(ByteArray(1), 0, 1))
            assertEquals(listOf(0L..(768L * 1024 - 1), 768L * 1024 until requested.toLong()), ranges)
        }
    }

    @Test fun pausedCompanionClosesItsOldBodyAndReopensOnlyAtPrefixEndAfterSelection() {
        val lease = PausedPlaybackLease("token", Any(), uri, emptyMap<String, Any>(), null, setOf(uri),
            "profile", null, true, { true }, {})
        val bytes = ByteArray(100) { it.toByte() }
        val prefix = bytes.copyOf(20)
        val closed = CountDownLatch(1)
        val reopened = CountDownLatch(1)
        val response = Response.Builder().request(Request.Builder().url(uri).build()).protocol(Protocol.HTTP_1_1)
            .code(200).message("OK").body(bytes.copyOfRange(prefix.size, bytes.size).toResponseBody()).build()
        val data = CompanionOpeningDataSource(response, prefix, bytes.size.toLong()) { closed.countDown() }
        data.preview = lease
        data.foregroundTail = DataSource.Factory { fixture(bytes, 0L, mapOf(
            "Content-Range" to listOf("bytes ${prefix.size}-${bytes.size - 1}/${bytes.size}"),
        ), onOpen = {
            assertEquals(prefix.size.toLong(), it.position)
            assertEquals((bytes.size - prefix.size).toLong(), it.length)
            reopened.countDown()
        }) }
        lease.track(data::cancelBody)
        data.useSource {
            assertEquals(bytes.size.toLong(), data.open(DataSpec.Builder().setUri(uri).build()))
            val actual = ByteArray(bytes.size)
            assertEquals(prefix.size, data.read(actual, 0, actual.size))
            assertTrue(lease.markReady())
            assertTrue(closed.await(1, TimeUnit.SECONDS))
            val tail = FutureTask { data.read(actual, prefix.size, actual.size - prefix.size) }
            Thread(tail).start()
            assertFalse(reopened.await(100, TimeUnit.MILLISECONDS))
            assertTrue(lease.promote())
            assertEquals(bytes.size - prefix.size, tail.get(2, TimeUnit.SECONDS))
            assertArrayEquals(bytes, actual)
        }
    }

    @Test fun invalidationDuringSocketReadRejectsReturnedBuffer() {
        val lease = PausedPlaybackLease("token", Any(), uri, emptyMap<String, Any>(), null, setOf(uri),
            "profile", null, false, { true }, {})
        val bytes = ByteArray(16)
        val data = PausedPlaybackDataSource(lease, DataSource.Factory { error("No active request expected.") }) {
            DataSource.Factory {
                fixture(bytes, 0L, mapOf("Content-Range" to listOf("bytes 0-15/16")),
                    onRead = { lease.invalidateRoute() })
            }
        }
        data.useSource {
            val spec = DataSpec.Builder().setUri(uri).setLength(bytes.size.toLong()).build()
            assertEquals(bytes.size.toLong(), data.open(spec))
            assertTrue(runCatching { data.read(ByteArray(16), 0, 16) }.exceptionOrNull() is IOException)
        }
    }

    @Test fun watchContinuationRejectsChanged206TotalEvenWhenRangeMatches() {
        val bytes = "0123456789ab".toByteArray()
        for (total in listOf(bytes.size, bytes.size + 1)) {
            val lease = PausedPlaybackLease("token", Any(), uri, emptyMap<String, Any>(), null, setOf(uri),
                "profile", null, false, { true }, {})
            guardedTail("bytes=4-7", "bytes 4-7/$total", bytes.copyOfRange(4, 8)) { active ->
                val data = PausedPlaybackDataSource(lease, active) {
                    DataSource.Factory { fixture(bytes, 0L, mapOf("Content-Range" to listOf("bytes 0-7/${bytes.size}"))) }
                }
                data.useSource {
                    val spec = DataSpec.Builder().setUri(uri).setLength(8).build()
                    assertEquals(8L, data.open(spec))
                    val actual = ByteArray(8)
                    assertEquals(4, data.read(actual, 0, 4))
                    assertTrue(lease.markReady())
                    assertTrue(lease.promote())
                    if (total == bytes.size) {
                        assertEquals(4, data.read(actual, 4, 4))
                        assertArrayEquals(bytes.copyOf(8), actual)
                    } else {
                        assertTrue(runCatching { data.read(actual, 4, 4) }.exceptionOrNull() is IOException)
                        assertArrayEquals(ByteArray(4), actual.copyOfRange(4, 8))
                    }
                }
            }
        }
    }

    @Test fun companionContinuationRejectsChanged206TotalEvenWhenLengthMatches() {
        val bytes = "0123456789ab".toByteArray()
        for (total in listOf(bytes.size, bytes.size + 1)) {
            val lease = PausedPlaybackLease("token", Any(), uri, emptyMap<String, Any>(), null, setOf(uri),
                "profile", null, true, { true }, {})
            val response = Response.Builder().request(Request.Builder().url(uri).build()).protocol(Protocol.HTTP_1_1)
                .code(200).message("OK").body(bytes.copyOfRange(4, bytes.size).toResponseBody()).build()
            guardedTail("bytes=4-11", "bytes 4-11/$total", bytes.copyOfRange(4, bytes.size)) { active ->
                val data = CompanionOpeningDataSource(response, bytes.copyOf(4), bytes.size.toLong())
                data.preview = lease
                data.foregroundTail = active
                lease.track(data::cancelBody)
                data.useSource {
                    assertEquals(bytes.size.toLong(), data.open(DataSpec.Builder().setUri(uri).build()))
                    val actual = ByteArray(bytes.size)
                    assertEquals(4, data.read(actual, 0, 4))
                    assertTrue(lease.markReady())
                    assertTrue(lease.promote())
                    if (total == bytes.size) {
                        assertEquals(bytes.size - 4, data.read(actual, 4, bytes.size - 4))
                        assertArrayEquals(bytes, actual)
                    } else {
                        assertTrue(runCatching { data.read(actual, 4, bytes.size - 4) }.exceptionOrNull() is IOException)
                        assertArrayEquals(ByteArray(bytes.size - 4), actual.copyOfRange(4, bytes.size))
                    }
                }
            }
        }
    }

    private fun guardedTail(range: String, contentRange: String, bytes: ByteArray, run: (DataSource.Factory) -> Unit) {
        var requests = 0
        val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
            .addInterceptor { chain ->
                val request = chain.request()
                requests++
                assertEquals(range, request.header("Range"))
                Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(206).message("OK")
                    .header("Content-Range", contentRange).body(bytes.toResponseBody()).build()
            }.build()
        try {
            run(OkHttpDataSource.Factory { request ->
                client.newCall(request.newBuilder().tag(MediaCallScope::class.java, MediaCallScope).build())
            })
            assertEquals(1, requests)
        } finally {
            client.dispatcher.executorService.shutdown()
            client.connectionPool.evictAll()
        }
    }

    private fun fixture(bytes: ByteArray, base: Long, headers: Map<String, List<String>> = emptyMap(),
                        onOpen: (DataSpec) -> Unit = {}, onRead: () -> Unit = {}) = object : DataSource {
        private lateinit var spec: DataSpec
        private var cursor = 0
        private var end = 0
        override fun open(dataSpec: DataSpec): Long {
            spec = dataSpec
            onOpen(dataSpec)
            cursor = (dataSpec.position - base).toInt()
            end = if (dataSpec.length < 0L) bytes.size else minOf(bytes.size, cursor + dataSpec.length.toInt())
            return (end - cursor).toLong()
        }

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
            if (cursor == end) return C.RESULT_END_OF_INPUT
            return minOf(length, end - cursor).also {
                bytes.copyInto(buffer, offset, cursor, cursor + it)
                cursor += it
                onRead()
            }
        }

        override fun getUri() = spec.uri
        override fun getResponseHeaders() = headers
        override fun addTransferListener(listener: TransferListener) {}
        override fun close() {}
    }

    private inline fun DataSource.useSource(run: () -> Unit) = try { run() } finally { close() }
}
