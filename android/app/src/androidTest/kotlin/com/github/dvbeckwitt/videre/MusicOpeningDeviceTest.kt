package com.github.dvbeckwitt.videre

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class MusicOpeningDeviceTest {
    @Test fun decodesRealAudioAndRejectsHeadersAlone() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val audio = LocalMusicWaveform(instrumentation.targetContext)
        for (name in listOf("tone.m4a", "tone.webm")) {
            val bytes = instrumentation.context.assets.open(name).use { it.readBytes() }
            assertTrue(name, audio.decodesOpening(bytes))
            assertFalse("$name header only", audio.decodesOpening(bytes.copyOf(32)))
        }
        assertFalse(audio.decodesOpening("<html>unavailable</html>".toByteArray()))
    }
}
