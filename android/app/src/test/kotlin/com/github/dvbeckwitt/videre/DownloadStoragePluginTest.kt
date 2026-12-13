package com.github.dvbeckwitt.videre

import java.io.FileNotFoundException
import java.io.IOException
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class DownloadStoragePluginTest {
    @Test fun removedChildNeedsParentConfirmationForBothProviderExceptionTypes() {
        for (error in listOf(FileNotFoundException(), IllegalArgumentException())) {
            var confirmed = false
            assertFalse(checkDocumentChild({ throw error }, { confirmed = true }))
            assertTrue(confirmed)
        }
    }

    @Test fun android16UnknownChildPreservesProviderFailureWhenParentCannotConfirmAbsence() {
        assertThrows(IOException::class.java) {
            checkDocumentChild({ throw IllegalArgumentException() }, { throw IOException() })
        }
    }

    @Test fun revokedPermissionNeverBecomesAMissingFile() {
        assertThrows(SecurityException::class.java) {
            checkDocumentChild({ throw SecurityException() }, { error("unexpected parent lookup") })
        }
    }
}
