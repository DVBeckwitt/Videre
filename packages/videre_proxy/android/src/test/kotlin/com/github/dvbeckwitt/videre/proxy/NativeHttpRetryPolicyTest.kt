package com.github.dvbeckwitt.videre.proxy

import org.junit.Assert.assertFalse
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeHttpRetryPolicyTest {
    @Test fun `only explicit recording unavailable JSON identifies the missing media`() {
        val json = mapOf("Content-Type" to listOf("application/json; charset=utf-8"))
        val message = """{"error": "Video unavailable"}""".toByteArray()
        for (status in listOf(404, 410)) {
            assertTrue(NativeHttpRetryPolicy.isMissingUploadResponse(status, json, message))
            assertTrue(NativeHttpRetryPolicy.isMissingUploadResponse(status, json,
                "{\n\t\"error\" : \"Video unavailable\"\r\n}".toByteArray()))
            for (other in listOf("""{"error":"Not found"}""", """{"error":"Gateway authentication required"}""",
                    """{"error":"Video unavailable","status":"rateLimited"}""", """{"error":"Video unavailable"} trailing""",
                    """{"reason":"Video unavailable"}""", "Video unavailable", "<html>Video unavailable</html>")) {
                assertFalse(NativeHttpRetryPolicy.isMissingUploadResponse(status, json, other.toByteArray()))
            }
            assertFalse(NativeHttpRetryPolicy.isMissingUploadResponse(status, json + ("Retry-After" to listOf("5")), message))
            assertFalse(NativeHttpRetryPolicy.isMissingUploadResponse(status,
                mapOf("content-type" to listOf("application/json", "text/html")), message))
        }
        for (status in listOf(200, 401, 403, 429, 500, 503)) {
            assertFalse(NativeHttpRetryPolicy.isMissingUploadResponse(status, json, message))
        }
    }

    @Test fun `only missing media without gateway content or cooldown identifies the upload`() {
        for ((code, message) in listOf(404 to "Not Found", 410 to "410 Gone")) {
            assertTrue(NativeHttpRetryPolicy.isMissingUploadResponse(code, emptyMap(), byteArrayOf()))
            assertTrue(NativeHttpRetryPolicy.isMissingUploadResponse(code,
                mapOf("Content-Type" to listOf("text/plain; charset=utf-8")), message.toByteArray()))
            for (contentType in listOf("text/html", "application/json")) {
                assertFalse(NativeHttpRetryPolicy.isMissingUploadResponse(code,
                    mapOf("content-type" to listOf(contentType)), byteArrayOf()))
            }
            assertFalse(NativeHttpRetryPolicy.isMissingUploadResponse(code, emptyMap(), "<html>".toByteArray()))
            for (value in listOf("0", "", "invalid", "60")) {
                val headers = mapOf<String?, List<String>>("reTRY-after" to listOf(value))
                assertTrue(NativeHttpRetryPolicy.hasCooldown(code, headers))
                assertFalse(NativeHttpRetryPolicy.isMissingUploadResponse(code, headers, byteArrayOf()))
            }
        }
        for (code in listOf(302, 401, 403, 429, 500, 502, 503)) {
            assertFalse(NativeHttpRetryPolicy.isMissingUploadResponse(code, emptyMap(), byteArrayOf()))
            assertEquals(code == 429, NativeHttpRetryPolicy.hasCooldown(code, emptyMap()))
        }
    }

    @Test fun `only known transient HTTP statuses can enter native recovery`() {
        for (status in listOf(502, 503, 504)) {
            assertTrue(NativeHttpRetryPolicy.allowsTransientResponse(status, emptyMap()))
            assertTrue(NativeHttpRetryPolicy.allowsTransientResponse(status,
                mapOf(null to listOf("HTTP/1.1 fixture"), "Content-Type" to listOf("video/mp4"))))
        }
        for (status in listOf(200, 301, 401, 403, 404, 408, 429, 500, 501)) {
            assertFalse(NativeHttpRetryPolicy.allowsTransientResponse(status, emptyMap()))
        }
    }

    @Test fun `every advertised cooldown prevents immediate native recovery`() {
        for (status in listOf(502, 503, 504)) {
            for (name in listOf("Retry-After", "retry-after", "RETRY-AFTER")) {
                for (values in listOf(emptyList(), listOf(""), listOf("0"), listOf("60"),
                    listOf("invalid"), listOf("Wed, 21 Oct 2099 07:28:00 GMT"), listOf("0", "60"))) {
                    assertFalse("$status $name $values", NativeHttpRetryPolicy.allowsTransientResponse(status,
                        mapOf(name to values)))
                }
            }
        }
    }
}
