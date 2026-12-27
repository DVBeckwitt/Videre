package com.github.dvbeckwitt.videre

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class InstancePlayerTest {
    private val root = "https://instance.example"
    private val id = "aqz-KE_bpkQ"

    @Test fun onlyBuildsTheInstancePlayerWithItsPublicVideoAndMode() {
        val watch = "/watch?v=$id&quality=sabr&local=true"
        assertEquals(root + watch, instancePlayerUrl(root, id, false).toString())
        val installation = "$root:8443/one/two%20words"
        assertEquals(installation + watch + "&listen=1", instancePlayerUrl(installation, id, true).toString())
    }

    @Test fun rejectsCredentialsParametersAndAmbiguousBaseAddresses() {
        for (server in listOf(
            "", "http://instance.example", "https://@instance.example", "https://user:pass@instance.example",
            "https:///instance.example", "$root/one/../two", "$root\\other", "$root\n",
            "$root?key=value", "$root#fragment", "$root/path?", "$root/path#",
        )) {
            assertNull(server, instancePlayerUrl(server, id, false))
        }
    }

    @Test fun rejectsMissingNonVideoAndExtendedIdentifiers() {
        for (value in listOf("", "notAnId", "a/bcdefghij", "$id&v=another", "$id\n", "abcdefghijk1")) {
            assertNull(value, instancePlayerUrl(root, value, true))
        }
    }
}
