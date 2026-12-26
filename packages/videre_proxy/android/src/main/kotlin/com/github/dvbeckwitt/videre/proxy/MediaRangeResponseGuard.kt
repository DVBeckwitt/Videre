package com.github.dvbeckwitt.videre.proxy

import java.io.EOFException
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.io.RandomAccessFile
import java.nio.channels.Channels
import okhttp3.HttpUrl
import okhttp3.Interceptor
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody
import okhttp3.ResponseBody.Companion.asResponseBody
import okio.Buffer
import okio.ForwardingSource
import okio.buffer
import okio.source

/** Distinguishes player loads from API calls for cancellation and byte-range validation. */
internal object MediaCallScope
internal object MediaRangeRetry

/** Checks media byte offsets before Media3 forwards the response to the decoder and span cache. */
internal class MediaRangeResponseGuard(
    private val createScratchFile: () -> File = { File.createTempFile("videre-media-slice-", ".tmp") },
) : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        if (request.method != "GET" || request.tag(MediaCallScope::class.java) == null) {
            return chain.proceed(request)
        }
        val opening = request.tag(MusicOpeningRequest::class.java) != null
        val response = chain.proceed(request)
        checkMediaDocument(chain, response)
        validated(request, response, allowSpool = !opening)?.let { return it }
        closeInvalidResponse(chain, response)
        if (opening) throw InvalidMediaRangeResponse(false)
        // Keep the original destination, credentials and Range. Revalidate an intermediary's cached response.
        val retry = chain.proceed(request.newBuilder()
            .tag(MediaRangeRetry::class.java, MediaRangeRetry)
            .addHeader("Cache-Control", "no-cache").build())
        checkMediaDocument(chain, retry)
        validated(request, retry, revalidating = true)?.let { return it }
        closeInvalidResponse(chain, retry)
        throw InvalidMediaRangeResponse(true)
    }

    private fun checkMediaDocument(chain: Interceptor.Chain, response: Response) {
        val mime = response.header("Content-Type")?.substringBefore(';')?.trim()?.lowercase()
        if (response.isSuccessful && (mime == "text/html" || mime == "application/xhtml+xml")) {
            closeInvalidResponse(chain, response)
            throw UnexpectedMediaDocument()
        }
    }

    private fun closeInvalidResponse(chain: Interceptor.Chain, response: Response) {
        response.close()
        if (chain.call().isCanceled()) throw InterruptedIOException("Canceled")
        if (response.header("Retry-After") != null) throw InvalidMediaRangeResponse(false)
    }

    private fun validated(request: Request, response: Response, revalidating: Boolean = false,
                          allowSpool: Boolean = true): Response? {
        // Media3 handles 416 and other errors itself. With a full 200 it skips to the requested offset.
        if (response.code !in 200..299) return response
        val original = standalonePlaybackSlice(request.url)
        val originalSlice = original?.bytes
        val destinationUrl = response.request.url
        val destinationFields = mediaSliceParameters(destinationUrl, includeContentLength = true)
        val headers = response.headers.values("Content-Range")
        val ranges = request.headers.values("Range")
        val requested = ranges.singleOrNull()?.let(requestRange::matchEntire)
        val start = requested?.groupValues?.get(1)?.toLongOrNull()
        val endText = requested?.groupValues?.get(2).orEmpty()
        val end = endText.toLongOrNull()
        val opaqueRedirect = originalSlice != null && destinationUrl != request.url &&
            !isAccountRoute(destinationUrl) && mediaSliceParameters(destinationUrl).isEmpty()
        val destination = if (destinationUrl == request.url) original else {
            standalonePlaybackSlice(destinationUrl) ?: if (originalSlice != null && !isAccountRoute(destinationUrl) &&
                (headers.isNotEmpty() || hasMediaBody(response))) {
                // A signed media redirect can preserve the slice's byte zero on a different route.
                parsePlaybackSlice(destinationFields)?.takeIf { it.bytes.first == originalSlice.first }
            } else null
        }
        val destinationSlice = destination?.bytes
        val noRequestedSlice = mediaSliceParameters(request.url).isEmpty()
        val wholePlaybackRoute = noRequestedSlice && isPlaybackRoute(request.url)
        val originalLength = if (wholePlaybackRoute) {
            recordingLength(mediaSliceParameters(request.url, includeContentLength = true))
        } else null
        val expectedWholeLength = if (noRequestedSlice &&
            (wholePlaybackRoute || isPlaybackRoute(destinationUrl)) &&
            !isAccountRoute(destinationUrl) && mediaSliceParameters(destinationUrl).isEmpty()) {
            // The selected frontend can omit the length that its companion
            // includes in the final URL. Both are about the same whole media.
            val destinationLength = recordingLength(destinationFields)
            if (originalLength != null && destinationLength != null && originalLength != destinationLength) return null
            originalLength ?: destinationLength
        } else null
        // Media3 still addresses the original whole recording when a redirect adds a slice.
        val redirectedWhole = if (destinationUrl != request.url &&
            original == null && noRequestedSlice) {
            // A frontend's signed media URL can be opaque and still use
            // the same explicit range query to select a slice.
            val hasByteCoordinates = wholePlaybackRoute ||
                (recordingLength(destinationFields) != null && !isAccountRoute(request.url))
            val redirectedSlice = destination ?: if (hasByteCoordinates && !isAccountRoute(destinationUrl) &&
                (headers.isNotEmpty() || hasMediaBody(response))) {
                parsePlaybackSlice(destinationFields)
            } else null
            if (redirectedSlice == null || originalLength == null) redirectedSlice else {
                if (redirectedSlice.recordingLength != null && originalLength != redirectedSlice.recordingLength) return null
                val bytes = redirectedSlice.bytes
                PlaybackSlice(bytes.first..minOf(bytes.last, originalLength - 1), originalLength)
            }
        } else null
        if (original?.recordingLength != null && destination?.recordingLength != null &&
            original.recordingLength != destination.recordingLength) return null
        val playbackSlice = if (destinationUrl == request.url) originalSlice else {
            if (originalSlice != null && destinationSlice != null) {
                // Both URLs establish the byte-zero. A redirect can narrow the available
                // extent, but must not move the start or expand the requested extent.
                if (originalSlice.first != destinationSlice.first) return null
                originalSlice.first..minOf(originalSlice.last, destinationSlice.last)
            } else if (opaqueRedirect && response.code == 200 &&
                (headers.isNotEmpty() || hasMediaBody(response))) {
                // When an origin ignores Range, Media3 skips within the returned body.
                // It must therefore be the original slice, not the whole recording.
                originalSlice
            } else null
        }
        if (playbackSlice?.isEmpty() == true || redirectedWhole?.bytes?.isEmpty() == true) return null
        if (response.code != 206 && headers.isEmpty()) {
            if (response.code == 200 && redirectedWhole != null) {
                val body = response.body ?: return null
                val length = body.contentLength().takeIf { it >= 0 }
                if (!redirectedWhole.confirmsWholeLength(length)) return null
                val recordingLength = redirectedWhole.recordingLength
                if (length == null && recordingLength != null) {
                    return validateChunkedWhole(response, body, recordingLength, start, revalidating)
                }
                return response
            }
            if (response.code == 200 && expectedWholeLength != null && hasMediaBody(response)) {
                // With a 200, Media3 skips from byte zero. A shortened body can put
                // earlier audio at the requested offset and poison cached spans.
                val body = response.body ?: return null
                return when (body.contentLength()) {
                    expectedWholeLength -> response
                    -1L -> validateChunkedWhole(response, body, expectedWholeLength, start, revalidating)
                    else -> null
                }
            }
            if (response.code != 200 || playbackSlice == null) return response
            return validateHeaderlessSlice(response, playbackSlice, allowSpool)
        }
        val range = headers.singleOrNull()?.let(responseRange::matchEntire) ?: return null
        val first = range.groupValues[1].toLongOrNull() ?: return null
        val last = range.groupValues[2].toLongOrNull() ?: return null
        val size = range.groupValues[3]
        val total = size.toLongOrNull()
        if (last < first || last - first == Long.MAX_VALUE ||
            (size != "*" && (total == null || last >= total))) return null
        if (expectedWholeLength != null &&
            (last >= expectedWholeLength || total != null && total != expectedWholeLength)) return null
        val length = last - first + 1

        if (redirectedWhole != null) {
            if (response.code != 206 || start == null) {
                // A slice described as 0..N in its own coordinates is not the whole
                // recording. A 200 must also be safe for Media3 to skip from byte zero.
                if (first != 0L || total != length || !redirectedWhole.confirmsWholeLength(total)) return null
            } else {
                val slice = redirectedWhole.bytes
                val width = slice.last - slice.first
                // On a nonzero slice, small offsets can name a different part of the
                // recording. Require evidence that the header uses whole-file offsets.
                if (slice.first != 0L && last <= width && !redirectedWhole.confirmsWholeLength(total)) return null
                if (total != null && redirectedWhole.recordingLength != null && total != redirectedWhole.recordingLength) return null
                if ((end == null || end > last) &&
                    (total == null || last != total - 1 || !redirectedWhole.confirmsWholeLength(total))) return null
            }
        }
        val urlSlice = when {
            redirectedWhole != null -> null
            ranges.isEmpty() -> playbackSlice ?: requestedUrlSlice(request.url, destinationUrl)
            start != null -> playbackSlice ?: originalSlice?.takeIf {
                // A signed redirect can omit the slice entirely. Use the original
                // coordinates only for a partial response to a valid nested range.
                response.code == 206 && it.first > 0 &&
                    (endText.isEmpty() || (end != null && end >= start)) &&
                    opaqueRedirect
            }
            else -> null
        }
        // The recording length in either slice URL also rules out a premature
        // end when the response omits its total or reports a slice-relative size.
        val knownSliceRecordingLength = original?.recordingLength ?: destination?.recordingLength
        val lastRecordingByte = (knownSliceRecordingLength ?: total)?.minus(1)
        val cutsOffKnownTail = urlSlice != null && originalSlice != null && urlSlice.last < originalSlice.last &&
            lastRecordingByte != null && urlSlice.last < lastRecordingByte &&
            (end == null || end > urlSlice.last - urlSlice.first)
        if (knownSliceRecordingLength != null && cutsOffKnownTail) return null
        val matchesAbsoluteTotal = knownSliceRecordingLength == null || total == null || total == knownSliceRecordingLength
        if (urlSlice != null && start != null && response.code == 206) {
            // Media3 resumes within a URL-addressed slice. Frontends can describe the reply
            // relative to that slice, or in the byte coordinates of the original recording.
            // A relative reply must identify its slice length. With an unknown total its
            // offsets can describe earlier bytes of the full recording instead.
            val width = urlSlice.last - urlSlice.first
            val relative = first == start && last <= width && (end == null || last <= end) &&
                total != null && (total - 1 <= width ||
                    // The reported size belongs to the destination. A larger size can
                    // still prove slice coordinates if the recording could not contain
                    // even the first requested absolute byte at that size.
                    (destinationSlice != null && total - 1 <= destinationSlice.last - destinationSlice.first &&
                        total <= urlSlice.first + first))
            val absolute = first >= urlSlice.first && first - urlSlice.first == start &&
                last <= urlSlice.last && (end == null || last - urlSlice.first <= end) &&
                !cutsOffKnownTail && matchesAbsoluteTotal
            if (!relative && !absolute) return null
        } else if (urlSlice != null) {
            // A slice URL may describe a complete standalone resource in its own coordinates.
            val sliceEnd = urlSlice.last - urlSlice.first
            // A complete 200 can be the shorter final slice. On resume Media3
            // skips within that same body; an initial read consumes it as-is.
            val completeSlice = first == 0L && total == length &&
                (last == sliceEnd || (response.code == 200 && last < sliceEnd))
            val expectedLast = if (total == null) urlSlice.last else minOf(urlSlice.last, total - 1)
            if (!completeSlice &&
                (first != urlSlice.first || last != expectedLast || cutsOffKnownTail || !matchesAbsoluteTotal)) return null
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
        return parseUrlSlice(values)
    }

    private fun hasMediaBody(response: Response): Boolean {
        // Signed media endpoints may omit Content-Type even when their path is opaque.
        val type = response.body?.contentType() ?: return true
        return type.type == "audio" || type.type == "video" ||
            (type.type == "application" && type.subtype in applicationMediaTypes)
    }

    private data class PlaybackSlice(val bytes: LongRange, val recordingLength: Long?) {
        fun confirmsWholeLength(length: Long?): Boolean = if (recordingLength != null) {
            length == recordingLength || (length == null && bytes.first == 0L && bytes.last == recordingLength - 1)
        } else length != null && length > 0 && length - 1 > bytes.last - bytes.first
    }

    private fun standalonePlaybackSlice(url: HttpUrl): PlaybackSlice? {
        if (!isPlaybackRoute(url)) return null
        return parsePlaybackSlice(mediaSliceParameters(url, includeContentLength = true))
    }

    private fun parsePlaybackSlice(fields: Map<String, List<String>>): PlaybackSlice? {
        if (fields.keys.any { it != "range" && it != "clen" }) return null
        val range = parseUrlSlice(fields["range"]) ?: return null
        val length = recordingLength(fields)
        // A final requested extent can reach past EOF. A whole recording can fit in
        // that extent but cannot fit in the actual slice that begins at this offset.
        return PlaybackSlice(if (length == null) range else range.first..minOf(range.last, length - 1), length)
    }

    private fun isPlaybackRoute(url: HttpUrl): Boolean =
        "videoplayback" in url.pathSegments && !isAccountRoute(url)

    private fun recordingLength(fields: Map<String, List<String>>): Long? =
        fields["clen"]?.singleOrNull()?.takeIf { digits.matches(it) }
            ?.toLongOrNull()?.takeIf { it > 0 }

    private fun parseUrlSlice(values: List<String>?): LongRange? {
        val match = values?.singleOrNull()?.let(urlRange::matchEntire) ?: return null
        val start = match.groupValues[1].toLongOrNull() ?: return null
        val end = match.groupValues[2].toLongOrNull() ?: return null
        return (start..end).takeUnless { it.isEmpty() }
    }

    private fun validateHeaderlessSlice(response: Response, slice: LongRange, allowSpool: Boolean): Response? {
        val body = response.body ?: return response
        val distance = slice.last - slice.first
        if (distance == Long.MAX_VALUE) return response
        val maximum = distance + 1
        val length = body.contentLength()
        if (length >= 0) return response.takeIf { length <= maximum }
        // A full response starts at the correct byte for a zero-offset slice. Limit it to
        // that slice without buffering the recording or rejecting a short final slice.
        if (slice.first == 0L && maximum > MAX_SLICE_LOOKAHEAD) {
            return response.newBuilder().body(boundedBody(body, maximum, allowShort = true)).build()
        }
        // A later slice must be checked before any bytes reach the decoder or cache.
        // Speculative openings cannot validate an unbounded body using scratch storage.
        if (!allowSpool && maximum > MAX_SLICE_LOOKAHEAD) return null
        return try {
            val lookahead = minOf(maximum, MAX_SLICE_LOOKAHEAD)
            when {
                !body.source().request(lookahead + 1) -> response
                maximum == lookahead -> null
                else -> spoolHeaderlessSlice(response, maximum)
            }
        } catch (error: IOException) {
            response.close()
            throw error
        }
    }

    private fun validateChunkedWhole(response: Response, body: ResponseBody, length: Long,
                                     start: Long?, revalidating: Boolean): Response? {
        if (start != null && start > 0L) {
            // Media3 may close a finite seek before reading the end of the body.
            // Check the exact extent before letting it skip from byte zero.
            if (length > MAX_SLICE_LOOKAHEAD) {
                // Revalidate first so a normal 206 can stream without disk I/O.
                return if (revalidating && length <= MAX_SLICE_SPOOL) {
                    spoolHeaderlessSlice(response, length, requireComplete = true)
                } else null
            }
            try {
                val source = body.source()
                if (source.request(length + 1) || source.buffer.size != length) return null
            } catch (error: IOException) {
                response.close()
                throw error
            }
        }
        return response.newBuilder().body(boundedBody(body, length)).build()
    }

    private fun spoolHeaderlessSlice(response: Response, maximum: Long, requireComplete: Boolean = false): Response? = response.use {
        val body = response.body!!
        val scratch = tryScratchIo(createScratchFile) ?: return null
        var handle: RandomAccessFile? = null
        var transferred = false
        var linked = true
        try {
            val file = tryScratchIo { RandomAccessFile(scratch, "rw") } ?: return null
            handle = file
            // Reserve free space and cap actual bytes written even for unbounded URL extents.
            // A larger unproven response gets the ordinary no-cache retry; a proved retry streams.
            var remaining = minOf(maximum, MAX_SLICE_SPOOL)
            val directory = checkNotNull(scratch.parentFile)
            var spaceAllowance = 0L
            // Android keeps the open descriptor valid. Process death cannot leave media behind.
            linked = !scratch.delete()
            val input = body.byteStream()
            val buffer = ByteArray(16 * 1024)
            while (true) {
                val limit = if (remaining < buffer.size) remaining.toInt() + 1 else buffer.size
                val count = input.read(buffer, 0, limit)
                if (count == -1) break
                if (count > remaining) return null
                if (count > spaceAllowance) {
                    // Other decoders and apps may consume the space while this body arrives.
                    spaceAllowance = minOf(1024L * 1024, directory.usableSpace - MIN_FREE_SCRATCH_BYTES)
                    if (count > spaceAllowance) return null
                }
                tryScratchIo { file.write(buffer, 0, count) } ?: return null
                remaining -= count
                spaceAllowance -= count
            }
            if (requireComplete && remaining != 0L) return null
            val storedLength = tryScratchIo {
                file.seek(0)
                file.length()
            } ?: return null
            val source = object : ForwardingSource(Channels.newInputStream(file.channel).source()) {
                override fun close() {
                    try {
                        super.close()
                    } finally {
                        if (linked) scratch.delete()
                    }
                }
            }
            val result = response.newBuilder().body(source.buffer().asResponseBody(body.contentType(), storedLength)).build()
            transferred = true
            result
        } finally {
            if (!transferred) {
                try {
                    tryScratchIo { handle?.close() }
                } finally {
                    if (linked) scratch.delete()
                }
            }
        }
    }

    // A proved retry can stream without scratch space. Leave network read errors
    // and cancellation with the HTTP client rather than treating them as disk failures.
    private inline fun <T> tryScratchIo(action: () -> T): T? = try {
        action()
    } catch (_: IOException) {
        null
    }

    private fun boundedBody(body: ResponseBody, length: Long, allowShort: Boolean = false): ResponseBody = object : ResponseBody() {
        private val bounded = object : ForwardingSource(body.source()) {
            private var remaining = length

            override fun read(sink: Buffer, byteCount: Long): Long {
                if (byteCount == 0L) return 0L
                if (remaining == 0L) return -1L
                val count = super.read(sink, minOf(byteCount, remaining))
                if (count == -1L) {
                    if (allowShort) return -1L
                    throw EOFException("Media byte range ended early.")
                }
                remaining -= count
                return count
            }
        }.buffer()

        override fun contentType() = body.contentType()
        override fun contentLength() = -1L
        override fun source() = bounded
    }

    private companion object {
        val applicationMediaTypes = setOf("mp4", "webm", "octet-stream", "binary", "x-binary")
        private const val MAX_SLICE_LOOKAHEAD = 64L * 1024
        private const val MAX_SLICE_SPOOL = 64L * 1024 * 1024
        private const val MIN_FREE_SCRATCH_BYTES = 64L * 1024 * 1024
        val requestRange = Regex("""bytes=([0-9]+)-([0-9]*)""", RegexOption.IGNORE_CASE)
        val urlRange = Regex("""([0-9]+)-([0-9]+)""")
        val digits = Regex("""[0-9]+""")
        val responseRange = Regex("""bytes ([0-9]+)-([0-9]+)/([0-9]+|\*)""", RegexOption.IGNORE_CASE)
    }
}
