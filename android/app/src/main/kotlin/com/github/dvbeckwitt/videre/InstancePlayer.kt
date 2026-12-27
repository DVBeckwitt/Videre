package com.github.dvbeckwitt.videre

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import androidx.browser.customtabs.CustomTabsClient
import androidx.browser.customtabs.CustomTabsIntent
import androidx.lifecycle.Lifecycle
import com.github.dvbeckwitt.videre.proxy.ProxyDataSource
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

private val publicVideoId = Regex("[a-zA-Z0-9_-]{11}")

internal fun instancePlayerUrl(server: String, videoId: String, audio: Boolean): HttpUrl? {
    if (!publicVideoId.matches(videoId)) return null
    val base = server.toHttpUrlOrNull() ?: return null
    if (!base.isHttps || base.username.isNotEmpty() || base.password.isNotEmpty() ||
        base.query != null || base.fragment != null || server != base.toString().removeSuffix("/")) return null
    return base.newBuilder().addPathSegment("watch")
        .addQueryParameter("v", videoId)
        .addQueryParameter("quality", "sabr")
        .addQueryParameter("local", "true")
        .apply { if (audio) addQueryParameter("listen", "1") }
        .build()
}

internal fun MainActivity.openInstancePlayer(arguments: Any?): Boolean {
    if (isFinishing || isDestroyed || !hasWindowFocus() || isInPictureInPictureMode ||
        lifecycle.currentState != Lifecycle.State.RESUMED) return false
    val args = arguments as? Map<*, *> ?: return false
    val url = instancePlayerUrl(
        args["server"] as? String ?: return false,
        args["videoId"] as? String ?: return false,
        args["audio"] as? Boolean ?: return false,
    ) ?: return false
    return try {
        val browser = CustomTabsClient.getPackageName(this, null) ?: return false
        val tab = CustomTabsIntent.Builder().build()
        tab.intent.setPackage(browser).addFlags(Intent.FLAG_ACTIVITY_NO_USER_ACTION)
        if (!ProxyDataSource.mayOpenInstancePlayer(url)) return false
        tab.launchUrl(this, Uri.parse(url.toString()))
        true
    } catch (_: ActivityNotFoundException) {
        false
    } catch (_: SecurityException) {
        false
    }
}
