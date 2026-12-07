package com.github.dvbeckwitt.videre.proxy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class GatewayCookieBackupTest {
    private val host = "music.example"
    private val expires = "Wed, 21 Oct 2015 07:28:00 GMT"

    @Test
    fun hostOnlyReplayRetainsAbsoluteExpiryAndCookieProtections() {
        val line = "gateway=test; domain=$host; path=/api; expires=$expires; secure; httponly; samesite=lax"
        val cookie = gatewayBackupCookie(line, host, 0)
        assertEquals(
            "gateway=test; path=/api; expires=$expires; secure; httponly; samesite=lax",
            cookie?.setCookieValue,
        )
    }

    @Test
    fun exactDomainCookieRetainsItsDomain() {
        val line = "gateway=test; domain=.$host; path=/; expires=$expires"
        assertEquals(line, gatewayBackupCookie(line, host, 0)?.setCookieValue)
    }

    @Test
    fun ineligibleCookiesCannotWidenScopeOrRestartExpiry() {
        val line = "gateway=test; domain=$host; path=/; expires=$expires"
        for (cookie in listOf(
            line.replace(host, ".example"),
            line.replace(host, "other.example"),
            line.replace("path=/", "path=/; path=/new"),
            "$line; partitioned",
            "gateway=test; domain=$host; path=/",
            "gateway=test; domain=$host; path=/; max-age=7200",
            line + 10.toChar(),
        )) {
            assertNull(gatewayBackupCookie(cookie, host, 0))
        }
        assertNull(gatewayBackupCookie(line, host, Long.MAX_VALUE))
    }
}
