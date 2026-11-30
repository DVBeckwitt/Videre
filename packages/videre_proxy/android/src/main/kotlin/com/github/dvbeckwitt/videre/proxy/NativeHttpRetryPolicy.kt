package com.github.dvbeckwitt.videre.proxy

import android.net.Uri
import androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException

/** Native player errors expose admission, not a server-cooldown scheduler. */
object NativeHttpRetryPolicy {
    /** Delay advertised to Music preparation and standby, including errors
     * wrapped by the player. An unreadable Retry-After still imposes a hold. */
    @JvmStatic
    fun retryAfterMillis(error: Throwable): Long? {
        for (cause in generateSequence(error) { it.cause }.take(16)) {
            if (cause is NerdVpnAccessRequired && cause.state == "rateLimited") return 30_000L
            if (cause !is InvalidResponseCodeException) continue
            val header = cause.headerFields.entries.firstOrNull { it.key.equals("Retry-After", true) }
            if (hasCooldown(cause.responseCode, cause.headerFields)) {
                val seconds = header?.value?.singleOrNull()?.let(::nerdVpnRetryAfterSeconds)
                return (seconds ?: 30L).coerceAtMost(Int.MAX_VALUE.toLong()) * 1000L
            }
        }
        return null
    }

    @JvmStatic
    fun hasCooldown(status: Int, headers: Map<out String?, List<String>>): Boolean =
        status == 429 || headers.keys.any { it.equals("Retry-After", ignoreCase = true) }

    @JvmStatic
    fun isMissingUploadResponse(status: Int, headers: Map<out String?, List<String>>, body: ByteArray): Boolean {
        if (status !in setOf(404, 410) || body.size > 80 || hasCooldown(status, headers)) return false
        val types = headers.filterKeys { it.equals("Content-Type", ignoreCase = true) }.values.flatten()
        if (types.any {
                val type = it.substringBefore(';').trim().lowercase()
                type != "text/plain" && type != "application/octet-stream" &&
                    !type.startsWith("audio/") && !type.startsWith("video/")
            }) return false
        val message = body.toString(Charsets.US_ASCII).trim().lowercase()
        return message.isEmpty() || when (status) {
            404 -> message == "not found" || message == "404 not found"
            else -> message == "gone" || message == "410 gone"
        }
    }

    /** Only an explicit refusal of the exact progressive media URL qualifies. */
    @JvmStatic
    fun isMissingProgressiveUpload(uri: Uri, response: InvalidResponseCodeException): Boolean =
        uri == response.dataSpec.uri && uri.scheme in setOf("https", "http") &&
            uri.host != null && uri.userInfo == null && "videoplayback" in uri.pathSegments &&
            response.cause == null &&
            isMissingUploadResponse(response.responseCode, response.headerFields, response.responseBody)

    @JvmStatic
    fun allowsTransientResponse(status: Int, headers: Map<String?, List<String>>): Boolean =
        status in setOf(502, 503, 504) && !hasCooldown(status, headers)
}
