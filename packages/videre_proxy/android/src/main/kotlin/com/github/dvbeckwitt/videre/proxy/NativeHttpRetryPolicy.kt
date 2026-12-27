package com.github.dvbeckwitt.videre.proxy

import android.net.Uri
import androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException

/** Native player errors expose admission, not a server-cooldown scheduler. */
object NativeHttpRetryPolicy {
    // Accept the single Invidious error object. A generic JSON error from a
    // gateway, proxy, or missing endpoint cannot identify a recording.
    private val missingVideoJson = Regex("""[ \t\r\n]*\{[ \t\r\n]*"error"[ \t\r\n]*:[ \t\r\n]*"Video unavailable"[ \t\r\n]*\}[ \t\r\n]*""")

    /** Delay advertised to Music preparation and standby, including errors
     * wrapped by the player. An unreadable Retry-After still imposes a hold. */
    @JvmStatic
    fun retryAfterMillis(error: Throwable): Long? {
        for (cause in generateSequence(error) { it.cause }.take(16)) {
            if (cause is NerdVpnAccessRequired && cause.state == "rateLimited") return 30_000L
            if (cause is CompanionMusicOpeningCooldown) return cause.millis
            if (cause !is InvalidResponseCodeException) continue
            retryAfterMillis(cause.responseCode, cause.headerFields)?.let { return it }
        }
        return null
    }

    @JvmStatic
    fun hasCooldown(status: Int, headers: Map<out String?, List<String>>): Boolean =
        status == 429 || headers.keys.any { it.equals("Retry-After", ignoreCase = true) }

    internal fun retryAfterMillis(status: Int, headers: Map<out String?, List<String>>): Long? {
        if (!hasCooldown(status, headers)) return null
        val header = headers.entries.firstOrNull { it.key.equals("Retry-After", true) }
        val seconds = header?.value?.singleOrNull()?.let(::nerdVpnRetryAfterSeconds)
        return (seconds ?: 30L).coerceAtMost(Int.MAX_VALUE.toLong()) * 1000L
    }

    @JvmStatic
    fun isMissingUploadResponse(status: Int, headers: Map<out String?, List<String>>, body: ByteArray): Boolean {
        if (status !in setOf(404, 410) || body.size > 80 || hasCooldown(status, headers)) return false
        val types = headers.filterKeys { it.equals("Content-Type", ignoreCase = true) }.values.flatten()
            .map { it.substringBefore(';').trim().lowercase() }
        if (types.isNotEmpty() && types.all { it == "application/json" }) {
            return missingVideoJson.matches(body.toString(Charsets.US_ASCII))
        }
        if (types.any {
                it != "text/plain" && it != "application/octet-stream" &&
                    !it.startsWith("audio/") && !it.startsWith("video/")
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
    fun blocksRecovery(status: Int, headers: Map<String?, List<String>>): Boolean =
        hasCooldown(status, headers) || headers.keys.any {
            it.equals("WWW-Authenticate", true) || it.equals("Proxy-Authenticate", true)
        }

    @JvmStatic
    fun allowsTransientResponse(status: Int, headers: Map<String?, List<String>>): Boolean =
        status in 502..504 && !blocksRecovery(status, headers)
}
