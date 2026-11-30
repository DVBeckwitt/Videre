package com.github.dvbeckwitt.videre.proxy

import java.io.IOException
import okhttp3.Interceptor
import okhttp3.Response

/** Distinguishes player loads from API calls for cancellation and byte-range validation. */
internal object MediaCallScope
internal object MediaRangeRetry

/** Media3 trusts the byte offset of a 206 response before handing it to the decoder and span cache. */
internal class MediaRangeResponseGuard : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        if (request.method != "GET" || request.tag(MediaCallScope::class.java) == null) {
            return chain.proceed(request)
        }
        val requested = request.header("Range")?.let(requestRange::matchEntire)
            ?: return chain.proceed(request)
        val start = requested.groupValues[1].toLongOrNull() ?: return chain.proceed(request)
        val end = requested.groupValues[2].toLongOrNull()
        val response = chain.proceed(request)
        if (matches(response, start, end)) return response
        response.close()
        if (!chain.call().isCanceled()) {
            // Keep the original destination, credentials and Range. Revalidate an intermediary's cached response.
            val retry = chain.proceed(request.newBuilder()
                .tag(MediaRangeRetry::class.java, MediaRangeRetry)
                .addHeader("Cache-Control", "no-cache").build())
            if (matches(retry, start, end)) return retry
            retry.close()
        }
        throw IOException("The server returned an incorrect media byte range.")
    }

    private fun matches(response: Response, start: Long, end: Long?): Boolean {
        // Media3 skips to the requested offset on a full 200 and handles 416 and other errors itself.
        if (response.code != 206) return true
        val header = response.headers.values("Content-Range").singleOrNull() ?: return false
        val range = responseRange.matchEntire(header) ?: return false
        val first = range.groupValues[1].toLongOrNull() ?: return false
        val last = range.groupValues[2].toLongOrNull() ?: return false
        val size = range.groupValues[3]
        if (first != start || last < first || (end != null && last > end) ||
            (size != "*" && size.toLongOrNull()?.let { last < it } != true)) return false
        // A known body length must agree with the advertised interval. Leave
        // unknown-length responses to Media3's streaming and EOF handling.
        val bodyLength = response.body?.contentLength() ?: return false
        return bodyLength == -1L || (bodyLength > 0 && bodyLength - 1 == last - first)
    }

    private companion object {
        val requestRange = Regex("""bytes=([0-9]+)-([0-9]*)""", RegexOption.IGNORE_CASE)
        val responseRange = Regex("""bytes ([0-9]+)-([0-9]+)/([0-9]+|\*)""", RegexOption.IGNORE_CASE)
    }
}
