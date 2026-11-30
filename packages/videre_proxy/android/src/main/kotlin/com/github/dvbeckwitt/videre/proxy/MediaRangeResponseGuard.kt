package com.github.dvbeckwitt.videre.proxy

import java.io.EOFException
import java.io.IOException
import okhttp3.HttpUrl
import okhttp3.Interceptor
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody
import okio.Buffer
import okio.ForwardingSource
import okio.buffer

/** Distinguishes player loads from API calls for cancellation and byte-range validation. */
internal object MediaCallScope
internal object MediaRangeRetry

/** Checks media byte offsets before Media3 forwards the response to the decoder and span cache. */
internal class MediaRangeResponseGuard : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        if (request.method != "GET" || request.tag(MediaCallScope::class.java) == null) {
            return chain.proceed(request)
        }
        val response = chain.proceed(request)
        validated(request, response)?.let { return it }
        response.close()
        if (!chain.call().isCanceled()) {
            // Keep the original destination, credentials and Range. Revalidate an intermediary's cached response.
            val retry = chain.proceed(request.newBuilder()
                .tag(MediaRangeRetry::class.java, MediaRangeRetry)
                .addHeader("Cache-Control", "no-cache").build())
            validated(request, retry)?.let { return it }
            retry.close()
        }
        throw IOException("The server returned an incorrect media byte range.")
    }

    private fun validated(request: Request, response: Response): Response? {
        // Media3 handles 416 and other errors itself. With a full 200 it skips to the requested offset.
        if (response.code !in 200..299) return response
        val headers = response.headers.values("Content-Range")
        if (response.code != 206 && headers.isEmpty()) return response
        val range = headers.singleOrNull()?.let(responseRange::matchEntire) ?: return null
        val first = range.groupValues[1].toLongOrNull() ?: return null
        val last = range.groupValues[2].toLongOrNull() ?: return null
        val size = range.groupValues[3]
        val total = size.toLongOrNull()
        if (last < first || last - first == Long.MAX_VALUE ||
            (size != "*" && (total == null || last >= total))) return null
        val length = last - first + 1

        val ranges = request.headers.values("Range")
        val requested = ranges.singleOrNull()?.let(requestRange::matchEntire)
        val start = requested?.groupValues?.get(1)?.toLongOrNull()
        val end = requested?.groupValues?.get(2)?.toLongOrNull()
        val urlSlice = if (ranges.isEmpty()) requestedUrlSlice(request.url, response.request.url) else null
        if (urlSlice != null) {
            // A slice URL may describe a complete standalone resource in its own coordinates.
            val completeSlice = first == 0L && total == length && last == urlSlice.last - urlSlice.first
            val expectedLast = if (total == null) urlSlice.last else minOf(urlSlice.last, total - 1)
            if (!completeSlice && (first != urlSlice.first || last != expectedLast)) return null
        } else if (response.code != 206 || start == null) {
            // A partial sent as 200, or sent without a range request, cannot be used as a full file.
            if (first != 0L || total != last + 1) return null
        } else if (first != start || (end != null && last > end)) {
            return null
        }

        val body = response.body ?: return null
        if (body.contentType()?.type == "multipart") return null
        return when (body.contentLength()) {
            length -> response
            -1L -> response.newBuilder().body(boundedBody(body, length)).build()
            else -> null
        }
    }

    private fun requestedUrlSlice(original: HttpUrl, destination: HttpUrl): LongRange? {
        val values = mediaSliceParameters(original)["range"] ?: mediaSliceParameters(destination)["range"]
        val match = values?.singleOrNull()?.let(urlRange::matchEntire) ?: return null
        val start = match.groupValues[1].toLongOrNull() ?: return null
        val end = match.groupValues[2].toLongOrNull() ?: return null
        return (start..end).takeUnless { it.isEmpty() }
    }

    private fun boundedBody(body: ResponseBody, length: Long): ResponseBody = object : ResponseBody() {
        private val bounded = object : ForwardingSource(body.source()) {
            private var remaining = length

            override fun read(sink: Buffer, byteCount: Long): Long {
                if (byteCount == 0L) return 0L
                if (remaining == 0L) return -1L
                val count = super.read(sink, minOf(byteCount, remaining))
                if (count == -1L) throw EOFException("Media byte range ended early.")
                remaining -= count
                return count
            }
        }.buffer()

        override fun contentType() = body.contentType()
        override fun contentLength() = -1L
        override fun source() = bounded
    }

    private companion object {
        val requestRange = Regex("""bytes=([0-9]+)-([0-9]*)""", RegexOption.IGNORE_CASE)
        val urlRange = Regex("""([0-9]+)-([0-9]+)""")
        val responseRange = Regex("""bytes ([0-9]+)-([0-9]+)/([0-9]+|\*)""", RegexOption.IGNORE_CASE)
    }
}
