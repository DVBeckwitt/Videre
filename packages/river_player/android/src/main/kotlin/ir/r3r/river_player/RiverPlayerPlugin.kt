// Copyright 2017 The Chromium Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.
package ir.r3r.river_player

import android.app.Activity
import android.app.KeyguardManager
import android.app.PictureInPictureParams
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import android.util.LongSparseArray
import android.view.ViewTreeObserver
import androidx.core.content.ContextCompat
import ir.r3r.river_player.RiverPlayerCache.releaseCache
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.embedding.engine.plugins.FlutterPlugin.FlutterPluginBinding
import io.flutter.embedding.engine.loader.FlutterLoader
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.view.TextureRegistry
import java.lang.Exception
import java.util.HashMap

// The prepared source can gain selected-route presentation metadata. Everything
// affecting the decoder, starting position, transport or admitted account must match.
internal fun matchesPausedSource(prepared: Map<String, Any?>, selected: Map<String, Any?>): Boolean {
    if ((prepared["pausedPlaybackToken"] as? String).isNullOrEmpty()) return false
    val presentation = setOf(
        "showNotification", "title", "author", "imageUrl", "notificationChannelName", "activityName",
    )
    fun technical(source: Map<String, Any?>): Map<String, Any?> =
        source.filterKeys { it !in presentation }.mapValues { (key, value) ->
            if (key == "playbackCache" && value is Map<*, *>) {
                value.filterKeys { it != "pausedPlaybackToken" }
            } else value
        }
    return technical(prepared) == technical(selected)
}

internal class VideoOutputVisibility(
    private val canRender: () -> Boolean,
    private val onChange: (Boolean) -> Unit,
) {
    var enabled = false
        private set

    fun refresh() {
        val allowed = canRender()
        if (enabled == allowed) return
        enabled = allowed
        onChange(allowed)
    }

    // Unlock broadcasts can arrive before the keyguard is gone.
    fun restore() {
        if (!enabled) refresh()
    }
}

class RiverPlayerPlugin : FlutterPlugin, ActivityAware, MethodCallHandler {
    private val videoPlayers = LongSparseArray<RiverPlayer>()
    private val dataSources = LongSparseArray<Map<String, Any?>>()
    private var flutterState: FlutterState? = null
    private var currentNotificationTextureId: Long = -1
    private val mainHandler = Handler(Looper.getMainLooper())
    private var notificationRevision = 0L
    private var currentNotificationDataSource: Map<String, Any?>? = null
    private var activity: Activity? = null
    private var pipPlayer: RiverPlayer? = null
    private val checkPip = object : Runnable {
        override fun run() {
            if (pipPlayer == null) return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && activity?.isInPictureInPictureMode == true) {
                mainHandler.postDelayed(this, 100)
            } else {
                finishPip()
            }
        }
    }
    private val output = VideoOutputVisibility(::canRenderVideo) { enabled ->
        for (i in 0 until videoPlayers.size()) {
            videoPlayers.valueAt(i).onVideoOutputChanged(enabled)
        }
    }
    private val windowFocus = ViewTreeObserver.OnWindowFocusChangeListener { focused ->
        if (focused && videoPlayers.size() != 0) output.restore()
    }
    private val screenStateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (videoPlayers.size() != 0) output.refresh()
        }
    }

    private fun canRenderVideo(): Boolean {
        val context = flutterState?.applicationContext ?: return false
        return (context.getSystemService(Context.POWER_SERVICE) as PowerManager).isInteractive &&
            !(context.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager).isKeyguardLocked
    }

    override fun onAttachedToEngine(binding: FlutterPluginBinding) {
        val loader = FlutterLoader()
        flutterState = FlutterState(
            binding.applicationContext,
            binding.binaryMessenger, object : KeyForAssetFn {
                override fun get(asset: String?): String {
                    return loader.getLookupKeyForAsset(
                        asset!!
                    )
                }

            }, object : KeyForAssetAndPackageName {
                override fun get(asset: String?, packageName: String?): String {
                    return loader.getLookupKeyForAsset(
                        asset!!, packageName!!
                    )
                }
            },
            binding.textureRegistry
        )
        ContextCompat.registerReceiver(
            binding.applicationContext,
            screenStateReceiver,
            IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_SCREEN_ON)
                addAction(Intent.ACTION_USER_PRESENT)
            },
            // SystemUI sends the protected USER_PRESENT broadcast under its own UID.
            ContextCompat.RECEIVER_EXPORTED
        )
        flutterState?.startListening(this)
    }


    override fun onDetachedFromEngine(binding: FlutterPluginBinding) {
        onDetachedFromActivity()
        if (flutterState == null) {
            Log.wtf(TAG, "Detached from the engine before registering to it.")
        } else {
            binding.applicationContext.unregisterReceiver(screenStateReceiver)
        }
        disposeAllPlayers()
        releaseCache()
        flutterState?.stopListening()
        flutterState = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        val view = binding.activity.window.decorView
        view.viewTreeObserver.addOnWindowFocusChangeListener(windowFocus)
        if (view.hasWindowFocus()) windowFocus.onWindowFocusChanged(true)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activity?.window?.decorView?.viewTreeObserver?.removeOnWindowFocusChangeListener(windowFocus)
        activity = null
    }

    private fun disposeAllPlayers() {
        stopPipCheck()
        for (i in 0 until videoPlayers.size()) {
            videoPlayers.valueAt(i).dispose()
        }
        videoPlayers.clear()
        dataSources.clear()
        notificationRevision++
        currentNotificationTextureId = -1
        currentNotificationDataSource = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (flutterState == null || flutterState?.textureRegistry == null) {
            result.error("no_activity", "better_player plugin requires a foreground activity", null)
            return
        }
        when (call.method) {
            INIT_METHOD -> disposeAllPlayers()
            CREATE_METHOD -> {
                val state = flutterState!!
                val handle = state.textureRegistry!!.createSurfaceTexture()
                val eventChannel = EventChannel(
                    state.binaryMessenger, EVENTS_CHANNEL + handle.id()
                )
                var customDefaultLoadControl: CustomDefaultLoadControl? = null
                if (call.hasArgument(MIN_BUFFER_MS) && call.hasArgument(MAX_BUFFER_MS) &&
                    call.hasArgument(BUFFER_FOR_PLAYBACK_MS) &&
                    call.hasArgument(BUFFER_FOR_PLAYBACK_AFTER_REBUFFER_MS)
                ) {
                    customDefaultLoadControl = CustomDefaultLoadControl(
                        call.argument(MIN_BUFFER_MS),
                        call.argument(MAX_BUFFER_MS),
                        call.argument(BUFFER_FOR_PLAYBACK_MS),
                        call.argument(BUFFER_FOR_PLAYBACK_AFTER_REBUFFER_MS)
                    )
                }
                output.refresh()
                val player = RiverPlayer(
                    state.applicationContext, eventChannel, handle, customDefaultLoadControl,
                    output, result
                )
                videoPlayers.put(handle.id(), player)
            }
            PRE_CACHE_METHOD -> preCache(call, result)
            STOP_PRE_CACHE_METHOD -> stopPreCache(call, result)
            CLEAR_CACHE_METHOD -> clearCache(result)
            else -> {
                val textureId = (call.argument<Any>(TEXTURE_ID_PARAMETER) as Number?)!!.toLong()
                val player = videoPlayers[textureId]
                if (player == null) {
                    result.error(
                        "Unknown textureId",
                        "No video player associated with texture id $textureId",
                        null
                    )
                    return
                }
                onMethodCall(call, result, textureId, player)
            }
        }
    }

    private fun onMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
        textureId: Long,
        player: RiverPlayer
    ) {
        if (player.isPausedPreview && call.method != ADOPT_PAUSED_SOURCE_METHOD &&
            call.method != DISPOSE_METHOD) {
            result.error("PausedSourceUnavailable", "The paused video has not been selected.", null)
            return
        }
        when (call.method) {
            SET_DATA_SOURCE_METHOD -> {
                output.restore()
                setDataSource(call, result, textureId, player)
            }
            ADOPT_PAUSED_SOURCE_METHOD -> {
                val prepared = dataSources[textureId]
                val selected = call.argument<Map<String, Any?>>(DATA_SOURCE_PARAMETER)
                if (prepared == null || selected == null || !matchesPausedSource(prepared, selected)) {
                    player.logPausedPreview("adoptRejected", details = "reason=sourceMismatch")
                    result.error("PausedSourceUnavailable", "The selected paused video is unavailable.", null)
                    return
                }
                if (!player.adoptPausedSource()) {
                    result.error("PausedSourceUnavailable", "The selected paused video is unavailable.", null)
                    return
                }
                dataSources.put(textureId, selected)
                result.success(null)
            }
            SET_LOOPING_METHOD -> {
                player.setLooping(call.argument(LOOPING_PARAMETER)!!)
                result.success(null)
            }
            SET_VOLUME_METHOD -> {
                player.setVolume(call.argument(VOLUME_PARAMETER)!!)
                result.success(null)
            }
            PLAY_METHOD -> {
                player.play()
                requestNotification(textureId, player)
                result.success(null)
            }
            PAUSE_METHOD -> {
                player.pause()
                result.success(null)
            }
            SEEK_TO_METHOD -> {
                val location = (call.argument<Any>(LOCATION_PARAMETER) as Number?)!!.toInt()
                player.seekTo(location)
                result.success(null)
            }
            "startReversePlayback" -> {
                val rate = call.argument<Number>("rate")?.toDouble() ?: 0.0
                result.success(player.startReversePlayback(rate, call.argument<Boolean>("playAudio") == true))
            }
            "stopReversePlayback" -> {
                result.success(player.stopReversePlayback(
                    resume = call.argument<Boolean>("resume") == true,
                    commitTarget = call.argument<Boolean>("commitTarget") != false,
                ))
            }
            POSITION_METHOD -> {
                result.success(player.position)
                player.sendBufferingUpdate(false)
            }
            ABSOLUTE_POSITION_METHOD -> result.success(player.absolutePosition)
            SET_SPEED_METHOD, SET_PITCH_METHOD -> {
                val parameter = if (call.method == SET_SPEED_METHOD) SPEED_PARAMETER else PITCH_PARAMETER
                val value = call.argument<Number>(parameter)?.toDouble()
                if (value == null || !value.isFinite() || value <= 0 || !value.toFloat().isFinite() || value.toFloat() <= 0) {
                    result.error("InvalidPlaybackParameter", "Playback factor must be positive and finite", null)
                } else {
                    if (call.method == SET_SPEED_METHOD) player.setSpeed(value) else player.setPitch(value)
                    result.success(null)
                }
            }
            SET_TRACK_PARAMETERS_METHOD -> {
                player.setTrackParameters(
                    call.argument(WIDTH_PARAMETER)!!,
                    call.argument(HEIGHT_PARAMETER)!!,
                    call.argument(BITRATE_PARAMETER)!!
                )
                result.success(null)
            }
            "getDashVideoHeights" ->
                result.success(player.getDashVideoHeights(call.argument(KEY_PARAMETER)))
            "selectDashVideoHeight" ->
                result.success(player.selectDashVideoHeight(
                    call.argument(KEY_PARAMETER), call.argument(HEIGHT_PARAMETER)))
            ENABLE_PICTURE_IN_PICTURE_METHOD -> {
                enablePictureInPicture(player)
                result.success(null)
            }
            DISABLE_PICTURE_IN_PICTURE_METHOD -> {
                disablePictureInPicture(player)
                result.success(null)
            }
            IS_PICTURE_IN_PICTURE_SUPPORTED_METHOD -> result.success(
                isPictureInPictureSupported()
            )
            "getSelectedAudioTrack" -> result.success(player.selectedAudioTrack())
            SET_AUDIO_TRACK_METHOD -> {
                val name = call.argument<String?>(NAME_PARAMETER)
                val index = call.argument<Int?>(INDEX_PARAMETER)
                player.setAudioTrack(
                    name, index,
                    call.argument<String>("adaptationSetId"),
                    call.argument<String>("language"),
                    call.argument<Boolean>("isDash") ?: false
                ) { success -> result.success(success) }
            }
            SET_MIX_WITH_OTHERS_METHOD -> {
                val mixWitOthers = call.argument<Boolean?>(
                    MIX_WITH_OTHERS_PARAMETER
                )
                if (mixWitOthers != null) {
                    player.setMixWithOthers(mixWitOthers)
                }
                result.success(null)
            }
            DISPOSE_METHOD -> {
                dispose(player, textureId)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun setDataSource(
        call: MethodCall,
        result: MethodChannel.Result,
        textureId: Long,
        player: RiverPlayer
    ) {
        val dataSource = call.argument<Map<String, Any?>>(DATA_SOURCE_PARAMETER)!!
        val pausedPlaybackToken = dataSource["pausedPlaybackToken"] as? String
        if (pausedPlaybackToken != null &&
            (pausedPlaybackToken.isEmpty() || dataSources[textureId] != null ||
                dataSource[ASSET_PARAMETER] != null)) {
            player.logPausedPreview("failed", details = "reason=pluginSourceRejected")
            result.error("PausedSourceUnavailable", "The paused video source is unavailable.", null)
            return
        }
        dataSources.put(textureId, dataSource)
        player.videoOnly = dataSource["videoOnly"] == true
        val key = getParameter(dataSource, KEY_PARAMETER, "")
        val headers: Map<String, String> = getParameter(dataSource, HEADERS_PARAMETER, HashMap())
        val overriddenDuration: Number = getParameter(dataSource, OVERRIDDEN_DURATION_PARAMETER, 0)
        if (dataSource[ASSET_PARAMETER] != null) {
            val asset = getParameter(dataSource, ASSET_PARAMETER, "")
            val assetLookupKey: String = if (dataSource[PACKAGE_PARAMETER] != null) {
                val packageParameter = getParameter(
                    dataSource,
                    PACKAGE_PARAMETER,
                    ""
                )
                flutterState!!.keyForAssetAndPackageName[asset, packageParameter]
            } else {
                flutterState!!.keyForAsset[asset]
            }
            player.setDataSource(
                flutterState?.applicationContext!!,
                key,
                "asset:///$assetLookupKey",
                null,
                result,
                headers,
                false,
                0L,
                0L,
                overriddenDuration.toLong(),
                null,
                null, null, null
            )
        } else {
            val useCache = getParameter(dataSource, USE_CACHE_PARAMETER, false)
            val maxCacheSizeNumber: Number = getParameter(dataSource, MAX_CACHE_SIZE_PARAMETER, 0)
            val maxCacheFileSizeNumber: Number =
                getParameter(dataSource, MAX_CACHE_FILE_SIZE_PARAMETER, 0)
            val maxCacheSize = maxCacheSizeNumber.toLong()
            val maxCacheFileSize = maxCacheFileSizeNumber.toLong()
            val uri = getParameter(dataSource, URI_PARAMETER, "")
            val cacheKey = getParameter<String?>(dataSource, CACHE_KEY_PARAMETER, null)
            val formatHint = getParameter<String?>(dataSource, FORMAT_HINT_PARAMETER, null)
            val licenseUrl = getParameter<String?>(dataSource, LICENSE_URL_PARAMETER, null)
            val clearKey = getParameter<String?>(dataSource, DRM_CLEARKEY_PARAMETER, null)
            val drmHeaders: Map<String, String> =
                getParameter(dataSource, DRM_HEADERS_PARAMETER, HashMap())
            player.setDataSource(
                flutterState!!.applicationContext,
                key,
                uri,
                formatHint,
                result,
                headers,
                useCache,
                maxCacheSize,
                maxCacheFileSize,
                overriddenDuration.toLong(),
                licenseUrl,
                drmHeaders,
                cacheKey,
                clearKey,
                dataSource["inlineDashManifest"] as? String,
                (dataSource["initialPositionMs"] as? Number)?.toLong(),
                dataSource["fastDashStartupFallback"] == true,
                dataSource["initialDashHeight"] as? Int,
                (dataSource["retryDashTrackFromLoadId"] as? Number)?.toLong(),
                dataSource["playbackCache"] as? Map<*, *>,
                dataSource["mediaCompanions"] as? Map<*, *>,
                liveStream = dataSource["liveStream"] == true,
                podcast = dataSource["podcast"] == true,
                startPlaying = dataSource["startPlaying"] == true,
                pausedPlaybackToken = pausedPlaybackToken,
                onEarlyPlay = { requestNotification(textureId, player) }
            )
        }
    }

    /**
     * Start pre cache of video.
     *
     * @param call   - invoked method data
     * @param result - result which should be updated
     */
    private fun preCache(call: MethodCall, result: MethodChannel.Result) {
        val dataSource = call.argument<Map<String, Any?>>(DATA_SOURCE_PARAMETER)
        if (dataSource != null) {
            val maxCacheSizeNumber: Number =
                getParameter(dataSource, MAX_CACHE_SIZE_PARAMETER, 100 * 1024 * 1024)
            val maxCacheFileSizeNumber: Number =
                getParameter(dataSource, MAX_CACHE_FILE_SIZE_PARAMETER, 10 * 1024 * 1024)
            val maxCacheSize = maxCacheSizeNumber.toLong()
            val maxCacheFileSize = maxCacheFileSizeNumber.toLong()
            val preCacheSizeNumber: Number =
                getParameter(dataSource, PRE_CACHE_SIZE_PARAMETER, 3 * 1024 * 1024)
            val preCacheSize = preCacheSizeNumber.toLong()
            val uri = getParameter(dataSource, URI_PARAMETER, "")
            val cacheKey = getParameter<String?>(dataSource, CACHE_KEY_PARAMETER, null)
            val headers: Map<String, String> =
                getParameter(dataSource, HEADERS_PARAMETER, HashMap())
            RiverPlayer.preCache(
                flutterState?.applicationContext,
                uri,
                preCacheSize,
                maxCacheSize,
                maxCacheFileSize,
                headers,
                cacheKey,
                result
            )
        }
    }

    /**
     * Stop pre cache video process (if exists).
     *
     * @param call   - invoked method data
     * @param result - result which should be updated
     */
    private fun stopPreCache(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>(URL_PARAMETER)
        RiverPlayer.stopPreCache(flutterState?.applicationContext, url, result)
    }

    private fun clearCache(result: MethodChannel.Result) {
        RiverPlayer.clearCache(flutterState?.applicationContext, result)
    }

    private fun requestNotification(textureId: Long, player: RiverPlayer) {
        if (player.videoOnly || player.isPausedPreview) return
        val dataSource = dataSources[textureId] ?: return
        val revision = ++notificationRevision
        if (textureId == currentNotificationTextureId &&
            currentNotificationDataSource === dataSource) return
        val showNotification = getParameter(dataSource, SHOW_NOTIFICATION_PARAMETER, false)
        if (!showNotification && currentNotificationDataSource == null) return
        player.requestNotificationAfterPlayback {
            mainHandler.post {
                val state = flutterState ?: return@post
                if (revision != notificationRevision ||
                    videoPlayers[textureId] !== player ||
                    dataSources[textureId] !== dataSource) return@post
                try {
                    videoPlayers[currentNotificationTextureId]?.disposeRemoteNotifications()
                    currentNotificationDataSource = if (showNotification) dataSource else null
                    currentNotificationTextureId = if (showNotification) textureId else -1
                    if (showNotification) {
                        player.setupPlayerNotification(
                            state.applicationContext,
                            getParameter(dataSource, TITLE_PARAMETER, ""),
                            getParameter(dataSource, AUTHOR_PARAMETER, ""),
                            getParameter(dataSource, IMAGE_URL_PARAMETER, ""),
                            getParameter<String?>(dataSource, NOTIFICATION_CHANNEL_NAME_PARAMETER, null),
                            getParameter(dataSource, ACTIVITY_NAME_PARAMETER, "MainActivity")
                        )
                    }
                } catch (exception: Exception) {
                    currentNotificationDataSource = null
                    currentNotificationTextureId = -1
                    Log.e(TAG, "SetupNotification failed", exception)
                }
            }
        }
    }
    @Suppress("UNCHECKED_CAST")
    private fun <T> getParameter(parameters: Map<String, Any?>?, key: String, defaultValue: T): T {
        if (parameters?.containsKey(key) == true) {
            val value = parameters[key]
            if (value != null) {
                return value as T
            }
        }
        return defaultValue
    }


    private fun isPictureInPictureSupported(): Boolean {
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            activity?.packageManager?.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE) == true
    }

    private fun enablePictureInPicture(player: RiverPlayer) {
        val host = activity ?: return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (pipPlayer === player && host.isInPictureInPictureMode) return
        finishPip()
        player.setupMediaSession(host.applicationContext)
        host.enterPictureInPictureMode(PictureInPictureParams.Builder().build())
        pipPlayer = player
        mainHandler.post(checkPip)
        player.onPictureInPictureStatusChanged(true)
    }

    private fun disablePictureInPicture(player: RiverPlayer) {
        if (pipPlayer !== player) return
        activity?.moveTaskToBack(false)
        finishPip()
    }

    private fun finishPip() {
        val player = pipPlayer ?: return
        stopPipCheck()
        player.onPictureInPictureStatusChanged(false)
        player.disposeMediaSession()
    }

    private fun stopPipCheck() {
        mainHandler.removeCallbacks(checkPip)
        pipPlayer = null
    }

    private fun dispose(player: RiverPlayer, textureId: Long) {
        if (pipPlayer === player) stopPipCheck()
        player.dispose()
        videoPlayers.remove(textureId)
        dataSources.remove(textureId)
        if (currentNotificationTextureId == textureId) {
            currentNotificationTextureId = -1
            currentNotificationDataSource = null
        }
    }

    private interface KeyForAssetFn {
        operator fun get(asset: String?): String
    }

    private interface KeyForAssetAndPackageName {
        operator fun get(asset: String?, packageName: String?): String
    }

    private class FlutterState(
        val applicationContext: Context,
        val binaryMessenger: BinaryMessenger,
        val keyForAsset: KeyForAssetFn,
        val keyForAssetAndPackageName: KeyForAssetAndPackageName,
        val textureRegistry: TextureRegistry?
    ) {
        private val methodChannel: MethodChannel = MethodChannel(binaryMessenger, CHANNEL)

        fun startListening(methodCallHandler: RiverPlayerPlugin?) {
            methodChannel.setMethodCallHandler(methodCallHandler)
        }

        fun stopListening() {
            methodChannel.setMethodCallHandler(null)
        }

    }

    companion object {
        private const val TAG = "BetterPlayerPlugin"
        private const val CHANNEL = "better_player_channel"
        private const val EVENTS_CHANNEL = "better_player_channel/videoEvents"
        private const val DATA_SOURCE_PARAMETER = "dataSource"
        private const val KEY_PARAMETER = "key"
        private const val HEADERS_PARAMETER = "headers"
        private const val USE_CACHE_PARAMETER = "useCache"
        private const val ASSET_PARAMETER = "asset"
        private const val PACKAGE_PARAMETER = "package"
        private const val URI_PARAMETER = "uri"
        private const val FORMAT_HINT_PARAMETER = "formatHint"
        private const val TEXTURE_ID_PARAMETER = "textureId"
        private const val LOOPING_PARAMETER = "looping"
        private const val VOLUME_PARAMETER = "volume"
        private const val LOCATION_PARAMETER = "location"
        private const val SPEED_PARAMETER = "speed"
        private const val PITCH_PARAMETER = "pitch"
        private const val WIDTH_PARAMETER = "width"
        private const val HEIGHT_PARAMETER = "height"
        private const val BITRATE_PARAMETER = "bitrate"
        private const val SHOW_NOTIFICATION_PARAMETER = "showNotification"
        private const val TITLE_PARAMETER = "title"
        private const val AUTHOR_PARAMETER = "author"
        private const val IMAGE_URL_PARAMETER = "imageUrl"
        private const val NOTIFICATION_CHANNEL_NAME_PARAMETER = "notificationChannelName"
        private const val OVERRIDDEN_DURATION_PARAMETER = "overriddenDuration"
        private const val NAME_PARAMETER = "name"
        private const val INDEX_PARAMETER = "index"
        private const val LICENSE_URL_PARAMETER = "licenseUrl"
        private const val DRM_HEADERS_PARAMETER = "drmHeaders"
        private const val DRM_CLEARKEY_PARAMETER = "clearKey"
        private const val MIX_WITH_OTHERS_PARAMETER = "mixWithOthers"
        const val URL_PARAMETER = "url"
        const val PRE_CACHE_SIZE_PARAMETER = "preCacheSize"
        const val MAX_CACHE_SIZE_PARAMETER = "maxCacheSize"
        const val MAX_CACHE_FILE_SIZE_PARAMETER = "maxCacheFileSize"
        const val HEADER_PARAMETER = "header_"
        const val FILE_PATH_PARAMETER = "filePath"
        const val ACTIVITY_NAME_PARAMETER = "activityName"
        const val MIN_BUFFER_MS = "minBufferMs"
        const val MAX_BUFFER_MS = "maxBufferMs"
        const val BUFFER_FOR_PLAYBACK_MS = "bufferForPlaybackMs"
        const val BUFFER_FOR_PLAYBACK_AFTER_REBUFFER_MS = "bufferForPlaybackAfterRebufferMs"
        const val CACHE_KEY_PARAMETER = "cacheKey"
        private const val INIT_METHOD = "init"
        private const val CREATE_METHOD = "create"
        private const val SET_DATA_SOURCE_METHOD = "setDataSource"
        private const val ADOPT_PAUSED_SOURCE_METHOD = "adoptPausedSource"
        private const val SET_LOOPING_METHOD = "setLooping"
        private const val SET_VOLUME_METHOD = "setVolume"
        private const val PLAY_METHOD = "play"
        private const val PAUSE_METHOD = "pause"
        private const val SEEK_TO_METHOD = "seekTo"
        private const val POSITION_METHOD = "position"
        private const val ABSOLUTE_POSITION_METHOD = "absolutePosition"
        private const val SET_SPEED_METHOD = "setSpeed"
        private const val SET_PITCH_METHOD = "setPitch"
        private const val SET_TRACK_PARAMETERS_METHOD = "setTrackParameters"
        private const val SET_AUDIO_TRACK_METHOD = "setAudioTrack"
        private const val ENABLE_PICTURE_IN_PICTURE_METHOD = "enablePictureInPicture"
        private const val DISABLE_PICTURE_IN_PICTURE_METHOD = "disablePictureInPicture"
        private const val IS_PICTURE_IN_PICTURE_SUPPORTED_METHOD = "isPictureInPictureSupported"
        private const val SET_MIX_WITH_OTHERS_METHOD = "setMixWithOthers"
        private const val CLEAR_CACHE_METHOD = "clearCache"
        private const val DISPOSE_METHOD = "dispose"
        private const val PRE_CACHE_METHOD = "preCache"
        private const val STOP_PRE_CACHE_METHOD = "stopPreCache"
    }
}
