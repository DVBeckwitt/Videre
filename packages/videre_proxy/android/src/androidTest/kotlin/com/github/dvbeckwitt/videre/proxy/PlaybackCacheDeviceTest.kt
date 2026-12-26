package com.github.dvbeckwitt.videre.proxy

import android.content.Context
import android.net.Uri
import android.os.SystemClock
import android.util.Log
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.ByteArrayDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.TransferListener
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.ContentMetadataMutations
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.audio.TeeAudioProcessor
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import okio.ByteString.Companion.encodeUtf8
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Real native disk spans in the isolated plugin test APK; no network or user downloads. */
@RunWith(AndroidJUnit4::class)
class PlaybackCacheDeviceTest {
    private val context: Context get() = InstrumentationRegistry.getInstrumentation().targetContext
    private val origin = "https://instance.example"
    private val media = "$origin/videoplayback?sig=old"
    private val quota = 64L * 1024 * 1024
    private val payload = ByteArray(64 * 1024) { (it % 251).toByte() }
    private var savedPolicy: Map<String, Any>? = null
    private var savedCache: Map<String, Any>? = null

    @Before
    fun prepareIsolatedCache() {
        // A misconfigured instrumentation target must never clear the installed user's cache.
        check(context.packageName != "com.github.dvbeckwitt.videre")
        ProxyDataSource.initialize(context)
        savedPolicy = ProxyDataSource.configuration()
        ProxyDataSource.configure(ProxyPolicy().toMap())
        PlaybackMediaCache.initialize(context)
        savedCache = PlaybackMediaCache.status()
        PlaybackMediaCache.configure(mapOf("enabled" to true, "maxBytes" to quota))
        PlaybackMediaCache.clear()
    }

    @After
    fun restoreConfiguration() {
        if (savedCache != null) {
            PlaybackMediaCache.clear()
            PlaybackMediaCache.configure(savedCache!!)
        }
        savedPolicy?.let(ProxyDataSource::configure)
    }

    private fun resource(url: String = media, key: String = "audio:140:65536:100:en",
                         persistent: Boolean = true, manifest: Boolean = false): Map<String, Any> =
        mapOf("url" to url, "key" to key, "persistent" to persistent, "manifest" to manifest)

    private fun descriptor(resources: List<Map<String, Any>> = listOf(resource()),
                           profile: String = "test-person", account: String = "test-account",
                           session: String = "test-session"): Map<String, Any> =
        mapOf("version" to 1, "profileId" to profile, "accountId" to account,
            "origin" to origin, "contentId" to "fixture", "sessionId" to session,
            "adaptiveVod" to true, "resources" to resources)

    private fun factory(upstream: DataSource.Factory, values: Map<String, Any> = descriptor(),
                        source: String = media, manifest: Boolean = false): DataSource.Factory =
        PlaybackMediaCache.factory(context, upstream, source, values, manifest)

    private fun songDescriptor(source: String = media, size: Long = payload.size.toLong(),
                               id: String = "fixture", itag: String = "140"): Map<String, Any> {
        val representation = """["representation","$itag","$size","100","type",null,"track"]"""
        return descriptor(listOf(resource(source, representation))) + mapOf(
            "contentId" to id,
            "musicSong" to mapOf("title" to "Fixture song", "artist" to "Fixture artist",
                "lengthSeconds" to 45, "byteLength" to size),
        )
    }

    private fun cachedSongSelection(owner: Map<String, Any>, row: Map<String, Any>): Map<String, Any> =
        owner + mapOf("contentId" to row.getValue("videoId"), "rendition" to row.getValue("rendition"))

    private fun cachedSongFactory(owner: Map<String, Any>, row: Map<String, Any>): Pair<DataSource.Factory, String> {
        val rendition = row.getValue("rendition")
        val uri = "videre-cache://music/$rendition"
        return PlaybackMediaCache.cachedMusicFactory(context, uri, cachedSongSelection(owner, row)) to uri
    }

    private data class Read(val bytes: ByteArray, val uri: Uri?)

    private fun read(factory: DataSource.Factory, url: String = media,
                     offset: Long = 0, length: Long? = null): Read {
        val source = factory.createDataSource()
        return try {
            source.open(DataSpec.Builder().setUri(url).setPosition(offset).apply {
                if (length != null) setLength(length)
            }.build())
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val count = source.read(buffer, 0, buffer.size)
                if (count == C.RESULT_END_OF_INPUT) break
                output.write(buffer, 0, count)
            }
            Read(output.toByteArray(), source.uri)
        } finally {
            source.close()
        }
    }

    private fun drain(factory: DataSource.Factory, url: String): Long {
        val source = factory.createDataSource()
        return try {
            source.open(DataSpec.Builder().setUri(url).build())
            val buffer = ByteArray(64 * 1024)
            var total = 0L
            while (true) {
                val count = source.read(buffer, 0, buffer.size)
                if (count == C.RESULT_END_OF_INPUT) break
                total += count
            }
            total
        } finally {
            source.close()
        }
    }

    @Test(timeout = 15000)
    fun replayAndBackwardByteRangeReadNoUpstreamBytes() {
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val cached = factory(upstream)
        assertArrayEquals(payload, read(cached).bytes)
        assertEquals(1, upstream.opens.get())
        assertEquals(payload.size.toLong(), upstream.bytes.get())
        assertEquals(payload.size.toLong(), PlaybackMediaCache.status()["usedBytes"])

        assertArrayEquals(payload, read(cached).bytes)
        assertArrayEquals(payload.copyOfRange(1024, 4096),
            read(cached, offset = 1024, length = 3072).bytes)
        assertEquals("Cached replay and rewind opened the upstream", 1, upstream.opens.get())
        assertEquals(payload.size.toLong(), upstream.bytes.get())
    }

    @Test(timeout = 15000)
    fun networkOnlyReadsNewBytesWithoutReplacingTheCachedSpan() {
        val original = CountingFactory(mapOf("/videoplayback" to payload))
        assertArrayEquals(payload, read(factory(original)).bytes)

        val fresh = payload.reversedArray()
        val upstream = CountingFactory(mapOf("/videoplayback" to fresh))
        val playback = factory(upstream, descriptor() + ("networkOnly" to true))
        assertArrayEquals(fresh, read(playback).bytes)
        assertEquals(1, upstream.opens.get())
        assertEquals(payload.size.toLong(), PlaybackMediaCache.status()["usedBytes"])

        assertArrayEquals(payload, read(factory(upstream)).bytes)
        assertEquals("A normal replay should still reuse the previous span", 1, upstream.opens.get())
    }

    @Test(timeout = 15000)
    fun stalePartialCannotPopulateTheRequestedCacheSpan() {
        val requests = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard()).addInterceptor { chain ->
            val request = chain.request()
            check(request.header("Range") == "bytes=4-7")
            val correct = requests.incrementAndGet() > 2
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(206).message("fixture")
                .header("Content-Range", if (correct) "bytes 4-7/8" else "bytes 0-3/8")
                .body((if (correct) "bbbb" else "aaaa").toResponseBody()).build()
        }.build()
        val upstream = OkHttpDataSource.Factory { request ->
            client.newCall(request.newBuilder().tag(MediaCallScope::class.java, MediaCallScope).build())
        }
        try {
            val cached = factory(upstream)
            assertThrows(IOException::class.java) { read(cached, offset = 4, length = 4) }
            assertEquals(2, requests.get())
            assertEquals(0L, PlaybackMediaCache.status()["usedBytes"])
            assertArrayEquals("bbbb".toByteArray(), read(cached, offset = 4, length = 4).bytes)
            assertArrayEquals("bbbb".toByteArray(), read(cached, offset = 4, length = 4).bytes)
            assertEquals(3, requests.get())
        } finally {
            client.dispatcher.executorService.shutdown()
            client.connectionPool.evictAll()
        }
    }

    private fun toneWav(pitchAtSecond: (Int) -> Int): ByteArray {
        val sampleRate = 8000
        val seconds = 14
        val dataSize = seconds * sampleRate * 2
        return ByteBuffer.allocate(44 + dataSize).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray()).putInt(dataSize + 36).put("WAVEfmt ".toByteArray())
            putInt(16).putShort(1).putShort(1).putInt(sampleRate).putInt(sampleRate * 2)
            putShort(2).putShort(16).put("data".toByteArray()).putInt(dataSize)
            repeat(seconds * sampleRate) { frame ->
                val pitch = pitchAtSecond(frame / sampleRate)
                putShort(if (frame % (sampleRate / pitch) < sampleRate / pitch / 2) 4096 else -4096)
            }
        }.array()
    }

    @Test(timeout = 60000)
    fun largeChunkedAudioSliceRendersTheSecondTone() {
        assertSecondToneFor(SliceResponse.CHUNKED)
    }

    @Test(timeout = 60000)
    fun opaqueAudioRedirectWithoutMimeRendersTheSecondTone() {
        assertSecondToneFor(SliceResponse.OPAQUE_REDIRECT)
    }

    @Test(timeout = 60000)
    fun sliceExtendingPastTheKnownRecordingRendersTheSecondTone() {
        assertSecondToneFor(SliceResponse.PAST_KNOWN_END)
    }

    private enum class SliceResponse { CHUNKED, OPAQUE_REDIRECT, PAST_KNOWN_END }

    private fun assertSecondToneFor(scenario: SliceResponse) {
        // Each URL-addressed segment is a complete WAV. Ignoring the second
        // slice gives the player another valid opening tone at the same clock.
        val opening = toneWav { 200 }
        val next = toneWav { 1000 }
        val total = opening.size + next.size
        val range = "${opening.size}-${total - 1}"
        val slice = if (scenario == SliceResponse.PAST_KNOWN_END) {
            // The whole recording fits the requested window, but only the
            // second WAV fits between the start and the known end of the file.
            "$origin/videoplayback?range=${opening.size}-${opening.size + total - 1}&clen=$total"
        } else "$origin/videoplayback?range=$range"
        val attempts = mutableListOf<Boolean>()
        val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard()).addInterceptor { chain ->
            val request = chain.request()
            val retry = request.cacheControl.noCache
            attempts += retry
            check(request.url.toString() == slice)
            val finalRequest = if (scenario == SliceResponse.OPAQUE_REDIRECT)
                request.newBuilder().url("$origin/signed-audio?ticket=fixture").build() else request
            val response = Response.Builder().request(finalRequest).protocol(Protocol.HTTP_1_1).message("fixture")
            if (retry) {
                response.code(206).header("Content-Range", "bytes $range/$total").body(next.toResponseBody())
            } else if (scenario == SliceResponse.CHUNKED) {
                response.code(200).body(object : ResponseBody() {
                    private val bytes = Buffer().write(opening).write(next)
                    override fun contentType() = null
                    override fun contentLength() = -1L
                    override fun source() = bytes
                })
            } else {
                response.code(200).body((opening + next).toResponseBody())
            }
            response.build()
        }.build()
        try {
            val upstream = OkHttpDataSource.Factory { request ->
                client.newCall(request.newBuilder().tag(MediaCallScope::class.java, MediaCallScope).build())
            }
            val playback = renderedTone(upstream, slice)
            assertTrue("Expected second segment at 1000 Hz; opening is 200 Hz: $playback",
                playback.risingEdges in 999..1001)
            assertEquals(listOf(false, true), attempts)
        } finally {
            client.dispatcher.executorService.shutdown()
            client.connectionPool.evictAll()
        }
    }

    @Test(timeout = 90000)
    fun upgradedPlaybackRendersTheCorrectAudioPastElevenSeconds() {
        assertUpgradedPlayback("")
    }

    @Test(timeout = 90000)
    fun upgradedR2PlaybackRendersTheCorrectAudioPastElevenSeconds() {
        assertUpgradedPlayback("r2:")
    }

    @Test(timeout = 90000)
    fun upgradedR3PlaybackRendersTheCorrectAudioPastElevenSeconds() {
        assertUpgradedPlayback("r3:")
    }

    @Test(timeout = 90000)
    fun upgradedR4PlaybackRendersTheCorrectAudioPastElevenSeconds() {
        assertUpgradedPlayback("r4:")
    }

    @Test(timeout = 90000)
    fun upgradedR5PlaybackRendersTheCorrectAudioPastElevenSeconds() {
        assertUpgradedPlayback("r5:")
    }

    private fun assertUpgradedPlayback(legacyVersion: String) {
        val sampleRate = 8000
        val wav = toneWav { second ->
            when (second) {
                in 0..2 -> 200
                in 3..10 -> 500
                else -> 1000
            }
        }
        val offset = 44 + 11 * sampleRate * 2
        val count = wav.size - offset
        val values = descriptor(listOf(resource(key = "audio:pcm16:8000")))

        // Seed an old disk namespace with opening PCM at the 11-second offset.
        // A cache hit at this offset would bypass the repaired HTTP guard.
        PlaybackMediaCache.configure(mapOf("enabled" to true, "maxBytes" to quota))
        val legacy = SimpleCache(File(context.cacheDir, "videre-playback-v1"),
            LeastRecentlyUsedCacheEvictor(quota), StandaloneDatabaseProvider(context))
        val owner = PlaybackCacheOwner.parse(values)
        val key = "p:${owner.profileKey}:${owner.scope("fixture")}:${legacyVersion}${PlaybackCacheIdentity.digest("audio:pcm16:8000")}"
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            check(request.header("Range") == "bytes=$offset-${wav.lastIndex}")
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(206).message("fixture")
                .header("Content-Range", "bytes 44-${43 + count}/${wav.size}")
                .body(wav.copyOfRange(44, 44 + count).toResponseBody()).build()
        }.build()
        try {
            val writer = CacheDataSource.Factory().setCache(legacy).setCacheKeyFactory { key }
                .setUpstreamDataSourceFactory(OkHttpDataSource.Factory(client))
            assertArrayEquals(wav.copyOfRange(44, 44 + count),
                read(writer, offset = offset.toLong(), length = count.toLong()).bytes)
            assertTrue(legacy.isCached(key, offset.toLong(), count.toLong()))
        } finally {
            legacy.release()
            client.dispatcher.executorService.shutdown()
            client.connectionPool.evictAll()
        }

        val healthy = CountingFactory(mapOf("/videoplayback" to wav))
        val warm = renderedTone(factory(healthy, values))
        val cold = renderedTone(factory(healthy, values + ("profileId" to "fresh-test-profile")))
        Log.i("VidereToneProbe", "legacy cache: $warm")
        Log.i("VidereToneProbe", "fresh profile: $cold")
        assertTrue("Cold control: $cold", cold.playedPastElevenSeconds && cold.risingEdges in 999..1001)
        assertTrue("Legacy cache: $warm; fresh control: $cold",
            warm.playedPastElevenSeconds && warm.risingEdges in 999..1001)
    }

    private data class TonePlayback(val clockMs: List<Long>, val discontinuities: List<String>, val risingEdges: Int) {
        val playedPastElevenSeconds: Boolean get() = discontinuities.isEmpty() &&
            clockMs.any { it in 9000L until 11000L } && clockMs.last() >= 13000 &&
            clockMs.zipWithNext().all { (earlier, later) -> later >= earlier }
    }

    /** Observe the PCM delivered to Media3's AudioTrack sink, before device volume. */
    private fun renderedTone(source: DataSource.Factory, url: String = media): TonePlayback {
        val finished = CountDownLatch(1)
        val error = AtomicReference<PlaybackException>()
        val risingEdges = AtomicInteger()
        val probe = TeeAudioProcessor(object : TeeAudioProcessor.AudioBufferSink {
            private var sample = 0
            private var previous: Short = 0
            override fun flush(sampleRateHz: Int, channelCount: Int, encoding: Int) {
                check(sampleRateHz == 8000 && channelCount == 1 && encoding == C.ENCODING_PCM_16BIT)
            }
            override fun handleBuffer(buffer: ByteBuffer) {
                val pcm = buffer.asReadOnlyBuffer().order(ByteOrder.nativeOrder()).asShortBuffer()
                while (pcm.hasRemaining()) {
                    val value = pcm.get()
                    if (sample in 90000 until 98000 && previous <= 0 && value > 0) risingEdges.incrementAndGet()
                    previous = value
                    sample++
                }
            }
        })
        val renderers = object : DefaultRenderersFactory(context) {
            override fun buildAudioSink(context: Context, enableFloatOutput: Boolean,
                                        enableAudioTrackPlaybackParams: Boolean): AudioSink =
                DefaultAudioSink.Builder(context).setAudioProcessors(arrayOf(probe)).build()
        }
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        lateinit var player: ExoPlayer
        val clock = mutableListOf<Long>()
        val discontinuities = mutableListOf<String>()
        instrumentation.runOnMainSync {
            player = ExoPlayer.Builder(context, renderers).build()
            player.volume = 0f
            player.addListener(object : Player.Listener {
                override fun onPlaybackStateChanged(state: Int) {
                    if (state == Player.STATE_ENDED) {
                        finished.countDown()
                    }
                }
                override fun onPositionDiscontinuity(oldPosition: Player.PositionInfo,
                                                     newPosition: Player.PositionInfo, reason: Int) {
                    discontinuities.add("${oldPosition.positionMs}->${newPosition.positionMs} (reason $reason)")
                }
                override fun onPlayerError(failure: PlaybackException) {
                    error.set(failure)
                    finished.countDown()
                }
            })
            player.setMediaSource(ProgressiveMediaSource.Factory(source).createMediaSource(MediaItem.fromUri(url)))
            player.prepare()
            player.play()
        }
        try {
            val deadline = SystemClock.elapsedRealtime() + 30000
            do {
                instrumentation.runOnMainSync { clock.add(player.currentPosition) }
                assertTrue("Audio did not reach the end", SystemClock.elapsedRealtime() < deadline)
            } while (!finished.await(500, TimeUnit.MILLISECONDS))
            error.get()?.let { throw AssertionError("Playing the tone fixture failed", it) }
            instrumentation.runOnMainSync { clock.add(player.currentPosition) }
            return TonePlayback(clock, discontinuities.toList(), risingEdges.get())
        } finally {
            instrumentation.runOnMainSync { player.release() }
        }
    }

    private fun seedLegacyMusic(values: Map<String, Any>, bytes: ByteArray, complete: Boolean,
                                legacyVersion: String = ""): String {
        val identity = PlaybackCacheIdentity.parse(values, media)
        val rendition = PlaybackCacheIdentity.digest(checkNotNull(identity.persistentRepresentation(media)))
        val owner = identity.owner
        // Disk keys from previous releases deliberately do not use the current writer.
        val key = "p:${owner.profileKey}:${owner.scope(identity.contentId)}:$legacyVersion$rendition"
        PlaybackMediaCache.configure(mapOf("enabled" to true, "maxBytes" to quota))
        val disk = SimpleCache(File(context.cacheDir, "videre-playback-v1"),
            LeastRecentlyUsedCacheEvictor(quota), StandaloneDatabaseProvider(context))
        try {
            val source = CacheDataSource.Factory().setCache(disk).setCacheKeyFactory { key }
                .setUpstreamDataSourceFactory(DataSource.Factory { ByteArrayDataSource(bytes) })
            val count = if (complete) bytes.size else bytes.size / 2
            assertArrayEquals(bytes.copyOf(count),
                read(source, length = if (complete) null else count.toLong()).bytes)
            val metadata = ContentMetadataMutations()
            if (complete) {
                metadata.set("videre.music.owner", owner.catalogKey).set("videre.music.content", identity.contentId)
                    .set("videre.music.title", "Legacy title").set("videre.music.artist", "Artist")
                    .set("videre.music.duration", 45L).set("videre.music.size", bytes.size.toLong())
            } else {
                metadata.set("videre.music.openingOwner", owner.catalogKey)
                    .set("videre.music.openingSize", count.toLong())
            }
            disk.applyContentMetadataMutations(key, metadata)
        } finally {
            disk.release()
        }
        return rendition
    }

    @Test(timeout = 15000)
    fun offlineSongKeepsItsSelectionWhenAGuardedCopyArrives() {
        assertOfflineSongSurvivesUpgrade("")
    }

    @Test(timeout = 15000)
    fun r2OfflineSongIsAvailableOnlyToExplicitSelectionsUntilRefetched() {
        assertOfflineSongSurvivesUpgrade("r2:")
    }

    @Test(timeout = 15000)
    fun r3OfflineSongIsAvailableOnlyToExplicitSelectionsUntilRefetched() {
        assertOfflineSongSurvivesUpgrade("r3:")
    }

    @Test(timeout = 15000)
    fun r4OfflineSongIsAvailableOnlyToExplicitSelectionsUntilRefetched() {
        assertOfflineSongSurvivesUpgrade("r4:")
    }

    @Test(timeout = 15000)
    fun r5OfflineSongIsAvailableOnlyToExplicitSelectionsUntilRefetched() {
        assertOfflineSongSurvivesUpgrade("r5:")
    }

    private fun assertOfflineSongSurvivesUpgrade(legacyVersion: String) {
        val values = songDescriptor()
        val legacyBytes = payload.reversedArray()
        val rendition = seedLegacyMusic(values, legacyBytes, complete = true, legacyVersion = legacyVersion)
        val row = PlaybackMediaCache.cachedMusicSongs(values).single()
        assertEquals(rendition, row["rendition"])
        val selection = cachedSongSelection(values, row)
        val automatic = mapOf("currentRangesOnly" to true)
        assertTrue(PlaybackMediaCache.cachedMusicSongs(values + automatic).isEmpty())
        assertEquals("missing", PlaybackMediaCache.musicOpening(selection + automatic, "fixture"))
        assertEquals("missing", PlaybackMediaCache.musicOpening(values, "fixture"))
        assertEquals("complete", PlaybackMediaCache.musicOpening(selection, "fixture"))
        val (offline, uri) = cachedSongFactory(values, row)
        fun assertOfflineBytes(expected: ByteArray) {
            assertArrayEquals(expected, read(offline, uri).bytes)
            val copy = File(checkNotNull(PlaybackMediaCache.copyCachedMusicSong(selection)))
            try { assertArrayEquals(expected, copy.readBytes()) } finally { copy.delete() }
        }
        assertOfflineBytes(legacyBytes)

        val reader = offline.createDataSource()
        try {
            reader.open(DataSpec(Uri.parse(uri)))
            val upstream = CountingFactory(mapOf("/videoplayback" to payload))
            val current = factory(upstream, values)
            assertArrayEquals(payload, read(current).bytes)
            PlaybackMediaCache.confirmDecodedMusic(current)
            assertEquals(rendition, PlaybackMediaCache.cachedMusicSongs(values).single()["rendition"])
            assertEquals(rendition, PlaybackMediaCache.cachedMusicSongs(values + automatic).single()["rendition"])
            assertEquals("complete", PlaybackMediaCache.musicOpening(selection + automatic, "fixture"))
            assertOfflineBytes(payload)
            assertEquals("inUse", PlaybackMediaCache.removeCachedMusicSong(selection))
        } finally {
            reader.close()
        }
        assertEquals("removed", PlaybackMediaCache.removeCachedMusicSong(selection))
        assertTrue(PlaybackMediaCache.cachedMusicSongs(values).isEmpty())
        assertNull(PlaybackMediaCache.copyCachedMusicSong(selection))
        assertEquals(0L, PlaybackMediaCache.status()["usedBytes"])
    }

    @Test(timeout = 15000)
    fun legacyPartialMusicOpeningMustBeFetchedAgain() {
        val values = songDescriptor()
        val rendition = seedLegacyMusic(values, payload.reversedArray(), complete = false)
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        for (query in listOf(values, values + ("rendition" to rendition))) {
            assertEquals("missing", PlaybackMediaCache.musicOpening(query, "fixture"))
        }
        assertEquals("missing", PlaybackMediaCache.warmMusicOpening(media, values, upstream, cacheOnly = true))
        assertEquals("buffered", PlaybackMediaCache.warmMusicOpening(media, values, upstream))
        assertEquals(payload.size.toLong(), upstream.bytes.get())
        assertArrayEquals(payload, read(factory(upstream, values)).bytes)
    }

    @Test(timeout = 15000)
    fun probeSharesOneFullOpeningWithPlaybackAndReadsAHitOffline() {
        val window = 256 * 1024
        val audio = ByteArray(2 * window) { (it % 251).toByte() }
        val upstream = CountingFactory(mapOf("/videoplayback" to audio))
        val values = songDescriptor(size = audio.size.toLong())
        val first = MusicOpeningSample()
        val warmed = PlaybackMediaCache.warmMusicOpening(media, values, upstream, sample = first)
        assertEquals("buffered", warmed)
        assertArrayEquals(audio.copyOf(64 * 1024), first.result(warmed))
        assertEquals(window.toLong(), upstream.bytes.get())
        assertEquals(1, upstream.opens.get())
        val cached = MusicOpeningSample()
        val offline = DataSource.Factory { error("A cache hit attempted a network open") }
        val hit = PlaybackMediaCache.warmMusicOpening(media, values, offline, sample = cached)
        assertArrayEquals(audio.copyOf(64 * 1024), cached.result(hit))
        assertArrayEquals(audio.copyOf(window), read(factory(upstream, values), length = window.toLong()).bytes)
        assertEquals(1, upstream.opens.get())
        assertTrue(PlaybackMediaCache.cachedMusicSongs(values).isEmpty())
    }

    @Test(timeout = 15000)
    fun probeRejectsATruncatedOpeningEvenAfterReceivingTheSignatureWindow() {
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val values = songDescriptor(size = 512 * 1024L)
        assertThrows(IOException::class.java) {
            PlaybackMediaCache.warmMusicOpening(media, values, upstream, sample = MusicOpeningSample())
        }
        assertEquals("missing", PlaybackMediaCache.musicOpening(values, "fixture"))
        assertTrue(PlaybackMediaCache.cachedMusicSongs(values).isEmpty())
    }

    @Test(timeout = 15000)
    fun musicPreparationFillsOnlyMissingOpeningBytesAndPlaybackReusesThem() {
        val window = 256 * 1024
        val audio = ByteArray(2 * window) { (it % 251).toByte() }
        val upstream = CountingFactory(mapOf("/videoplayback" to audio))
        val values = songDescriptor(size = audio.size.toLong())
        val song = factory(upstream, values)
        // Standby's ordinary player cache has already read some of the start.
        read(song, length = 1024)
        assertEquals("missing", PlaybackMediaCache.warmMusicOpening(media, values, upstream, cacheOnly = true))
        assertEquals(1, upstream.opens.get())
        assertEquals("buffered", PlaybackMediaCache.warmMusicOpening(media, values, upstream))
        assertEquals(window.toLong(), upstream.bytes.get())
        assertEquals("buffered", PlaybackMediaCache.musicOpening(values, "fixture"))
        assertEquals("missing", PlaybackMediaCache.musicOpening(values + ("accountId" to "other"), "fixture"))
        assertTrue(PlaybackMediaCache.cachedMusicSongs(values).isEmpty())

        val refreshed = "$origin/videoplayback?sig=new"
        val fresh = songDescriptor(refreshed, audio.size.toLong()) + ("sessionId" to "next-session")
        val opens = upstream.opens.get()
        assertEquals("buffered", PlaybackMediaCache.warmMusicOpening(refreshed, fresh, upstream))
        val switched = factory(upstream, fresh, refreshed)
        assertArrayEquals(audio.copyOf(window), read(switched, refreshed, length = window.toLong()).bytes)
        assertEquals(opens, upstream.opens.get())

        assertArrayEquals(audio, read(switched, refreshed).bytes)
        assertEquals(audio.size.toLong(), upstream.bytes.get())
        assertTrue(PlaybackMediaCache.cachedMusicSongs(fresh).isEmpty())
        PlaybackMediaCache.confirmDecodedMusic(switched)
        assertEquals("complete", PlaybackMediaCache.musicOpening(fresh, "fixture"))
        assertEquals("fixture", PlaybackMediaCache.cachedMusicSongs(fresh).single()["videoId"])
    }

    @Test(timeout = 15000)
    fun ordinaryTapRequiresMatchingPreferredRenditionAndIntactCurrentSpans() {
        val values = songDescriptor()
        val preference = "a".repeat(64)
        val query = values + mapOf("preference" to preference, "currentRangesOnly" to true)
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val song = mapOf("title" to "Fixture song", "artist" to "Artist", "lengthSeconds" to 45,
            "byteLength" to payload.size, "preference" to preference)
        val preferred = factory(upstream, values + ("musicSong" to song))
        read(preferred, length = 512)
        PlaybackMediaCache.confirmDecodedMusic(preferred)
        assertNull(PlaybackMediaCache.cachedMusicForPlayback(query))
        read(preferred)
        val row = checkNotNull(PlaybackMediaCache.cachedMusicForPlayback(query))
        val (cached, uri) = cachedSongFactory(query, row)
        assertArrayEquals(payload, read(cached, uri).bytes)
        for (mismatch in listOf("accountId" to "other", "profileId" to "other",
            "contentId" to "other", "preference" to "b".repeat(64))) {
            assertNull(PlaybackMediaCache.cachedMusicForPlayback(query + mismatch))
        }
        // New evidence that this format was private or a fallback supersedes
        // the automatic hint without removing the explicitly selectable bytes.
        val explicit = factory(upstream, values)
        read(explicit)
        PlaybackMediaCache.confirmDecodedMusic(explicit)
        assertNull(PlaybackMediaCache.cachedMusicForPlayback(query))
        assertThrows(CachedMusicUnavailable::class.java) { read(cached, uri) }
        assertEquals("fixture", PlaybackMediaCache.cachedMusicSongs(values).single()["videoId"])
    }

    @Test(timeout = 15000)
    fun cancelledMusicPreparationCannotAdvertiseAReadyOpening() {
        val audio = ByteArray(512 * 1024)
        val counted = CountingFactory(mapOf("/videoplayback" to audio))
        val upstream = DataSource.Factory {
            val source = counted.createDataSource()
            object : DataSource by source {
                override fun read(buffer: ByteArray, offset: Int, length: Int): Int =
                    source.read(buffer, offset, minOf(8192, length))
            }
        }
        val values = songDescriptor(size = audio.size.toLong())
        assertThrows(IOException::class.java) {
            PlaybackMediaCache.warmMusicOpening(media, values, upstream) {
                if (counted.bytes.get() > 0) throw IOException("Fixture queue changed")
            }
        }
        assertTrue(counted.bytes.get() in 1L..8192L)
        assertEquals("missing", PlaybackMediaCache.musicOpening(values, "fixture"))
        assertEquals("buffered", PlaybackMediaCache.warmMusicOpening(media, values, upstream))
    }

    @Test(timeout = 15000)
    fun musicPreparationRejectsForeignSourceBeforeReadingBytes() {
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val foreign = "https://other.example/videoplayback"
        assertThrows(IOException::class.java) {
            PlaybackMediaCache.warmMusicOpening(foreign, songDescriptor(foreign), upstream)
        }
        assertEquals(0, upstream.opens.get())
    }

    @Test(timeout = 15000)
    fun onlyCompleteDecoderConfirmedSongsAreListedAndReadCacheOnly() {
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val values = songDescriptor()
        val representation = checkNotNull(PlaybackCacheIdentity.parse(values, media).persistentRepresentation(media))
        val selection = values + ("rendition" to PlaybackCacheIdentity.digest(representation))
        val source = factory(upstream, values)
        val partial = source.createDataSource()
        try {
            partial.open(DataSpec(Uri.parse(media)))
            assertEquals(1024, partial.read(ByteArray(1024), 0, 1024))
        } finally {
            partial.close()
        }
        PlaybackMediaCache.confirmDecodedMusic(source)
        assertTrue(PlaybackMediaCache.cachedMusicSongs(values).isEmpty())
        assertNull(PlaybackMediaCache.copyCachedMusicSong(selection))
        assertArrayEquals(payload, read(source).bytes)

        val rows = PlaybackMediaCache.cachedMusicSongs(values)
        val row = rows.single()
        assertEquals("fixture", row["videoId"])
        assertEquals("Fixture song", row["title"])
        assertEquals("Fixture artist", row["artist"])
        assertEquals(45, row["lengthSeconds"])
        assertEquals(setOf("videoId", "title", "artist", "lengthSeconds", "rendition"), row.keys)

        val (cacheOnly, synthetic) = cachedSongFactory(values, row)
        val networkOpens = upstream.opens.get()
        val used = PlaybackMediaCache.status()["usedBytes"]
        assertArrayEquals(payload, read(cacheOnly, synthetic).bytes)
        assertArrayEquals(payload.copyOfRange(1024, 4096),
            read(cacheOnly, synthetic, offset = 1024, length = 3072).bytes)
        assertEquals(networkOpens, upstream.opens.get())
        assertEquals(used, PlaybackMediaCache.status()["usedBytes"])
        assertThrows(CachedMusicUnavailable::class.java) { read(cacheOnly, media) }

        for ((field, other) in mapOf("profileId" to "another-profile", "accountId" to "another-account",
            "origin" to "https://another.example")) {
            val another = values + (field to other)
            assertTrue(PlaybackMediaCache.cachedMusicSongs(another).isEmpty())
            val (anotherSource, anotherUri) = cachedSongFactory(another, row)
            assertThrows(CachedMusicUnavailable::class.java) { read(anotherSource, anotherUri) }
        }

        val staged = File(checkNotNull(PlaybackMediaCache.copyCachedMusicSong(selection)))
        try {
            assertEquals(context.cacheDir.canonicalFile, staged.canonicalFile.parentFile)
            assertArrayEquals(payload, staged.readBytes())
            assertNull(PlaybackMediaCache.copyCachedMusicSong(selection + ("accountId" to "another-account")))

            PlaybackMediaCache.clear()
            assertTrue(PlaybackMediaCache.cachedMusicSongs(values).isEmpty())
            assertNull(PlaybackMediaCache.copyCachedMusicSong(selection))
            assertArrayEquals(payload, staged.readBytes())
            assertThrows(IOException::class.java) { read(cacheOnly, synthetic) }
            val (stale, staleUri) = cachedSongFactory(values, row)
            assertThrows(CachedMusicUnavailable::class.java) { read(stale, staleUri) }
        } finally {
            staged.delete()
        }
        assertEquals(networkOpens, upstream.opens.get())
    }

    @Test(timeout = 15000)
    fun albumSnapshotUsesCompleteBytesAndStillRevokesProfileReads() {
        val owner = songDescriptor()
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val remote = factory(upstream, owner)
        assertArrayEquals(payload, read(remote).bytes)
        PlaybackMediaCache.confirmDecodedMusic(remote)
        val row = PlaybackMediaCache.cachedMusicSongs(owner).single()
        val selection = cachedSongSelection(owner, row)
        val uri = "videre-cache://music/${row["rendition"]}"
        val snapshot = checkNotNull(PlaybackMediaCache.cachedAlbumSnapshotFactory(context, uri, selection))
        val requests = upstream.opens.get()

        assertNull(PlaybackMediaCache.cachedAlbumSnapshotFactory(context, uri,
            selection + ("profileId" to "different-profile")))
        assertEquals("removed", PlaybackMediaCache.removeCachedMusicSong(selection))
        assertNull(PlaybackMediaCache.cachedAlbumSnapshotFactory(context, uri, selection))
        assertArrayEquals(payload.copyOfRange(100, 2100),
            read(snapshot, uri, offset = 100, length = 2000).bytes)
        assertEquals(requests, upstream.opens.get())
        PlaybackMediaCache.removeProfile(owner["profileId"] as String)
        assertThrows(IOException::class.java) { read(snapshot, uri) }
    }

    @Test(timeout = 15000)
    fun removingCachedSongDeletesOnlyTheSelectedRendition() {
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val values = songDescriptor()
        val original = factory(upstream, values)
        assertArrayEquals(payload, read(original).bytes)
        PlaybackMediaCache.confirmDecodedMusic(original)
        val row = PlaybackMediaCache.cachedMusicSongs(values).single()
        val selection = cachedSongSelection(values, row)
        val (removed, removedUri) = cachedSongFactory(values, row)
        val lateProof = factory(upstream, values)
        assertArrayEquals(payload, read(lateProof).bytes)

        val otherAccount = values + ("accountId" to "another-account")
        for (other in listOf(songDescriptor(itag = "141"), songDescriptor(id = "unrelated"), otherAccount)) {
            val source = factory(upstream, other)
            assertArrayEquals(payload, read(source).bytes)
            PlaybackMediaCache.confirmDecodedMusic(source)
        }

        val (unrelated, unrelatedUri) = cachedSongFactory(otherAccount, row)
        val unrelatedReader = unrelated.createDataSource()
        try {
            unrelatedReader.open(DataSpec(Uri.parse(unrelatedUri)))
            assertEquals("removed", PlaybackMediaCache.removeCachedMusicSong(selection))
            assertEquals("missing", PlaybackMediaCache.removeCachedMusicSong(selection))
            val sample = ByteArray(1024)
            assertEquals(sample.size, unrelatedReader.read(sample, 0, sample.size))
            assertArrayEquals(payload.copyOf(sample.size), sample)
        } finally {
            unrelatedReader.close()
        }

        assertEquals(payload.size.toLong() * 3, PlaybackMediaCache.status()["usedBytes"])
        assertThrows(CachedMusicUnavailable::class.java) { read(removed, removedUri) }
        val remaining = PlaybackMediaCache.cachedMusicSongs(values)
        assertEquals(setOf("fixture", "unrelated"), remaining.map { it["videoId"] }.toSet())
        assertNotEquals(row["rendition"], remaining.single { it["videoId"] == "fixture" }["rendition"])
        val opens = upstream.opens.get()
        for (remainingRow in remaining) {
            val (source, uri) = cachedSongFactory(values, remainingRow)
            assertArrayEquals(payload, read(source, uri).bytes)
        }
        assertEquals(opens, upstream.opens.get())

        // Late confirmation must not advertise a later non-Music cache fill.
        val unconfirmed = factory(upstream, values - "musicSong")
        assertArrayEquals(payload, read(unconfirmed).bytes)
        PlaybackMediaCache.confirmDecodedMusic(lateProof)
        assertThrows(CachedMusicUnavailable::class.java) { read(removed, removedUri) }
    }

    @Test(timeout = 15000)
    fun removingCachedSongProtectsActiveCacheReadersAndLeavesAnActiveDownloadReadable() {
        val profile = "cache-removal-${UUID.randomUUID()}"
        val values = songDescriptor() + ("profileId" to profile)
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val stream = factory(upstream, values)
        assertArrayEquals(payload, read(stream).bytes)
        PlaybackMediaCache.confirmDecodedMusic(stream)
        val row = PlaybackMediaCache.cachedMusicSongs(values).single()
        val selection = cachedSongSelection(values, row)
        val (cached, cachedUri) = cachedSongFactory(values, row)

        for ((source, uri) in listOf(cached to cachedUri, stream to media)) {
            val reader = source.createDataSource()
            try {
                reader.open(DataSpec(Uri.parse(uri)))
                assertEquals("inUse", PlaybackMediaCache.removeCachedMusicSong(selection))
                val sample = ByteArray(1024)
                assertEquals(sample.size, reader.read(sample, 0, sample.size))
                assertArrayEquals(payload.copyOf(sample.size), sample)
            } finally {
                reader.close()
            }
        }

        val savedBytes = payload.reversedArray()
        val digest = MessageDigest.getInstance("SHA-256").digest(savedBytes).joinToString("") { "%02x".format(it) }
        val owner = File(context.applicationInfo.dataDir, "app_flutter/downloads/profiles/$profile")
        check(owner.mkdirs())
        val file = File(owner, "fixture.webm")
        try {
            file.writeBytes(savedBytes)
            val uri = Uri.fromFile(file).toString()
            val download = mapOf("uri" to uri, "remoteUri" to media,
                "byteLength" to savedBytes.size.toLong(), "sha256" to digest)
            val source = factory(upstream, values + ("download" to download), uri)
            val reader = source.createDataSource()
            try {
                reader.open(DataSpec(Uri.parse(uri)))
                assertEquals("removed", PlaybackMediaCache.removeCachedMusicSong(selection))
                val sample = ByteArray(1024)
                assertEquals(sample.size, reader.read(sample, 0, sample.size))
                assertArrayEquals(savedBytes.copyOf(sample.size), sample)
            } finally {
                reader.close()
            }
            assertArrayEquals(savedBytes, read(source, uri).bytes)
        } finally {
            file.delete()
            owner.delete()
        }
        assertTrue(PlaybackMediaCache.cachedMusicSongs(values).isEmpty())
        assertEquals(0L, PlaybackMediaCache.status()["usedBytes"])
        assertEquals(1, upstream.opens.get())
    }

    @Test(timeout = 15000)
    fun completeCacheNeedsDecoderProofAndMatchingRepresentationLength() {
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val valid = songDescriptor()
        val unconfirmed = factory(upstream, valid)
        assertArrayEquals(payload, read(unconfirmed).bytes)
        assertTrue(PlaybackMediaCache.cachedMusicSongs(valid).isEmpty())

        val wrongSize = songDescriptor(size = payload.size.toLong() + 1, id = "wrong-size")
        val short = factory(upstream, wrongSize)
        assertArrayEquals(payload, read(short).bytes)
        PlaybackMediaCache.confirmDecodedMusic(short)
        assertTrue(PlaybackMediaCache.cachedMusicSongs(wrongSize).isEmpty())

        PlaybackMediaCache.confirmDecodedMusic(unconfirmed)
        assertEquals("fixture", PlaybackMediaCache.cachedMusicSongs(valid).single()["videoId"])
        PlaybackMediaCache.configure(mapOf("enabled" to false, "maxBytes" to quota))
        assertTrue(PlaybackMediaCache.cachedMusicSongs(valid).isEmpty())
    }

    @Test(timeout = 15000)
    fun companionSourcesBypassExistingAndNewBytesAndFollowAccountRevocation() {
        val (gateway, marker) = gatewayFixture(origin)
        val extraOrigin = "https://media.example"
        val child = "$extraOrigin/videoplayback"
        val policy = mapOf("origin" to origin, "origins" to listOf(extraOrigin), "gatewayContext" to marker)
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val cache = descriptor() + ("gatewayContext" to marker)
        // An earlier strict source has populated this selected-host URL.
        read(factory(upstream, cache))
        val delegated = PlaybackMediaCache.factory(context, upstream, media, cache,
            PlaybackCacheRequest.PROGRESSIVE, policy)
        val directLive = PlaybackMediaCache.factory(context, upstream, child, null,
            PlaybackCacheRequest.ADAPTIVE_MEDIA, policy)
        assertArrayEquals(payload, read(delegated).bytes)
        assertArrayEquals(payload, read(delegated, child).bytes)
        assertArrayEquals(payload, read(directLive, child).bytes)
        assertEquals(4, upstream.opens.get())
        assertEquals(payload.size.toLong(), PlaybackMediaCache.status()["usedBytes"])
        assertThrows(IOException::class.java) { read(directLive, "file:///fixture") }
        assertThrows(IOException::class.java) { read(delegated, "https://other.example/videoplayback") }
        PlaybackMediaCache.revokeAccount(gateway.key)
        assertThrows(IOException::class.java) { read(directLive, child) }
        assertThrows(IOException::class.java) { read(delegated, media) }
        assertEquals(4, upstream.opens.get())
        // A stale source map delivered *after* the account-epoch change must
        // not create a new companion factory once the grant has been removed.
        ProxyDataSource.setMediaCompanionOrigins(policy + ("origins" to emptyList<String>()))
        assertThrows(IOException::class.java) {
            PlaybackMediaCache.factory(context, upstream, child, null, PlaybackCacheRequest.ADAPTIVE_MEDIA, policy)
        }
        assertThrows(IOException::class.java) { ProxyDataSource.factory(null, null, child, policy) }
        assertArrayEquals(payload, read(factory(upstream, cache)).bytes)
    }

    @Test(timeout = 15000)
    fun refreshedSignedUrlReusesBytesWithoutRestoringOldRedirect() {
        val staleRedirect = "$origin/redirected-media?signature=expired"
        val upstream = CountingFactory(mapOf("/videoplayback" to payload), staleRedirect)
        read(factory(upstream))
        val fresh = "$origin/videoplayback?sig=fresh"
        val refreshed = factory(upstream,
            descriptor(listOf(resource(fresh)), session = "fresh-session"), fresh)
        val result = read(refreshed, fresh)
        assertArrayEquals(payload, result.bytes)
        assertEquals(Uri.parse(fresh), result.uri)
        assertEquals("URL refresh fetched an already cached representation", 1, upstream.opens.get())
    }

    @Test(timeout = 15000)
    fun namespacesAndSessionOnlySourcesCannotReuseOtherOwnersBytes() {
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        read(factory(upstream))
        read(factory(upstream, descriptor(profile = "other-person")))
        read(factory(upstream, descriptor(account = "other-account")))
        read(factory(upstream, descriptor(listOf(resource(persistent = false)))))
        read(factory(upstream, descriptor(listOf(resource(persistent = false)), session = "other-session")))
        assertEquals(5, upstream.opens.get())
        assertEquals(payload.size.toLong() * 5, upstream.bytes.get())
    }

    @Test(timeout = 15000)
    fun deletingAnInactiveProfileLeavesOtherProfilesOpenPlaybackAndBytesIntact() {
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val profileA = factory(upstream, descriptor(profile = "person-a"))
        val profileB = factory(upstream, descriptor(profile = "person-b"))
        read(profileA)
        read(profileB)
        assertEquals(payload.size.toLong() * 2, PlaybackMediaCache.status()["usedBytes"])

        val openB = profileB.createDataSource()
        openB.open(DataSpec.Builder().setUri(media).build())
        try {
            PlaybackMediaCache.removeProfile("person-a")
            assertEquals(payload.size.toLong(), PlaybackMediaCache.status()["usedBytes"])
            assertThrows(IOException::class.java) { read(profileA) }
            val prefix = ByteArray(32)
            assertEquals(prefix.size, openB.read(prefix, 0, prefix.size))
            assertArrayEquals(payload.copyOfRange(0, prefix.size), prefix)
            assertEquals(2, upstream.opens.get())

            assertThrows(IllegalStateException::class.java) {
                PlaybackMediaCache.removeProfile("person-b")
            }
            val continuation = ByteArray(32)
            assertEquals(continuation.size, openB.read(continuation, 0, continuation.size))
            assertArrayEquals(payload.copyOfRange(32, 64), continuation)
            assertEquals(payload.size.toLong(), PlaybackMediaCache.status()["usedBytes"])

            assertArrayEquals(payload,
                read(factory(upstream, descriptor(profile = "person-a"))).bytes)
            assertEquals("Deleted profile A must refill its own bytes", 3, upstream.opens.get())
            assertArrayEquals(payload, read(profileB).bytes)
            assertEquals("Profile B must keep its cached bytes", 3, upstream.opens.get())
        } finally {
            openB.close()
        }
    }

    @Test(timeout = 15000)
    fun adaptiveMediaKeepsSeparateSpansWhileManifestsAndUnknownChildrenBypass() {
        val manifest = "$origin/opaque-document?sig=manifest"
        val audio = "$origin/audio"
        val video = "$origin/video"
        val child = "$origin/opaque-child?sig=child"
        val audioBytes = byteArrayOf(1, 2, 3, 4)
        val videoBytes = byteArrayOf(9, 8, 7, 6)
        val upstream = CountingFactory(mapOf("/opaque-document" to byteArrayOf(0),
            "/audio" to audioBytes, "/video" to videoBytes, "/opaque-child" to byteArrayOf(5)))
        val values = descriptor(listOf(resource(manifest, manifest = true),
            resource(audio, "audio:140:4:100"), resource(video, "video:137:4:100")))
        val cached = factory(upstream, values, manifest, manifest = true)
        repeat(2) {
            assertArrayEquals(audioBytes, read(cached, audio).bytes)
            assertArrayEquals(videoBytes, read(cached, video).bytes)
            read(cached, manifest)
            read(cached, child)
        }
        assertEquals(6, upstream.opens.get())
        assertEquals(8L, PlaybackMediaCache.status()["usedBytes"])
    }

    @Test(timeout = 15000)
    fun typedAdaptiveChildrenCacheDistinctRangesWithinTheirSessionAndOwner() {
        val manifest = "$origin/opaque-playlist"
        val audio = "$origin/segment/audio?part=1"
        val video = "$origin/segment/video?part=1"
        val otherBytes = payload.reversedArray()
        val upstream = CountingFactory(mapOf("/segment/audio" to payload, "/segment/video" to otherBytes))
        val resources = listOf(resource(manifest, manifest = true))
        fun media(profile: String = "test-person", session: String = "test-session") =
            PlaybackMediaCache.factory(context, upstream, manifest,
                descriptor(resources, profile = profile, session = session), PlaybackCacheRequest.ADAPTIVE_MEDIA)
        val cached = media()
        assertArrayEquals(payload, read(cached, audio).bytes)
        assertArrayEquals(otherBytes, read(cached, video).bytes)
        assertArrayEquals(payload.copyOfRange(1024, 4096), read(cached, audio, 1024, 3072).bytes)
        assertEquals("A repeated segment range fetched upstream bytes", 2, upstream.opens.get())
        assertEquals(payload.size.toLong() * 2, upstream.bytes.get())
        read(cached, "$origin/segment/audio?part=2")
        read(media(session = "next-session"), audio)
        read(media(profile = "other-person"), audio)
        assertEquals("Child URI, session and profile identities must remain distinct", 5, upstream.opens.get())
        assertEquals(payload.size.toLong() * 5, PlaybackMediaCache.status()["usedBytes"])
    }

    @Test(timeout = 15000)
    fun consecutivePathAddressedAudioSegmentsRenderDistinctCachedBytes() {
        val manifest = "$origin/audio.mpd"
        val first = "/videoplayback/itag/140/mime/audio/mp4/sq/1"
        val second = "/videoplayback/itag/140/mime/audio/mp4/sq/2"
        val opening = byteArrayOf(0, 1, 2, 3)
        val following = byteArrayOf(4, 5, 6, 7)
        val upstream = CountingFactory(mapOf(first to opening, second to following))
        val segments = listOf(resource(manifest, manifest = true), resource(origin + first), resource(origin + second))
        val cached = PlaybackMediaCache.factory(context, upstream, manifest, descriptor(segments),
            PlaybackCacheRequest.ADAPTIVE_MEDIA)
        repeat(2) {
            assertArrayEquals(opening, read(cached, origin + first).bytes)
            assertArrayEquals("The next audio segment replayed the opening bytes",
                following, read(cached, origin + second).bytes)
        }
        assertEquals("Each segment should be fetched once", 2, upstream.opens.get())
    }

    @Test(timeout = 15000)
    fun typedManifestsAndEncryptionKeysNeverReadOrWriteCachedBytes() {
        val manifest = "$origin/opaque-playlist"
        val key = "$origin/opaque-key"
        val knownManifest = "$origin/other-playlist"
        val previousKey = byteArrayOf(1, 2, 3, 4)
        val currentKey = byteArrayOf(9, 8, 7, 6)
        val bytes = mutableMapOf("/opaque-playlist" to byteArrayOf(0),
            "/opaque-key" to previousKey, "/other-playlist" to byteArrayOf(5))
        val upstream = CountingFactory(bytes)
        val values = descriptor(listOf(resource(manifest, manifest = true),
            resource(key, "mapped-resource"), resource(knownManifest, manifest = true)))
        val media = PlaybackMediaCache.factory(context, upstream, manifest, values, PlaybackCacheRequest.ADAPTIVE_MEDIA)
        // Even an existing same-URI cache entry must not supply an HLS key.
        assertArrayEquals(previousKey, read(media, key).bytes)
        bytes["/opaque-key"] = currentKey
        val keys = PlaybackMediaCache.factory(context, upstream, manifest, values,
            PlaybackMediaCache.requestForMedia3DataType(C.DATA_TYPE_DRM))
        val playlists = PlaybackMediaCache.factory(context, upstream, manifest, values,
            PlaybackMediaCache.requestForMedia3DataType(C.DATA_TYPE_MANIFEST))
        repeat(2) {
            assertArrayEquals(currentKey, read(keys, key).bytes)
            read(playlists, manifest)
            // A descriptor-marked manifest remains excluded even if a caller
            // accidentally classifies that URL as a media request.
            read(media, knownManifest)
        }
        assertEquals(7, upstream.opens.get())
        assertEquals(previousKey.size.toLong(), PlaybackMediaCache.status()["usedBytes"])
    }

    @Test(timeout = 15000)
    fun typedChildHitsStillRejectStaleProxyEpochBeforeAnyUpstreamRead() {
        val manifest = "$origin/opaque-playlist"
        val child = "$origin/opaque-child"
        val upstream = CountingFactory(mapOf("/opaque-child" to payload))
        val values = descriptor(listOf(resource(manifest, manifest = true)))
        val cached = PlaybackMediaCache.factory(context, upstream, manifest, values, PlaybackCacheRequest.ADAPTIVE_MEDIA)
        read(cached, child)
        val reader = cached.createDataSource().also { it.open(DataSpec.Builder().setUri(child).build()) }
        try {
            ProxyDataSource.configure(ProxyPolicy(enabled = true, port = 19050).toMap())
            assertThrows(IOException::class.java) { reader.read(ByteArray(16), 0, 16) }
            assertThrows(IOException::class.java) { read(cached, child) }
            assertEquals(1, upstream.opens.get())
            assertEquals(payload.size.toLong(), upstream.bytes.get())
        } finally { reader.close() }
    }

    @Test(timeout = 20000)
    fun typedChildHitsStillRejectRevokedAccountBeforeAnyUpstreamRead() {
        val manifest = "$origin/opaque-playlist"
        val child = "$origin/opaque-child"
        val (gateway, marker) = gatewayFixture(origin)
        val upstream = CountingFactory(mapOf("/opaque-child" to payload))
        val values = descriptor(listOf(resource(manifest, manifest = true)), account = gateway.key) +
            mapOf("gatewayContext" to marker)
        var reader: DataSource? = null
        try {
            val cached = PlaybackMediaCache.factory(context, upstream, manifest, values, PlaybackCacheRequest.ADAPTIVE_MEDIA)
            read(cached, child)
            val active = cached.createDataSource().also { it.open(DataSpec.Builder().setUri(child).build()) }
            reader = active
            GatewaySessions.signOut(gateway)
            assertThrows(GatewayAuthenticationRequired::class.java) { active.read(ByteArray(16), 0, 16) }
            assertThrows(GatewayAuthenticationRequired::class.java) { read(cached, child) }
            assertEquals(1, upstream.opens.get())
        } finally {
            reader?.close()
            removeGatewayFixture(gateway)
        }
    }

    @Test(timeout = 15000)
    fun liveSourcesWithoutCacheIdentityKeepTypedMediaUncached() {
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val live = PlaybackMediaCache.factory(context, upstream, media, null, PlaybackCacheRequest.ADAPTIVE_MEDIA)
        repeat(2) { assertArrayEquals(payload, read(live).bytes) }
        assertEquals(2, upstream.opens.get())
        assertEquals(0L, PlaybackMediaCache.status()["usedBytes"])
    }

    @Test(timeout = 15000)
    fun unclassifiedAdaptiveChildrenKeepTheConservativeBypass() {
        val manifest = "$origin/opaque-playlist"
        val child = "$origin/opaque-child"
        val upstream = CountingFactory(mapOf("/opaque-child" to payload))
        val values = descriptor(listOf(resource(manifest, manifest = true)))
        for (unclassified in listOf(values - "adaptiveVod", values + ("adaptiveVod" to false),
            values + ("adaptiveVod" to null))) {
            val source = PlaybackMediaCache.factory(context, upstream, manifest, unclassified, PlaybackCacheRequest.ADAPTIVE_MEDIA)
            repeat(2) { assertArrayEquals(payload, read(source, child).bytes) }
        }
        assertEquals(6, upstream.opens.get())
        assertEquals(0L, PlaybackMediaCache.status()["usedBytes"])
    }

    @Test(timeout = 15000)
    fun failedCacheInitializationKeepsTypedChildrenOnTheirAdmittedUpstream() {
        val manifest = "$origin/opaque-playlist"
        val child = "$origin/opaque-child"
        val upstream = CountingFactory(mapOf("/opaque-child" to payload))
        val values = descriptor(listOf(resource(manifest, manifest = true)))
        // The isolated test cache is released before temporarily making its
        // directory unavailable; neither production storage nor downloads are touched.
        PlaybackMediaCache.configure(mapOf("enabled" to true, "maxBytes" to quota))
        val directory = File(context.cacheDir, "videre-playback-v1")
        val backup = File(context.cacheDir, "cache-fixture-${UUID.randomUUID()}")
        assertTrue(directory.renameTo(backup))
        try {
            directory.writeText("fixture directory unavailable")
            val cached = PlaybackMediaCache.factory(context, upstream, manifest, values, PlaybackCacheRequest.ADAPTIVE_MEDIA)
            assertArrayEquals(payload.copyOfRange(1024, 4096), read(cached, child, 1024, 3072).bytes)
            assertEquals(1, upstream.opens.get())
            assertThrows(IOException::class.java) { read(cached, "https://www.youtube.com/opaque-child") }
            assertThrows(IOException::class.java) { read(cached, "https://foreign.example/opaque-child") }
            ProxyDataSource.configure(ProxyPolicy(enabled = true, port = 19050).toMap())
            assertThrows(IOException::class.java) { read(cached, child) }
            assertEquals("Disk fallback must not bypass destination or session admission", 1, upstream.opens.get())
        } finally {
            assertTrue(directory.delete())
            assertTrue(backup.renameTo(directory))
        }
    }

    @Test(timeout = 15000)
    fun staleFactoriesAndOpenReadersFailAfterContextInvalidation() {
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val cached = factory(upstream)
        read(cached)
        val open = cached.createDataSource()
        open.open(DataSpec.Builder().setUri(media).build())
        try {
            PlaybackMediaCache.invalidate()
            assertThrows(IOException::class.java) { open.read(ByteArray(8), 0, 8) }
            assertThrows(IOException::class.java) { read(cached) }
            assertEquals(1, upstream.opens.get())
            assertArrayEquals(payload, read(factory(upstream)).bytes)
            assertEquals(1, upstream.opens.get())
        } finally {
            open.close()
        }
    }

    @Test(timeout = 15000)
    fun cacheTransitionRejectsNewSourcesUntilReaderCloseAndReleaseComplete() {
        val enteredClose = CountDownLatch(1)
        val releaseClose = CountDownLatch(1)
        val blockFirstClose = AtomicBoolean(true)
        val counted = CountingFactory(mapOf("/videoplayback" to payload))
        val upstream = DataSource.Factory {
            val delegate = counted.createDataSource()
            object : DataSource by delegate {
                override fun close() {
                    if (blockFirstClose.compareAndSet(true, false)) {
                        enteredClose.countDown()
                        if (!releaseClose.await(10, TimeUnit.SECONDS)) {
                            throw IOException("Fixture close was not released")
                        }
                    }
                    delegate.close()
                }
            }
        }
        val existing = factory(upstream)
        val active = existing.createDataSource()
        val unopened = existing.createDataSource()
        val worker = Executors.newSingleThreadExecutor()
        try {
            active.open(DataSpec.Builder().setUri(media).build())
            assertEquals(32, active.read(ByteArray(32), 0, 32))
            val transition = worker.submit {
                PlaybackMediaCache.configure(mapOf("enabled" to true, "maxBytes" to quota * 2))
            }
            assertTrue("Transition did not reach the held source close",
                enteredClose.await(5, TimeUnit.SECONDS))
            assertThrows(IOException::class.java) { factory(upstream) }
            assertThrows(IOException::class.java) {
                unopened.open(DataSpec.Builder().setUri(media).build())
            }
            assertEquals("A transition admitted a new upstream reader", 1, counted.opens.get())

            releaseClose.countDown()
            transition.get(5, TimeUnit.SECONDS)
            assertEquals(quota * 2, PlaybackMediaCache.status()["maxBytes"])
            assertArrayEquals(payload, read(factory(upstream)).bytes)
        } finally {
            releaseClose.countDown()
            worker.shutdown()
            assertTrue("Cache transition worker did not terminate", worker.awaitTermination(5, TimeUnit.SECONDS))
            active.close()
            unopened.close()
        }
    }

    @Test(timeout = 20000)
    fun revokedNerdVpnKeyBlocksCachedBytesWithoutInterruptingPublicPlayback() {
        val nerdOrigin = "https://invidious.nerdvpn.de"
        val (gateway, marker) = gatewayFixture(nerdOrigin)
        val nerdMedia = "$nerdOrigin/videoplayback?sig=fixture-only"
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val protectedValues = descriptor(listOf(resource(nerdMedia)), account = gateway.key) +
            mapOf("origin" to nerdOrigin, "gatewayContext" to marker)
        var protectedReader: DataSource? = null
        var publicReader: DataSource? = null
        try {
            NerdVpnAccess.setKey(gateway, "nvpn_" + "A".repeat(32))
            assertEquals("ready", NerdVpnAccess.status(gateway)["state"])
            val protectedCache = factory(upstream, protectedValues, nerdMedia)
            val publicCache = factory(upstream)
            assertArrayEquals(payload, read(protectedCache, nerdMedia).bytes)
            assertArrayEquals(payload, read(publicCache).bytes)
            val activeProtected = protectedCache.createDataSource().also {
                it.open(DataSpec.Builder().setUri(nerdMedia).build())
            }
            protectedReader = activeProtected
            val activePublic = publicCache.createDataSource().also {
                it.open(DataSpec.Builder().setUri(media).build())
            }
            publicReader = activePublic
            assertEquals(2, upstream.opens.get())

            NerdVpnAccess.clear(gateway)
            assertThrows(IOException::class.java) { activeProtected.read(ByteArray(8), 0, 8) }
            assertThrows(IOException::class.java) { read(protectedCache, nerdMedia) }
            assertThrows(NerdVpnAccessRequired::class.java) {
                factory(upstream, protectedValues, nerdMedia)
            }
            val prefix = ByteArray(32)
            assertEquals(prefix.size, activePublic.read(prefix, 0, prefix.size))
            assertArrayEquals(payload.copyOfRange(0, prefix.size), prefix)
            assertArrayEquals(payload, read(publicCache).bytes)
            assertEquals("Revocation performed an upstream read or disturbed public bytes", 2, upstream.opens.get())
        } finally {
            protectedReader?.close()
            publicReader?.close()
            NerdVpnAccess.clear(gateway)
            assertTrue(context.getSharedPreferences(NERDVPN_PREFERENCES, Context.MODE_PRIVATE)
                .edit().remove("account_${gateway.key}").commit())
            removeGatewayFixture(gateway)
        }
    }

    @Test(timeout = 20000)
    fun changedGatewaySessionRevisionRejectsCachedReaderAndFactoryWithoutFetching() {
        val (gateway, marker) = gatewayFixture(origin)
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val values = descriptor(account = gateway.key) + mapOf("gatewayContext" to marker)
        var reader: DataSource? = null
        try {
            assertEquals(0L, GatewaySessions.cacheAdmissionRevision(gateway))
            val cached = factory(upstream, values)
            assertArrayEquals(payload, read(cached).bytes)
            val activeReader = cached.createDataSource().also {
                it.open(DataSpec.Builder().setUri(media).build())
            }
            reader = activeReader
            GatewaySessions.signOut(gateway)
            assertEquals(1L, GatewaySessions.cacheAdmissionRevision(gateway))
            assertThrows(GatewayAuthenticationRequired::class.java) { activeReader.read(ByteArray(8), 0, 8) }
            assertThrows(GatewayAuthenticationRequired::class.java) { read(cached) }
            assertEquals("Stale authenticated cache access fetched upstream bytes", 1, upstream.opens.get())
            assertEquals(payload.size.toLong(), upstream.bytes.get())
        } finally {
            reader?.close()
            removeGatewayFixture(gateway)
        }
    }

    @Test(timeout = 15000)
    fun invalidDestinationIsRejectedBeforeAnUpstreamOpenEvenWhenBytesExist() {
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        val cached = factory(upstream)
        read(cached)
        for (url in listOf("https://www.youtube.com/videoplayback", "https://rr1.googlevideo.com/videoplayback",
            "https://foreign.example/videoplayback", "http://instance.example/videoplayback")) {
            assertThrows(IOException::class.java) { read(cached, url) }
        }
        assertEquals(1, upstream.opens.get())
    }

    @Test(timeout = 15000)
    fun disablingAndClearingCachePreservePolicyAndReportActualUsage() {
        val upstream = CountingFactory(mapOf("/videoplayback" to payload))
        read(factory(upstream))
        PlaybackMediaCache.configure(mapOf("enabled" to false, "maxBytes" to quota))
        val disabled = factory(upstream)
        read(disabled)
        read(disabled)
        assertEquals(3, upstream.opens.get())
        assertEquals(false, PlaybackMediaCache.status()["enabled"])
        PlaybackMediaCache.clear()
        assertEquals(0L, PlaybackMediaCache.status()["usedBytes"])
        PlaybackMediaCache.configure(mapOf("enabled" to true, "maxBytes" to quota))
        read(factory(upstream))
        assertEquals(4, upstream.opens.get())
        assertEquals(payload.size.toLong(), PlaybackMediaCache.status()["usedBytes"])
    }

    @Test(timeout = 60000)
    fun lruEvictionRespectsTheConfiguredProductionQuota() {
        val size = 40L * 1024 * 1024
        val upstream = PatternFactory(size)
        val first = "$origin/large-first"
        val second = "$origin/large-second"
        val opening = songDescriptor(size = size)
        assertEquals("buffered", PlaybackMediaCache.warmMusicOpening(media, opening, upstream))
        val cached = factory(upstream, descriptor(listOf(resource(first, "first:40MiB"),
            resource(second, "second:40MiB"))), first)
        assertEquals(size, drain(cached, first))
        assertEquals(size, drain(cached, second))
        assertEquals("missing", PlaybackMediaCache.musicOpening(opening, "fixture"))
        val beforeProbe = upstream.opens.get()
        assertEquals("missing", PlaybackMediaCache.warmMusicOpening(media, opening, upstream, cacheOnly = true))
        assertEquals(beforeProbe, upstream.opens.get())
        assertTrue((PlaybackMediaCache.status()["usedBytes"] as Long) <= quota)
        val opens = upstream.opens.get()
        read(cached, second, length = 1024)
        assertEquals("The newest entry should remain cached", opens, upstream.opens.get())
        read(cached, first, length = 1024)
        assertTrue("The oldest span should require an upstream read", upstream.opens.get() > opens)
        assertTrue((PlaybackMediaCache.status()["usedBytes"] as Long) <= quota)
    }

    @Test(timeout = 60000)
    fun partiallyEvictedSongDisappearsAndItsOldSelectionFailsClosed() {
        val size = 40L * 1024 * 1024
        val upstream = PatternFactory(size)
        val first = "$origin/cached-song"
        val second = "$origin/uncataloged-media"
        val values = songDescriptor(first, size)
        val song = factory(upstream, values, first)
        assertEquals(size, drain(song, first))
        PlaybackMediaCache.confirmDecodedMusic(song)
        val (cacheOnly, synthetic) = cachedSongFactory(values, PlaybackMediaCache.cachedMusicSongs(values).single())
        assertEquals(1024, read(cacheOnly, synthetic, length = 1024).bytes.size)

        val uncataloged = factory(upstream, descriptor(listOf(resource(second, "eviction-fixture"))), second)
        assertEquals(size, drain(uncataloged, second))
        val opens = upstream.opens.get()
        assertTrue(PlaybackMediaCache.cachedMusicSongs(values).isEmpty())
        assertThrows(CachedMusicUnavailable::class.java) { read(cacheOnly, synthetic, length = 1024) }
        assertNull(PlaybackMediaCache.copyCachedMusicSong(
            values + ("rendition" to synthetic.substringAfterLast('/'))))
        assertEquals(opens, upstream.opens.get())
    }

    private fun gatewayFixture(origin: String): Pair<GatewayContext, String> {
        // Fresh fixture-only v5-shaped identity; no existing browser/account slot is used.
        val key = UUID.randomUUID().toString().replaceRange(14, 15, "5")
        val marker = "v1.$key.${origin.encodeUtf8().base64Url()}"
        return GatewayContext.parse(marker) to marker
    }

    private fun removeGatewayFixture(gateway: GatewayContext) {
        val edit = context.getSharedPreferences("videre_gateway_sessions", Context.MODE_PRIVATE).edit()
        for (field in listOf("origin", "expired", "profile", "cancelledRevision", "pending", "pendingProfile", "revision")) {
            edit.remove("${field}_${gateway.key}")
        }
        assertTrue(edit.commit())
    }

    private class CountingFactory(private val resources: Map<String, ByteArray>,
                                  private val redirectedUri: String? = null) : DataSource.Factory {
        val opens = AtomicInteger()
        val bytes = AtomicLong()
        override fun createDataSource(): DataSource = object : DataSource {
            private var delegate: ByteArrayDataSource? = null
            override fun open(dataSpec: DataSpec): Long {
                opens.incrementAndGet()
                val data = resources[dataSpec.uri.path] ?: throw IOException("Unknown fixture")
                return ByteArrayDataSource(data).also { delegate = it }.open(dataSpec)
            }
            override fun read(buffer: ByteArray, offset: Int, length: Int): Int =
                checkNotNull(delegate).read(buffer, offset, length).also {
                    if (it > 0) bytes.addAndGet(it.toLong())
                }
            override fun getUri(): Uri? = redirectedUri?.let(Uri::parse) ?: delegate?.uri
            override fun getResponseHeaders(): Map<String, List<String>> = emptyMap()
            override fun addTransferListener(transferListener: TransferListener) = Unit
            override fun close() { delegate?.close(); delegate = null }
        }
    }

    /** Generates a large deterministic fixture without retaining it in the test heap. */
    private class PatternFactory(private val size: Long) : DataSource.Factory {
        val opens = AtomicInteger()
        override fun createDataSource(): DataSource = object : DataSource {
            private var position = 0L
            private var remaining = 0L
            private var currentUri: Uri? = null
            override fun open(dataSpec: DataSpec): Long {
                opens.incrementAndGet()
                currentUri = dataSpec.uri
                position = dataSpec.position
                if (position > size) throw IOException("Fixture range outside content")
                remaining = if (dataSpec.length == C.LENGTH_UNSET.toLong()) size - position
                    else minOf(dataSpec.length, size - position)
                return remaining
            }
            override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                if (length == 0) return 0
                if (remaining == 0L) return C.RESULT_END_OF_INPUT
                val count = minOf(length.toLong(), remaining).toInt()
                repeat(count) { buffer[offset + it] = ((position + it) % 251).toByte() }
                position += count
                remaining -= count
                return count
            }
            override fun getUri(): Uri? = currentUri
            override fun getResponseHeaders(): Map<String, List<String>> = emptyMap()
            override fun addTransferListener(transferListener: TransferListener) = Unit
            override fun close() { currentUri = null }
        }
    }
}
