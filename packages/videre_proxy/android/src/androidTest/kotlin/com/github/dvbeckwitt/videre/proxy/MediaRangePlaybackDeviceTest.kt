package com.github.dvbeckwitt.videre.proxy

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.test.ext.junit.runners.AndroidJUnit4
import java.io.ByteArrayOutputStream
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class MediaRangePlaybackDeviceTest {
    private val uri = Uri.parse("https://instance.example/audio")

    @Test(timeout = 15000)
    fun media3DoesNotSkipIntoAPartialResponseMislabelledAsAFullFile() {
        val requests = mutableListOf<String?>()
        val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
            .addInterceptor { chain ->
                val request = chain.request()
                requests.add(request.header("Range"))
                val retry = request.header("Cache-Control") == "no-cache"
                Response.Builder().request(request).protocol(Protocol.HTTP_1_1).message("fixture")
                    .code(if (retry) 206 else 200)
                    .header("Content-Range", if (retry) "bytes 4-7/12" else "bytes 0-7/12")
                    .body((if (retry) "bbbb" else "aaaaaaaa").toResponseBody()).build()
            }.build()
        assertEquals("bbbb", read(client, DataSpec.Builder().setUri(uri).setPosition(4).setLength(4).build()))
        assertEquals(listOf("bytes=4-7", "bytes=4-7"), requests)
    }

    @Test(timeout = 15000)
    fun media3DoesNotReplayEarlierBytesFromAnOpaqueHeaderlessResponse() {
        for ((frontend, signed, mime) in listOf(
            Triple("/videoplayback?clen=12", "/signed-audio?ticket=fixture", null),
            Triple("/videoplayback", "/signed-audio?ticket=fixture&clen=12", null),
            Triple("/audio", "/videoplayback/mime/audio/mp4/clen/12", null),
            Triple("/videoplayback?clen=12", "/signed-audio", "application/mp4"),
            Triple("/videoplayback", "/signed-audio?clen=12", "application/webm"),
        )) {
            val ranges = mutableListOf<String?>()
            val retries = mutableListOf<Boolean>()
            val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
                .addInterceptor { chain ->
                    val request = chain.request()
                    val retry = request.cacheControl.noCache
                    ranges.add(request.header("Range"))
                    retries.add(retry)
                    val target = request.newBuilder().url("https://companion.example$signed").build()
                    Response.Builder().request(target).protocol(Protocol.HTTP_1_1).message("fixture")
                        .code(200)
                        .body((if (retry) "0123456789ab" else "89ab0123").toResponseBody(mime?.toMediaType()))
                        .build()
                }.build()
            val full = Uri.parse("https://instance.example$frontend")
            assertEquals("4567", read(client, DataSpec.Builder().setUri(full).setPosition(4).setLength(4).build()))
            assertEquals(listOf("bytes=4-7", "bytes=4-7"), ranges)
            assertEquals(listOf(false, true), retries)
        }
    }

    @Test(timeout = 15000)
    fun media3ResumesAtTheRightByteOfAUrlAddressedAudioSlice() {
        for (total in listOf("12", "*")) {
            val requests = mutableListOf<String?>()
            val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
                .addInterceptor { chain ->
                    val request = chain.request()
                    requests.add(request.header("Range"))
                    val retry = request.cacheControl.noCache
                    Response.Builder().request(request).protocol(Protocol.HTTP_1_1).message("fixture")
                        .code(206).header("Content-Range", if (retry) "bytes 5-6/12" else "bytes 1-2/$total")
                        .body((if (retry) "56" else "12").toResponseBody()).build()
                }.build()
            val slice = Uri.parse("https://instance.example/videoplayback?range=4-7")
            assertEquals("56", read(client, DataSpec.Builder().setUri(slice).setPosition(1).setLength(2).build()))
            assertEquals(listOf("bytes=1-2", "bytes=1-2"), requests)
        }
    }

    @Test(timeout = 15000)
    fun media3ResumesAtTheRequestedByteAfterASignedSliceRedirect() {
        val slice = Uri.parse("https://instance.example/videoplayback?range=4-7&clen=12")
        val seek = DataSpec.Builder().setUri(slice).setPosition(1).setLength(2).build()
        for (partial in listOf(false, true)) {
            val ranges = mutableListOf<String?>()
            val attempts = mutableListOf<Boolean>()
            val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
                .addInterceptor { chain ->
                    val request = chain.request()
                    val retry = request.cacheControl.noCache
                    ranges += request.header("Range")
                    attempts += retry
                    val target = request.newBuilder()
                        .url("https://companion.example/signed-audio?range=4-7&clen=12&ticket=fixture").build()
                    val payload = if (partial) {
                        if (retry) "56" else "12"
                    } else {
                        if (retry) "4567" else "0123456789ab"
                    }
                    Response.Builder().request(target).protocol(Protocol.HTTP_1_1).message("fixture")
                        .code(if (partial) 206 else 200)
                        .apply {
                            if (partial) header("Content-Range", if (retry) "bytes 5-6/12" else "bytes 1-2/12")
                        }
                        .body(payload.toResponseBody()).build()
                }.build()
            assertEquals("56", read(client, seek))
            assertEquals(listOf("bytes=1-2", "bytes=1-2"), ranges)
            assertEquals(listOf(false, true), attempts)
        }
    }

    @Test(timeout = 15000)
    fun media3NeverReadsAnEarlierChunkThroughAnUnframedWholeResponse() {
        val whole = Uri.parse("https://instance.example/videoplayback?clen=12")
        val seek = DataSpec.Builder().setUri(whole).setPosition(4).setLength(4).build()
        val full = "0123456789ab"
        for (invalid in listOf("89ab0123", "89ab$full", "${full}0123")) {
            val requests = mutableListOf<String?>()
            val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
                .addInterceptor { chain ->
                    val request = chain.request()
                    requests.add(request.header("Range"))
                    val bytes = if (request.cacheControl.noCache) full else invalid
                    val body = object : ResponseBody() {
                        private val buffer = Buffer().writeUtf8(bytes)
                        override fun contentType() = null
                        override fun contentLength() = -1L
                        override fun source() = buffer
                    }
                    Response.Builder().request(request).protocol(Protocol.HTTP_1_1).message("fixture")
                        .code(200).body(body).build()
                }.build()
            assertEquals("4567", read(client, seek))
            assertEquals(listOf("bytes=4-7", "bytes=4-7"), requests)
        }
    }

    @Test(timeout = 15000)
    fun media3UsesWholeOffsetsWhenAnOpaqueCompanionRedirectAnnouncesASlice() {
        val requests = mutableListOf<String?>()
        val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
            .addInterceptor { chain ->
                val request = chain.request()
                requests.add(request.header("Range"))
                val retry = request.cacheControl.noCache
                val target = request.newBuilder()
                    .url("https://companion.example/signed-audio?range=4-11&clen=12").build()
                Response.Builder().request(target).protocol(Protocol.HTTP_1_1).message("fixture")
                    .code(206).header("Content-Range", if (retry) "bytes 4-7/12" else "bytes 4-7/8")
                    .body((if (retry) "4567" else "89ab").toResponseBody()).build()
            }.build()
        val seek = DataSpec.Builder().setUri(uri).setPosition(4).setLength(4).build()
        assertEquals("4567", read(client, seek))
        assertEquals(listOf("bytes=4-7", "bytes=4-7"), requests)
    }

    @Test(timeout = 15000)
    fun media3ReadsTheConfirmedOffsetAfterASameStartRedirect() {
        for (shortened in listOf(true, false)) {
            val original = if (shortened) "4-7" else "4-5"
            val destination = if (shortened) "4-5" else "4-7"
            val staleRange = if (shortened) "bytes 1-1/*" else "bytes 1-3/4"
            val staleBody = if (shortened) "1" else "567"
            val correctedRange = if (shortened) "bytes 5-5/6" else "bytes 5-5/12"
            val requests = mutableListOf<String?>()
            val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
                .addInterceptor { chain ->
                    val request = chain.request()
                    requests.add(request.header("Range"))
                    val retry = request.cacheControl.noCache
                    val redirected = request.newBuilder()
                        .url("https://instance.example/videoplayback?range=$destination").build()
                    Response.Builder().request(redirected).protocol(Protocol.HTTP_1_1).message("fixture")
                        .code(206).header("Content-Range", if (retry) correctedRange else staleRange)
                        .body((if (retry) "5" else staleBody).toResponseBody()).build()
                }.build()
            val slice = Uri.parse("https://instance.example/videoplayback?range=$original")
            assertEquals("5", read(client, DataSpec.Builder().setUri(slice).setPosition(1).build()))
            assertEquals(listOf("bytes=1-", "bytes=1-"), requests)
        }
    }

    @Test(timeout = 15000)
    fun media3RequiresTheRemainingRequestedBytesAfterANarrowerRedirect() {
        val slice = Uri.parse("https://instance.example/videoplayback?range=4-7")
        for (oneByte in listOf(false, true)) {
            val attempts = mutableListOf<Boolean>()
            val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
                .addInterceptor { chain ->
                    val request = chain.request()
                    assertEquals(if (oneByte) "bytes=1-1" else "bytes=1-", request.header("Range"))
                    val retry = request.cacheControl.noCache
                    attempts += retry
                    val target = if (retry) request else request.newBuilder()
                        .url("https://instance.example/videoplayback?range=4-5").build()
                    Response.Builder().request(target).protocol(Protocol.HTTP_1_1).message("fixture")
                        .code(206).header("Content-Range", if (retry) "bytes 5-7/12" else "bytes 5-5/12")
                        .body((if (retry) "567" else "5").toResponseBody()).build()
                }.build()
            val spec = DataSpec.Builder().setUri(slice).setPosition(1)
            if (oneByte) spec.setLength(1)
            assertEquals(if (oneByte) "5" else "567", read(client, spec.build()))
            assertEquals(if (oneByte) listOf(false) else listOf(false, true), attempts)
        }
    }

    @Test(timeout = 15000)
    fun media3RevalidatesAnOpaqueRedirectThatEndsBeforeTheKnownSlice() {
        val slice = Uri.parse("https://instance.example/videoplayback?range=4-7&clen=12")
        for (stale in listOf("bytes 5-5/*", "bytes 5-5/6")) {
            val attempts = mutableListOf<Boolean>()
            val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
                .addInterceptor { chain ->
                    val request = chain.request()
                    assertEquals("bytes=1-", request.header("Range"))
                    val retry = request.cacheControl.noCache
                    attempts += retry
                    val destination = if (retry) "4-7" else "4-5"
                    val target = request.newBuilder()
                        .url("https://companion.example/signed-audio?range=$destination").build()
                    Response.Builder().request(target).protocol(Protocol.HTTP_1_1).message("fixture")
                        .code(206).header("Content-Range", if (retry) "bytes 5-7/12" else stale)
                        .body((if (retry) "567" else "5").toResponseBody()).build()
                }.build()
            assertEquals("567", read(client, DataSpec.Builder().setUri(slice).setPosition(1).build()))
            assertEquals(listOf(false, true), attempts)
        }
    }

    @Test(timeout = 15000)
    fun media3ReadsTheCorrectOffsetOfACompleteShortFinalSlice() {
        val slice = Uri.parse("https://instance.example/videoplayback?range=8-15")
        for (resume in listOf(false, true)) {
            val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
                .addInterceptor { chain ->
                    val request = chain.request()
                    assertEquals(if (resume) "bytes=1-2" else null, request.header("Range"))
                    check(!request.cacheControl.noCache)
                    Response.Builder().request(request).protocol(Protocol.HTTP_1_1).message("fixture")
                        .code(200).header("Content-Range", "bytes 0-3/4")
                        .body("89ab".toResponseBody()).build()
                }.build()
            val spec = DataSpec.Builder().setUri(slice).apply { if (resume) setPosition(1).setLength(2) }
            assertEquals(if (resume) "9a" else "89ab", read(client, spec.build()))
        }
    }

    @Test(timeout = 15000)
    fun media3SkipsWithinTheSliceAfterAnOpaqueRedirectIgnoresRange() {
        for (hasRangeHeader in listOf(false, true)) {
            val attempts = mutableListOf<Boolean>()
            val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
                .addInterceptor { chain ->
                    val request = chain.request()
                    check(request.header("Range") == "bytes=1-2")
                    val retry = request.cacheControl.noCache
                    attempts += retry
                    val target = request.newBuilder().url("https://instance.example/videoplayback?ticket=fixture").build()
                    Response.Builder().request(target).protocol(Protocol.HTTP_1_1).message("fixture").code(200)
                        .apply {
                            if (hasRangeHeader) header("Content-Range", if (retry) "bytes 8-11/12" else "bytes 0-11/12")
                        }
                        .body((if (retry) "89ab" else "0123456789ab").toResponseBody()).build()
                }.build()
            val slice = Uri.parse("https://instance.example/videoplayback?range=8-15")
            assertEquals("9a", read(client, DataSpec.Builder().setUri(slice).setPosition(1).setLength(2).build()))
            assertEquals(listOf(false, true), attempts)
        }
    }

    @Test(timeout = 15000)
    fun media3ReadsAWholeRecordingRedirectWithLengthOnTheOriginalUrl() {
        val full = Uri.parse("https://instance.example/videoplayback?clen=12")
        for (resume in listOf(false, true)) for (chunked in listOf(false, true)) {
            val requests = mutableListOf<String?>()
            val revalidations = mutableListOf<Boolean>()
            val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
                .addInterceptor { chain ->
                    val request = chain.request()
                    val retry = request.cacheControl.noCache
                    requests.add(request.header("Range"))
                    revalidations.add(retry)
                    val target = request.newBuilder()
                        .url("https://instance.example/videoplayback?range=0-11").build()
                    val body = if (chunked) object : ResponseBody() {
                        private val buffer = Buffer().writeUtf8(if (retry) "0123456789ab" else "0123456789ab0123")
                        override fun contentType() = null
                        override fun contentLength() = -1L
                        override fun source() = buffer
                    } else "0123456789ab".toResponseBody()
                    Response.Builder().request(target).protocol(Protocol.HTTP_1_1)
                        .message("fixture").code(200).body(body).build()
                }.build()
            val spec = DataSpec.Builder().setUri(full).apply { if (resume) setPosition(4).setLength(4) }
            assertEquals(if (resume) "4567" else "0123456789ab", read(client, spec.build()))
            val expectedRevalidations = if (resume && chunked) listOf(false, true) else listOf(false)
            assertEquals(expectedRevalidations.map { if (resume) "bytes=4-7" else null }, requests)
            assertEquals(expectedRevalidations, revalidations)
        }
    }

    @Test(timeout = 15000)
    fun media3CannotReadRepeatedBytesAppendedPastAChunkedRange() {
        val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
            .addInterceptor { chain ->
                val request = chain.request()
                check(request.header("Range") == "bytes=4-")
                Response.Builder().request(request).protocol(Protocol.HTTP_1_1).message("fixture")
                    .code(206).header("Content-Range", "bytes 4-7/8").body(object : ResponseBody() {
                        private val buffer = Buffer().writeUtf8("bbbbaaaa")
                        override fun contentType() = null
                        override fun contentLength() = -1L
                        override fun source() = buffer
                    }).build()
            }.build()
        assertEquals("bbbb", read(client, DataSpec.Builder().setUri(uri).setPosition(4).build()))
    }

    @Test(timeout = 15000)
    fun media3KeepsWholeRecordingOffsetsAcrossSignedSliceRedirect() {
        val full = Uri.parse("https://instance.example/videoplayback?clen=12")
        for (resume in listOf(false, true)) {
            val requests = mutableListOf<String?>()
            val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
                .addInterceptor { chain ->
                    val request = chain.request()
                    val retry = request.cacheControl.noCache
                    requests.add(request.header("Range"))
                    val target = request.newBuilder()
                        .url("https://instance.example/signed-audio?range=4-11&ticket=fixture").build()
                    val payload = when {
                        resume && retry -> "4567"
                        resume -> "89ab"
                        retry -> "0123456789ab"
                        else -> "456789ab"
                    }
                    Response.Builder().request(target).protocol(Protocol.HTTP_1_1).message("fixture")
                        .code(if (resume) 206 else 200)
                        .apply { if (resume) header("Content-Range", if (retry) "bytes 4-7/12" else "bytes 4-7/8") }
                        .body(payload.toResponseBody()).build()
                }.build()
            val spec = DataSpec.Builder().setUri(full).apply { if (resume) setPosition(4).setLength(4) }
            assertEquals(if (resume) "4567" else "0123456789ab", read(client, spec.build()))
            assertEquals(List(2) { if (resume) "bytes=4-7" else null }, requests)
        }
    }

    private fun read(client: OkHttpClient, spec: DataSpec): String {
        val source = OkHttpDataSource.Factory { request ->
            client.newCall(request.newBuilder().tag(MediaCallScope::class.java, MediaCallScope).build())
        }.createDataSource()
        try {
            source.open(spec)
            val bytes = ByteArrayOutputStream()
            val buffer = ByteArray(16)
            while (true) {
                val count = source.read(buffer, 0, buffer.size)
                if (count == C.RESULT_END_OF_INPUT) return bytes.toString("UTF-8")
                bytes.write(buffer, 0, count)
            }
        } finally {
            source.close()
            client.dispatcher.executorService.shutdown()
            client.connectionPool.evictAll()
        }
    }
}
