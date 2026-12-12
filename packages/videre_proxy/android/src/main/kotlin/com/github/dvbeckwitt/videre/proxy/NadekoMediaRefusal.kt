package com.github.dvbeckwitt.videre.proxy

import android.net.Uri
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException
import java.io.IOException
import okhttp3.HttpUrl
import okhttp3.Interceptor
import okhttp3.Response

/** The operator's documented refusal on the media endpoint. */
class NadekoMediaRefusal private constructor() : IOException("Nadeko media endpoint disabled") {
    companion object {
        @JvmStatic
        fun isPresent(error: Throwable): Boolean =
            generateSequence(error) { it.cause }.take(16).any { it is NadekoMediaRefusal }

        private fun isNadeko(url: HttpUrl): Boolean =
            url.isHttps && url.host == "inv.nadeko.net" && url.port == 443 &&
                url.username.isEmpty() && url.password.isEmpty()

        internal fun matches(scope: SelectedOriginScope, response: Response): Boolean {
            val url = response.request.url
            return scope.media && isNadeko(scope.origin) && isNadeko(url) &&
                url.encodedPath == "/videoplayback" && response.code == 403 &&
                response.header("Retry-After") == null &&
                response.header("WWW-Authenticate") == null &&
                response.header("Proxy-Authenticate") == null &&
                (response.body?.contentType()?.let { it.type == "text" && it.subtype == "plain" } != false) &&
                hasRefusalBody(response)
        }

        private fun hasRefusalBody(response: Response): Boolean {
            return try {
                val body = response.peekBody(32).bytes()
                body.size < 32 && body.toString(Charsets.US_ASCII).trim() == "Endpoint disabled"
            } catch (_: IOException) {
                false
            }
        }

        internal val interceptor = Interceptor { chain ->
            val request = chain.request()
            val response = chain.proceed(request)
            val scope = request.tag(SelectedOriginScope::class.java)
            if (scope != null && matches(scope, response)) {
                response.close()
                // Keep an HTTP 403 in the chain for both players' retry classifiers.
                throw InvalidResponseCodeException(403, "Forbidden", NadekoMediaRefusal(),
                    emptyMap(), DataSpec(Uri.parse("https://inv.nadeko.net/videoplayback")), byteArrayOf())
            }
            response
        }
    }
}
