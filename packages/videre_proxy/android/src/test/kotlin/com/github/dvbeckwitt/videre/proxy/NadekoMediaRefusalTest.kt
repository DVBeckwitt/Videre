package com.github.dvbeckwitt.videre.proxy

import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NadekoMediaRefusalTest {
    private val origin = "https://inv.nadeko.net"
    private val path = "/videoplayback"
    private val refusal = "Endpoint disabled"
    private val player = SelectedOriginScope(origin.toHttpUrl(), media = true)

    private fun response(
        url: String = origin + path,
        code: Int = 403,
        message: String = refusal,
        contentType: String = "text/plain",
        header: String? = null,
    ): Response = Response.Builder()
        .request(Request.Builder().url(url).build())
        .protocol(Protocol.HTTP_1_1)
        .code(code)
        .message("fixture")
        .body(message.toResponseBody(contentType.toMediaType()))
        .apply { if (header != null) header(header, "fixture") }
        .build()

    @Test fun exactMediaRefusalMatches() {
        response(url = "$origin:443$path?itag=140", message = "$refusal\r\n").use {
            assertTrue(NadekoMediaRefusal.matches(player, it))
        }
    }

    @Test fun genericRefusalsAndOtherEndpointsDoNotMatch() {
        listOf(
            response(code = 401),
            response(code = 429),
            response(message = "Forbidden"),
            response(message = "$refusal for this recording"),
            response(message = refusal.padEnd(40)),
            response(contentType = "text/html"),
            response(header = "Retry-After"),
            response(header = "WWW-Authenticate"),
            response(url = "$origin/api/v1/videos/fixture"),
            response(url = "https://inv.nadeko.net.evil.test$path"),
            response(url = "https://inv.nadeko.net:8443$path"),
            response(url = "http://inv.nadeko.net$path"),
        ).forEach { it.use { assertFalse(NadekoMediaRefusal.matches(player, it)) } }
    }

    @Test fun metadataAndOtherSelectedOriginsDoNotMatch() {
        response().use {
            assertFalse(NadekoMediaRefusal.matches(player.copy(media = false), it))
            assertFalse(NadekoMediaRefusal.matches(
                player.copy(origin = "https://elsewhere.invalid".toHttpUrl()), it))
        }
    }
}
