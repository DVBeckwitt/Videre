package com.github.dvbeckwitt.videre.proxy

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.test.ext.junit.runners.AndroidJUnit4
import java.io.ByteArrayOutputStream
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
    fun media3ResumesAtTheRightByteOfAUrlAddressedAudioSlice() {
        val requests = mutableListOf<String?>()
        val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
            .addInterceptor { chain ->
                val request = chain.request()
                requests.add(request.header("Range"))
                val retry = request.cacheControl.noCache
                Response.Builder().request(request).protocol(Protocol.HTTP_1_1).message("fixture")
                    .code(206).header("Content-Range", if (retry) "bytes 5-6/12" else "bytes 1-2/12")
                    .body((if (retry) "56" else "12").toResponseBody()).build()
            }.build()
        val slice = Uri.parse("https://instance.example/videoplayback?range=4-7")
        assertEquals("56", read(client, DataSpec.Builder().setUri(slice).setPosition(1).setLength(2).build()))
        assertEquals(listOf("bytes=1-2", "bytes=1-2"), requests)
    }

    @Test(timeout = 15000)
    fun media3ReadsTheCorrectOffsetOfACompleteShortFinalSlice() {
        val client = OkHttpClient.Builder().addInterceptor(MediaRangeResponseGuard())
            .addInterceptor { chain ->
                val request = chain.request()
                check(request.header("Range") == "bytes=1-2")
                check(!request.cacheControl.noCache)
                Response.Builder().request(request).protocol(Protocol.HTTP_1_1).message("fixture")
                    .code(200).header("Content-Range", "bytes 0-3/4")
                    .body("89ab".toResponseBody()).build()
            }.build()
        val slice = Uri.parse("https://instance.example/videoplayback?range=8-15")
        assertEquals("9a", read(client, DataSpec.Builder().setUri(slice).setPosition(1).setLength(2).build()))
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
