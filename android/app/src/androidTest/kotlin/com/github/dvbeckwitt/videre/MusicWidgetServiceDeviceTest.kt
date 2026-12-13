package com.github.dvbeckwitt.videre

import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class MusicWidgetServiceDeviceTest {
    @Test fun homeWidgetHandlesMissingManager() {
        verifyRefreshWithoutManager(
            MusicHomeWidgetProvider(),
            "com.github.dvbeckwitt.videre.music_widget.TRANSPORT",
            "videre-widget:/missing/play",
        )
    }

    @Test fun lyricsWidgetHandlesMissingManager() {
        verifyRefreshWithoutManager(
            MusicLyricsWidgetProvider(),
            "com.github.dvbeckwitt.videre.music_lyrics_widget.SEEK",
            "videre-music-lyrics-widget:/missing/0",
        )
    }

    private fun verifyRefreshWithoutManager(
        provider: AppWidgetProvider,
        action: String,
        uri: String,
    ) {
        val target = InstrumentationRegistry.getInstrumentation().targetContext
        var lookups = 0
        val context = object : ContextWrapper(target) {
            override fun getSystemService(name: String): Any? {
                if (name == Context.APPWIDGET_SERVICE) {
                    lookups++
                    return null
                }
                return super.getSystemService(name)
            }
        }
        // A stale widget action refreshes the launcher without controlling playback.
        provider.onReceive(context, Intent(action, Uri.parse(uri)))
        assertEquals(1, lookups)
    }
}
