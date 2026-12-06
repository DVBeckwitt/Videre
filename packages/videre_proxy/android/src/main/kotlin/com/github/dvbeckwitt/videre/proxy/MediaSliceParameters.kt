package com.github.dvbeckwitt.videre.proxy

import okhttp3.HttpUrl

private val sliceFields = setOf("range", "sq", "segment", "segment_index", "start", "end")
private val rawMimePair = Regex("""/mime/(\w+)/(\w+)""")

/** Invidious accepts both query fields and /videoplayback/key/value pairs.
 * Keep duplicates so a caller checking an absolute byte range can reject ambiguity. */
internal fun mediaSliceParameters(url: HttpUrl): Map<String, List<String>> =
    mediaSliceParameters(url, includeContentLength = false)

internal fun mediaSliceParameters(url: HttpUrl, includeContentLength: Boolean): Map<String, List<String>> {
    val fields = mutableMapOf<String, MutableList<String>>()
    fun add(name: String, value: String?) {
        val field = name.lowercase()
        if (field in sliceFields || (includeContentLength && field == "clen")) {
            fields.getOrPut(field) { mutableListOf() }.add(value.orEmpty())
        }
    }
    for (i in 0 until url.querySize) add(url.queryParameterName(i), url.queryParameterValue(i))
    val route = url.pathSegments.indexOf("videoplayback")
    if (route >= 0 && route < url.pathSegments.lastIndex) {
        // The greedy route combines a literal mime/audio/mp4 before pairing
        // fields; an already-escaped mime/audio%2Fmp4 is one value.
        val path = url.encodedPath.replace(rawMimePair, "/mime/$1%2F$2")
        val parts = if (path == url.encodedPath) url.pathSegments
            else url.newBuilder().encodedPath(path).build().pathSegments
        val first = parts.indexOf("videoplayback") + 1
        for (i in first until parts.size step 2) add(parts[i], parts.getOrNull(i + 1))
    }
    return fields
}
