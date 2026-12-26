package com.github.dvbeckwitt.videre

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LocalMusicTrackLookupDeviceTest {
    @Test fun followsIndexReplacementSelectionAndRemoval() {
        val cache = InstrumentationRegistry.getInstrumentation().targetContext.cacheDir
        val file = File.createTempFile("lookup", ".json", cache)
        val other = File.createTempFile("lookup", ".json", cache)
        val lookup = LocalMusicTrackLookup()
        val source = "content://test/root"
        val uri = "$source/track"
        fun publish(target: File, name: String): LocalMusicRow {
            val track = LocalMusicRow(uri, name, 1, 2, 3, false, false, null, null)
            LocalMusicIndex(target).write(source, LocalMusicSnapshot(mapOf(uri to track)))
            return track
        }
        try {
            val first = publish(file, "one.mp3")
            assertEquals(first, lookup.read(file, source, uri))
            assertNull(lookup.read(file, source, "$uri/unknown"))
            val time = file.lastModified()
            val second = publish(file, "two.mp3")
            check(file.setLastModified(time))
            assertEquals(second, lookup.read(file, source, uri))
            assertNull(lookup.read(file, "$source/other", uri))
            assertEquals(second, lookup.read(file, source, uri))
            assertEquals(publish(other, "new.mp3"), lookup.read(other, source, uri))
            assertEquals(second, lookup.read(file, source, uri))
            LocalMusicIndex(file).clear()
            assertNull(lookup.read(file, source, uri))
        } finally {
            LocalMusicIndex(file).clear()
            LocalMusicIndex(other).clear()
        }
    }
}
