package com.github.dvbeckwitt.videre.proxy

import android.content.Context
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.util.UUID
import java.security.GeneralSecurityException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class PlaybackSyncSecretsDeviceTest {
    @Test fun credentialsSurviveReopenAndAreBoundToTheOriginalProfile() {
        val target = InstrumentationRegistry.getInstrumentation().targetContext
        val store = PlaybackSyncSecrets(target)
        val preferences = target.getSharedPreferences(PLAYBACK_SYNC_PREFERENCES, Context.MODE_PRIVATE)
        val first = "fixture-${UUID.randomUUID()}"
        val second = "fixture-${UUID.randomUUID()}"
        val fixture = """{"url":"https://playback.invalid/dav","password":"demo-only","pairing":"fixture-key"}"""

        try {
            store.write(first, fixture)
            val ciphertext = checkNotNull(preferences.getString(first, null))
            assertFalse(ciphertext.contains("playback.invalid"))
            assertFalse(ciphertext.contains("demo-only"))
            assertFalse(ciphertext.contains("fixture-key"))

            val reopened = PlaybackSyncSecrets(target)
            assertEquals(fixture, reopened.read(first))
            assertNull(reopened.read(second))
            store.write(first, fixture)
            assertNotEquals(ciphertext, preferences.getString(first, null))

            assertTrue(preferences.edit().putString(second, ciphertext).commit())
            assertThrows(GeneralSecurityException::class.java) { reopened.read(second) }

            store.remove(first)
            assertNull(reopened.read(first))
        } finally {
            store.remove(first)
            store.remove(second)
        }
    }
}
