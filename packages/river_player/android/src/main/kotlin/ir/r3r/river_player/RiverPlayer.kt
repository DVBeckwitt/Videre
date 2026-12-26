package ir.r3r.river_player

import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import ir.r3r.river_player.DataSourceUtils.getUserAgent
import ir.r3r.river_player.DataSourceUtils.isHTTP
import ir.r3r.river_player.DataSourceUtils.getDataSourceFactory
import io.flutter.plugin.common.EventChannel
import io.flutter.view.TextureRegistry.SurfaceTextureEntry
import io.flutter.plugin.common.MethodChannel

// import com.google.android.exoplayer2.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector

//import com.google.android.exoplayer2.ui.PlayerNotificationManager
import androidx.media3.ui.PlayerNotificationManager

import android.support.v4.media.session.MediaSessionCompat

//import com.google.android.exoplayer2.drm.DrmSessionManager
import androidx.media3.exoplayer.drm.DrmSessionManager

import androidx.work.WorkManager
import androidx.work.WorkInfo

//import com.google.android.exoplayer2.drm.HttpMediaDrmCallback
import androidx.media3.exoplayer.drm.HttpMediaDrmCallback

import com.github.dvbeckwitt.videre.proxy.NerdVpnMediaLoadErrorPolicy
import com.github.dvbeckwitt.videre.proxy.AudioTimestampRenderersFactory
import com.github.dvbeckwitt.videre.proxy.ProxyDataSource
import com.github.dvbeckwitt.videre.proxy.MediaOriginFailure
import com.github.dvbeckwitt.videre.proxy.NadekoMediaRefusal
import com.github.dvbeckwitt.videre.proxy.PlaybackMediaCache
import com.github.dvbeckwitt.videre.proxy.PlaybackCacheRequest
import androidx.media3.exoplayer.hls.HlsDataSourceFactory

//import com.google.android.exoplayer2.drm.DefaultDrmSessionManager
import androidx.media3.exoplayer.drm.DefaultDrmSessionManager

//import com.google.android.exoplayer2.drm.FrameworkMediaDrm
import androidx.media3.exoplayer.drm.FrameworkMediaDrm

//import com.google.android.exoplayer2.drm.UnsupportedDrmException
import androidx.media3.exoplayer.drm.UnsupportedDrmException

//import com.google.android.exoplayer2.drm.DummyExoMediaDrm
import androidx.media3.exoplayer.drm.DummyExoMediaDrm

//import com.google.android.exoplayer2.drm.LocalMediaDrmCallback
import androidx.media3.exoplayer.drm.LocalMediaDrmCallback

//import com.google.android.exoplayer2.source.MediaSource
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.LoadEventInfo
import androidx.media3.exoplayer.source.MediaLoadData
import androidx.media3.exoplayer.analytics.AnalyticsListener

//import com.google.android.exoplayer2.source.ClippingMediaSource
import androidx.media3.exoplayer.source.ClippingMediaSource

//import com.google.android.exoplayer2.ui.PlayerNotificationManager.MediaDescriptionAdapter
import androidx.media3.ui.PlayerNotificationManager.MediaDescriptionAdapter

//import com.google.android.exoplayer2.ui.PlayerNotificationManager.BitmapCallback
import androidx.media3.ui.PlayerNotificationManager.BitmapCallback

import androidx.work.OneTimeWorkRequest
import android.support.v4.media.session.PlaybackStateCompat
import android.support.v4.media.MediaMetadataCompat
import android.util.Log
import android.view.Choreographer
import android.view.Surface
import androidx.lifecycle.Observer


//import com.google.android.exoplayer2.source.smoothstreaming.SsMediaSource
import androidx.media3.exoplayer.smoothstreaming.SsMediaSource

//import com.google.android.exoplayer2.source.smoothstreaming.DefaultSsChunkSource
import androidx.media3.exoplayer.smoothstreaming.DefaultSsChunkSource

//import com.google.android.exoplayer2.source.dash.DashMediaSource
import androidx.media3.exoplayer.dash.DashMediaSource
import androidx.media3.exoplayer.dash.manifest.DashManifestParser

//import com.google.android.exoplayer2.source.dash.DefaultDashChunkSource
import androidx.media3.exoplayer.dash.DefaultDashChunkSource

//import com.google.android.exoplayer2.source.hls.HlsMediaSource
import androidx.media3.exoplayer.hls.HlsMediaSource

//import com.google.android.exoplayer2.source.ProgressiveMediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource

//import com.google.android.exoplayer2.extractor.DefaultExtractorsFactory
import androidx.media3.extractor.DefaultExtractorsFactory


import io.flutter.plugin.common.EventChannel.EventSink
import androidx.work.Data
import androidx.media3.common.C
import androidx.media3.common.ColorInfo

//import com.google.android.exoplayer2.ExoPlayer
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink

//import com.google.android.exoplayer2.LoadControl

import androidx.media3.common.Player

//import com.google.android.exoplayer2.DefaultLoadControl

import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.MediaItem
import androidx.media3.common.ParserException
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Timeline
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.AudioAttributes
import androidx.media3.common.Format

//import com.google.android.exoplayer2.drm.DrmSessionManagerProvider
import androidx.media3.exoplayer.drm.DrmSessionManagerProvider

//import com.google.android.exoplayer2.ext.mediasession.MediaSessionConnector
import androidx.media3.session.MediaSession

import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.TrackSelectionParameters

// import com.google.android.exoplayer2.upstream.DataSource
import androidx.media3.datasource.DataSource

//import com.google.android.exoplayer2.upstream.DefaultDataSource

//import com.google.android.exoplayer2.util.Util
import androidx.media3.common.util.Util

import java.io.File
import java.io.IOException
import java.lang.Exception
import java.lang.IllegalStateException
import java.util.*
import kotlin.math.max
import kotlin.math.min

internal fun TrackSelectionParameters.withDashVideoHeight(
    height: Int?, supportedHeights: List<Int>?
): TrackSelectionParameters? {
    if (supportedHeights == null || height == null ||
        (height != 0 && height !in supportedHeights)) return null
    // Limit adaptive selection just as at startup. Pinning one representation
    // would prevent Media3 from dropping to a lower bitrate as bandwidth falls.
    return buildUpon()
        .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
        .setMaxVideoSize(Int.MAX_VALUE, if (height == 0) Int.MAX_VALUE else height)
        .setMaxVideoBitrate(Int.MAX_VALUE)
        .build()
}

internal class RiverPlayer(
    private val context: Context,
    private val eventChannel: EventChannel,
    private val textureEntry: SurfaceTextureEntry,
    customDefaultLoadControl: CustomDefaultLoadControl?,
    videoOutputEnabled: Boolean,
    result: MethodChannel.Result
) {
    private val exoPlayer: ExoPlayer?
    private val eventSink = QueuingEventSink()
    private val trackSelector: DefaultTrackSelector = DefaultTrackSelector(context)
    private val loadControl: RewindResumeLoadControl
    private var isInitialized = false
    private var podcastAudioPolicy = false
    @Volatile private var watchVodPcm = false
    private var mixWithOthers = true
    private var handlesAudioFocus = false
    private val audioAttributes = AudioAttributes.Builder().setContentType(
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP)
            C.CONTENT_TYPE_MOVIE else C.CONTENT_TYPE_MUSIC
    ).build()
    var videoOnly = false
        set(value) {
            if (field == value) return
            field = value
            trackSelector.setParameters(
                trackSelector.buildUponParameters().setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, value)
            )
        }
    private var dashStartupRetry: DashStartupLoadErrorPolicy? = null
    private var hadInitialDashHeight = false
    private var isDashSource = false
    private var surface: Surface? = null
    private var attachedSurface: Surface? = null
    private var videoOutputEnabled = false
    private var reverseAllowed = false
    private var reverseOutputClosing = false
    private var disposed = false
    @Volatile private var reverseFrames: ReverseVideoFrames? = null
    private var bridgeInput: Surface? = null
    private var reverseRun: ReverseRun? = null
    private var reverseDecoder: ReverseWindowDecoder? = null
    private var reverseBackfill: ReverseBackfill? = null
    private val reverseAudio = VideoRewindAudio(captureEnabled = false)
    private val reverseFrameCallback = Choreographer.FrameCallback(::renderReverseFrame)
    private var key: String? = null
    private var reportInitialPosition = false
    private var startupPlayRequested = false
    private val pausedPreviewHandler = Handler(Looper.getMainLooper())
    private val pausedPreviewTimeout = Runnable { expirePausedPreview("timeout") }
    private var pausedPreview: PausedPreview? = null
    private var pausedDashHeightFloor: PausedDashHeightFloor? = null
    private var restoreAdaptiveAfterPositionMs: Long? = null
    val isPausedPreview: Boolean get() = pausedPreview != null

    private data class MediaSourcePlan(
        val create: (DashStartupLoadErrorPolicy?) -> MediaSource,
        val inlineVideoHeights: List<Int>,
    )

    private class PausedPreview(
        val markReady: () -> Boolean,
        val promote: () -> Boolean,
        val openMediaSource: () -> MediaSource,
    ) {
        val readiness = PausedVideoReadiness()
        var quality: PausedDashHeightFloor? = null
        var readyFormat: Format? = null
        var expired = false
    }

    private var notificationAfterPlayback: (() -> Unit)? = null
    private var playerNotificationManager: PlayerNotificationManager? = null
    private var refreshHandler: Handler? = null
    private var refreshRunnable: Runnable? = null
    private var exoPlayerEventListener: Player.Listener? = null
    private var bitmap: Bitmap? = null
    private var mediaSession: MediaSessionCompat? = null
    private var drmSessionManager: DrmSessionManager? = null
    private val workManager by lazy { WorkManager.getInstance(context) }
    private val removeArtworkObservers = HashMap<UUID, () -> Unit>()
    private var lastSendBufferedPosition = 0L

    init {
        loadControl = RewindResumeLoadControl(customDefaultLoadControl ?: CustomDefaultLoadControl())
        // Apply rate changes at the mixer, so queued PCM does not prolong a
        // temporary speed boost after the user releases the player surface.
        exoPlayer = ExoPlayer.Builder(
            context,
            object : AudioTimestampRenderersFactory(context) {
                override fun buildAudioSink(
                    context: Context,
                    enableFloatOutput: Boolean,
                    enableAudioTrackPlaybackParams: Boolean
                ): AudioSink {
                    val sink = DefaultAudioSink.Builder(context)
                        .setEnableFloatOutput(enableFloatOutput)
                        .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
                        .setAudioTrackProvider(WatchAudioTrackProvider { watchVodPcm })
                        .build()
                    return reverseAudio.wrapAudioSink(sink)
                }
            }.setEnableAudioTrackPlaybackParams(true)
        )
            .setTrackSelector(trackSelector)
            .setLoadControl(loadControl)
            .setAudioAttributes(audioAttributes, false)
            .build()
        setupVideoPlayer(eventChannel, textureEntry, videoOutputEnabled, result)
    }

    fun setDataSource(
        context: Context,
        key: String?,
        dataSource: String?,
        formatHint: String?,
        result: MethodChannel.Result,
        headers: Map<String, String>?,
        useCache: Boolean,
        maxCacheSize: Long,
        maxCacheFileSize: Long,
        overriddenDuration: Long,
        licenseUrl: String?,
        drmHeaders: Map<String, String>?,
        cacheKey: String?,
        clearKey: String?,
        inlineDashManifest: String? = null,
        initialPositionMs: Long? = null,
        fastDashStartupFallback: Boolean = false,
        initialDashHeight: Int? = null,
        retryDashTrackFromLoadId: Long? = null,
        playbackCache: Map<*, *>? = null,
        mediaCompanions: Map<*, *>? = null,
        liveStream: Boolean = false,
        podcast: Boolean = false,
        startPlaying: Boolean = false,
        pausedPlaybackToken: String? = null,
        onEarlyPlay: (() -> Unit)? = null
    ) {
        if (isPausedPreview || (pausedPlaybackToken != null &&
                (this.key != null || !videoOutputEnabled || videoOnly || liveStream ||
                    podcast || startPlaying || handlesAudioFocus ||
                    !licenseUrl.isNullOrEmpty() || !clearKey.isNullOrEmpty() ||
                    initialPositionMs == null ||
                    (formatHint != FORMAT_OTHER &&
                        (formatHint != FORMAT_DASH || inlineDashManifest.isNullOrEmpty()))))) {
            logPausedPreview("failed", details = "reason=sourceMode")
            result.error("PausedSourceUnavailable", "The paused video source is unavailable.", null)
            return
        }
        restorePausedDashHeightFloor()
        notificationAfterPlayback = null
        if (startupPlayRequested) {
            startupPlayRequested = false
            exoPlayer?.pause()
        }
        endReversePlayback(resume = false, settle = false)
        loadControl.cancelRewindResume()
        reverseFrames?.clearHistory()
        reverseAudio.clear()
        val uri = Uri.parse(dataSource)
        if (pausedPlaybackToken != null && !isHTTP(uri)) {
            logPausedPreview("failed", details = "reason=scheme")
            result.error("PausedSourceUnavailable", "The paused video source is unavailable.", null)
            return
        }
        val boundCache = if (pausedPlaybackToken == null) playbackCache else
            playbackCache.orEmpty() + ("pausedPlaybackToken" to pausedPlaybackToken)
        var dataSourceFactory: DataSource.Factory?
        var markReady: (() -> Boolean)? = null
        var promote: (() -> Boolean)? = null
        val userAgent = getUserAgent(headers)
        val localPodcast = uri.scheme == "file" && uri.authority.isNullOrEmpty() &&
                uri.path?.startsWith('/') == true
        if (podcast && ((!isHTTP(uri) && !localPodcast) || formatHint != FORMAT_OTHER || inlineDashManifest != null ||
                !licenseUrl.isNullOrEmpty() || !clearKey.isNullOrEmpty() || useCache ||
                playbackCache != null || mediaCompanions != null)) {
            result.error("InvalidPodcastSource", "Invalid publisher media source.", null)
            return
        }
        if (licenseUrl != null && licenseUrl.isNotEmpty()) {
            val httpMediaDrmCallback =
                HttpMediaDrmCallback(licenseUrl,
                    ProxyDataSource.factory(userAgent, drmHeaders, licenseUrl))
            if (drmHeaders != null) {
                for ((drmKey, drmValue) in drmHeaders) {
                    httpMediaDrmCallback.setKeyRequestProperty(drmKey, drmValue)
                }
            }
            if (Util.SDK_INT < 18) {
                Log.e(TAG, "Protected content not supported on API levels below 18")
                drmSessionManager = null
            } else {
                val drmSchemeUuid = Util.getDrmUuid("widevine")
                if (drmSchemeUuid != null) {
                    drmSessionManager = DefaultDrmSessionManager.Builder()
                        .setUuidAndExoMediaDrmProvider(
                            drmSchemeUuid
                        ) { uuid: UUID? ->
                            try {
                                val mediaDrm = FrameworkMediaDrm.newInstance(uuid!!)
                                // Force L3.
                                mediaDrm.setPropertyString("securityLevel", "L3")
                                return@setUuidAndExoMediaDrmProvider mediaDrm
                            } catch (e: UnsupportedDrmException) {
                                return@setUuidAndExoMediaDrmProvider DummyExoMediaDrm()
                            }
                        }
                        .setMultiSession(false)
                        .build(httpMediaDrmCallback)
                }
            }
        } else if (clearKey != null && clearKey.isNotEmpty()) {
            drmSessionManager = if (Util.SDK_INT < 18) {
                Log.e(TAG, "Protected content not supported on API levels below 18")
                null
            } else {
                DefaultDrmSessionManager.Builder()
                    .setUuidAndExoMediaDrmProvider(
                        C.CLEARKEY_UUID,
                        FrameworkMediaDrm.DEFAULT_PROVIDER
                    ).build(LocalMediaDrmCallback(clearKey.toByteArray()))
            }
        } else {
            drmSessionManager = null
        }
        val companions = mediaCompanions?.takeIf { isHTTP(uri) }
        if (podcast && isHTTP(uri)) {
            try {
                dataSourceFactory = ProxyDataSource.podcastFactory("Videre-Podcasts", dataSource)
            } catch (error: Exception) {
                result.error("InvalidPodcastSource", "Invalid publisher media URL.", null)
                return
            }
        } else if (isHTTP(uri)) {
            if (pausedPlaybackToken == null) {
                dataSourceFactory = ProxyDataSource.factory(userAgent, headers, dataSource, companions)
            } else {
                try {
                    dataSourceFactory = ProxyDataSource.playbackFactory(
                        userAgent, headers, dataSource, companions, pausedPlaybackToken
                    )
                    markReady = ProxyDataSource.pausedPlaybackReady(pausedPlaybackToken)
                    promote = ProxyDataSource.pausedPlaybackPromotion(pausedPlaybackToken)
                } catch (_: Exception) {
                    logPausedPreview("failed", details = "reason=grantRejected")
                    result.error("PausedSourceUnavailable", "The paused video source is unavailable.", null)
                    return
                }
            }
            if (companions == null && boundCache == null && useCache && maxCacheSize > 0 && maxCacheFileSize > 0) {
                dataSourceFactory = CacheDataSourceFactory(
                    context,
                    maxCacheSize,
                    maxCacheFileSize,
                    dataSourceFactory
                )
            }
        } else {
            dataSourceFactory = ProxyDataSource.withLocalSources(context,
                getDataSourceFactory(userAgent, headers, dataSource))
        }
        val startupRetry = if (fastDashStartupFallback && isHTTP(uri) && formatHint == FORMAT_DASH) {
            DashStartupLoadErrorPolicy(uri)
        } else null
        val createPlaybackSource: (DashStartupLoadErrorPolicy?) -> MediaSource
        val mediaPlan: MediaSourcePlan
        val playbackSource = try {
            mediaPlan = mediaSourceFactory(
                uri, dataSourceFactory, formatHint, cacheKey, context, inlineDashManifest, boundCache, companions
            )
            createPlaybackSource = { startupPolicy ->
                val source = mediaPlan.create(startupPolicy)
                if (overriddenDuration == 0L) source else ClippingMediaSource(source, 0, overriddenDuration * 1000)
            }
            createPlaybackSource(startupRetry)
        } catch (error: Exception) {
            if (pausedPlaybackToken != null) {
                logPausedPreview("failed", details = "reason=manifestRejected")
            }
            if (inlineDashManifest == null) throw error
            // Parser errors can contain signed media URLs from the manifest.
            result.error(
                "InvalidDashManifest",
                "Could not open the supplied DASH manifest.",
                if (error is ParserException) mapOf("instanceRetryable" to true) else null
            )
            return
        }
        val dashHeight = initialDashHeight?.takeIf { it >= 0 && isHTTP(uri) && formatHint == FORMAT_DASH }
        val preserveDashTrack = dashHeight != null && hadInitialDashHeight &&
            retryDashTrackFromLoadId != null && this.key == "load:$retryDashTrackFromLoadId"
        val wasDashSource = isDashSource
        startupPlayRequested = startPlaying && this.key == null && isHTTP(uri) &&
            initialPositionMs != null && !podcast && !liveStream && !videoOnly && !handlesAudioFocus &&
            licenseUrl.isNullOrEmpty() && clearKey.isNullOrEmpty() &&
            (formatHint == FORMAT_OTHER || (formatHint == FORMAT_DASH && inlineDashManifest != null))
        this.key = key
        isInitialized = false
        isDashSource = formatHint == FORMAT_DASH
        if (promote != null && markReady != null) {
            pausedPreview = PausedPreview(
                markReady,
                promote,
            ) { createPlaybackSource(null) }
            pausedPreview?.readiness?.attachOutput(attachedSurface)
            loadControl.beginPausedPreview()
            exoPlayer?.volume = 0f
            pausedPreviewHandler.postDelayed(pausedPreviewTimeout, PAUSED_PREVIEW_TIMEOUT_MS)
            logPausedPreview("prepareRequested", details = "expectedHeight=" + dashHeight)
            attachPausedLoadDiagnostics()
        }
        watchVodPcm = !podcast && !liveStream && !videoOnly && drmSessionManager == null
        if (podcastAudioPolicy != podcast) {
            podcastAudioPolicy = podcast
            exoPlayer?.setHandleAudioBecomingNoisy(podcast)
            updateAudioFocusPolicy()
        }
        dashStartupRetry = startupRetry
        reportInitialPosition = initialPositionMs != null
        if (!preserveDashTrack) {
            if (dashHeight != null && dashHeight > 0) {
                setTrackParameters(Int.MAX_VALUE, dashHeight, Int.MAX_VALUE)
            } else if (dashHeight != null || hadInitialDashHeight) {
                setTrackParameters(0, 0, 0)
            } else if (wasDashSource) {
                trackSelector.setParameters(trackSelector.buildUponParameters()
                    .clearOverridesOfType(C.TRACK_TYPE_VIDEO))
            }
        }
        if (isPausedPreview && dashHeight != null && dashHeight > 0) {
            // A manual quality caps ordinary adaptive playback. During the
            // opening, choose the requested height so an initial lower
            // adaptive estimate cannot make an otherwise valid preview fail.
            val normalParameters = trackSelector.parameters
            val floor = PausedDashHeightFloor(normalParameters, dashHeight)
            pausedPreview?.quality = floor
            val previewParameters = floor.select(normalParameters, mediaPlan.inlineVideoHeights)
            if (previewParameters === normalParameters) {
                logPausedPreview("qualityFallback", details = "reason=manifestHeightUnavailable")
            } else {
                pausedDashHeightFloor = floor
                trackSelector.setParameters(previewParameters)
            }
        }
        hadInitialDashHeight = dashHeight != null
        val reverseEligible = !videoOnly && !liveStream && drmSessionManager == null
        val previousDecoder = reverseDecoder
        previousDecoder?.close()
        reverseDecoder = if (reverseEligible && !isPausedPreview)
            ReverseWindowDecoder(context) { createPlaybackSource(null) } else null
        configureReverseOutput(reverseEligible, previousDecoder)
        applyVideoOutput()
        ++audioSelectionGeneration
        trackSelector.setParameters(trackSelector.buildUponParameters()
            .clearOverridesOfType(C.TRACK_TYPE_AUDIO))
        if (initialPositionMs != null) {
            exoPlayer?.setMediaSource(playbackSource, initialPositionMs.coerceAtLeast(0L))
        } else {
            exoPlayer?.setMediaSource(playbackSource)
        }
        if (startupPlayRequested) {
            exoPlayer?.play()
            onEarlyPlay?.invoke()
        }
        val preview = pausedPreview
        if (preview != null) {
            preview.readiness.configureSource()
            preparePausedPreviewIfOutputReady()
        } else {
            exoPlayer?.prepare()
        }
        result.success(null)
    }

    private fun preparePausedPreviewIfOutputReady() {
        val preview = pausedPreview ?: return
        if (disposed || preview.expired || !videoOutputEnabled ||
            !preview.readiness.beginPreparation()) return
        logPausedPreview("prepareDispatched")
        exoPlayer?.prepare()
    }

    private fun reportPausedPreviewReady() {
        val preview = pausedPreview ?: return
        val player = exoPlayer ?: return
        if (disposed || preview.expired || isInitialized || !preview.readiness.hasRenderedFrame ||
            player.playWhenReady || player.playbackState != Player.STATE_READY) return
        val format = player.videoFormat ?: return
        if (player.isCurrentMediaItemLive) {
            expirePausedPreview("live")
            return
        }
        if (preview.quality?.acceptsDecodedHeight(format.height) == false) {
            expirePausedPreview("heightMismatch")
            return
        }
        loadControl.holdPausedPreview()
        if (!preview.markReady()) {
            expirePausedPreview("grantReadyRejected")
            return
        }
        pausedPreviewHandler.removeCallbacks(pausedPreviewTimeout)
        pausedPreviewHandler.postDelayed(pausedPreviewTimeout, PAUSED_PREVIEW_TIMEOUT_MS)
        preview.readyFormat = format
        isInitialized = true
        logPausedPreview("ready", player)
        sendInitialized()
    }

    fun logPausedPreview(
        phase: String,
        player: ExoPlayer? = exoPlayer,
        details: String? = null,
        frameProven: Boolean? = null,
    ) {
        if (!Log.isLoggable(PAUSED_PREVIEW_TAG, Log.DEBUG)) return
        Log.d(PAUSED_PREVIEW_TAG, "$phase texture=" + textureEntry.id() +
            " video=" + player?.videoFormat?.id?.toIntOrNull() +
            " audio=" + player?.audioFormat?.id?.toIntOrNull() +
            " height=" + player?.videoFormat?.height + " positionMs=" + player?.currentPosition +
            " state=" + player?.playbackState + " bufferedMs=" + player?.totalBufferedDuration +
            " surface=" + (attachedSurface != null) +
            " frame=" + (frameProven ?: (pausedPreview?.readiness?.hasRenderedFrame == true)) +
            (details?.let { " $it" } ?: ""))
    }

    /** Numeric Media3 load receipts distinguish valid range headers from completed extractor input. */
    private fun attachPausedLoadDiagnostics() {
        if (!Log.isLoggable(PAUSED_PREVIEW_TAG, Log.DEBUG)) return
        exoPlayer?.addAnalyticsListener(object : AnalyticsListener {
            override fun onLoadStarted(
                eventTime: AnalyticsListener.EventTime,
                loadEventInfo: LoadEventInfo,
                mediaLoadData: MediaLoadData,
            ) = logPausedLoad("loadStarted", loadEventInfo, mediaLoadData)

            override fun onLoadCompleted(
                eventTime: AnalyticsListener.EventTime,
                loadEventInfo: LoadEventInfo,
                mediaLoadData: MediaLoadData,
            ) = logPausedLoad("loadCompleted", loadEventInfo, mediaLoadData)

            override fun onLoadCanceled(
                eventTime: AnalyticsListener.EventTime,
                loadEventInfo: LoadEventInfo,
                mediaLoadData: MediaLoadData,
            ) = logPausedLoad("loadCanceled", loadEventInfo, mediaLoadData)

            override fun onLoadError(
                eventTime: AnalyticsListener.EventTime,
                loadEventInfo: LoadEventInfo,
                mediaLoadData: MediaLoadData,
                error: IOException,
                wasCanceled: Boolean,
            ) = logPausedLoad("loadError", loadEventInfo, mediaLoadData,
                " error=" + error.javaClass.simpleName.ifEmpty { "unknown" } +
                    " canceled=" + wasCanceled)
        })
    }

    private fun logPausedLoad(
        phase: String,
        load: LoadEventInfo,
        media: MediaLoadData,
        error: String = "",
    ) {
        if (disposed || !isPausedPreview || !Log.isLoggable(PAUSED_PREVIEW_TAG, Log.DEBUG)) return
        logPausedPreview(phase, details = "task=" + load.loadTaskId +
            " dataType=" + media.dataType + " trackType=" + media.trackType +
            " itag=" + media.trackFormat?.id?.toIntOrNull() +
            " offset=" + load.dataSpec.position + " requested=" + load.dataSpec.length +
            " bytes=" + load.bytesLoaded + " loadMs=" + load.loadDurationMs + error)
    }

    private fun expirePausedPreview(reason: String, error: PlaybackException? = null) {
        val preview = pausedPreview ?: return
        if (disposed || preview.expired) return
        preview.expired = true
        pausedPreviewHandler.removeCallbacks(pausedPreviewTimeout)
        loadControl.holdPausedPreview()
        if (Log.isLoggable(PAUSED_PREVIEW_TAG, Log.DEBUG)) {
            val failure = error?.let {
                val causes = generateSequence<Throwable>(it) { cause -> cause.cause }
                    .take(5).joinToString(",") { cause -> cause.javaClass.simpleName }
                " errorCode=" + it.errorCode + " causes=" + causes
            }.orEmpty()
            logPausedPreview("failed", details = "reason=$reason$failure")
        }
        exoPlayer?.stop()
        eventSink.error("PausedSourceUnavailable", "The paused video source is unavailable.", mapOf("key" to key))
    }

    fun adoptPausedSource(): Boolean {
        val preview = pausedPreview
        val player = exoPlayer
        val rejected = when {
            disposed || preview == null || player == null -> "unavailable"
            preview.expired -> "expired"
            !isInitialized -> "notInitialized"
            !preview.readiness.hasRenderedFrame -> "frameMissing"
            !videoOutputEnabled || !preview.readiness.hasOutput -> "noOutput"
            player.playbackState != Player.STATE_READY -> "notReady"
            player.playWhenReady -> "playRequested"
            player.isCurrentMediaItemLive -> "live"
            player.videoFormat != preview.readyFormat -> "formatChanged"
            !preview.promote() -> "grantRejected"
            else -> null
        }
        if (rejected != null || player == null || preview == null) {
            logPausedPreview("adoptRejected", details = "reason=$rejected")
            return false
        }
        pausedPreviewHandler.removeCallbacks(pausedPreviewTimeout)
        pausedPreview = null
        if (pausedDashHeightFloor != null) {
            restoreAdaptiveAfterPositionMs = player.currentPosition
        }
        player.volume = 1f
        if (reverseAllowed) {
            reverseAudio.captureEnabled = true
            reverseFrames?.captureEnabled = true
            reverseDecoder = ReverseWindowDecoder(context, preview.openMediaSource)
        }
        updateAudioFocusPolicy()
        loadControl.finishPausedPreview()
        logPausedPreview("adopted", player, frameProven = true)
        return true
    }

    fun setupPlayerNotification(
        context: Context, title: String, author: String?,
        imageUrl: String?, notificationChannelName: String?,
        activityName: String
    ) {
        val mediaDescriptionAdapter: MediaDescriptionAdapter = object : MediaDescriptionAdapter {
            override fun getCurrentContentTitle(player: Player): String {
                return title
            }

            @SuppressLint("UnspecifiedImmutableFlag")
            override fun createCurrentContentIntent(player: Player): PendingIntent? {
                val packageName = context.applicationContext.packageName
                val notificationIntent = Intent()
                notificationIntent.setClassName(
                    packageName,
                    "$packageName.$activityName"
                )
                notificationIntent.flags = (Intent.FLAG_ACTIVITY_CLEAR_TOP
                        or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                return PendingIntent.getActivity(
                    context, 0,
                    notificationIntent,
                    PendingIntent.FLAG_IMMUTABLE
                )
            }

            override fun getCurrentContentText(player: Player): String? {
                return author
            }

            override fun getCurrentLargeIcon(
                player: Player,
                callback: BitmapCallback
            ): Bitmap? {
                if (imageUrl.isNullOrBlank()) {
                    return null
                }
                if (bitmap != null) {
                    return bitmap
                }
                val imageWorkRequest = OneTimeWorkRequest.Builder(ImageWorker::class.java)
                    .addTag(imageUrl)
                    .setInputData(
                        Data.Builder()
                            .putString(RiverPlayerPlugin.URL_PARAMETER, imageUrl)
                            .build()
                    )
                    .build()
                workManager.enqueue(imageWorkRequest)
                val workInfoObserver = Observer { workInfo: WorkInfo? ->
                    try {
                        if (workInfo != null) {
                            val state = workInfo.state
                            if (state == WorkInfo.State.SUCCEEDED) {
                                val outputData = workInfo.outputData
                                val filePath =
                                    outputData.getString(RiverPlayerPlugin.FILE_PATH_PARAMETER)
                                //Bitmap here is already processed and it's very small, so it won't
                                //break anything.
                                bitmap = BitmapFactory.decodeFile(filePath)
                                bitmap?.let { bitmap ->
                                    callback.onBitmap(bitmap)
                                }
                            }
                            if (state == WorkInfo.State.SUCCEEDED || state == WorkInfo.State.CANCELLED || state == WorkInfo.State.FAILED) {
                                removeArtworkObservers.remove(imageWorkRequest.id)?.invoke()
                            }
                        }
                    } catch (exception: Exception) {
                        Log.e(TAG, "Image select error: $exception")
                    }
                }
                val workerUuid = imageWorkRequest.id
                val workInfo = workManager.getWorkInfoByIdLiveData(workerUuid)
                removeArtworkObservers[workerUuid] = { workInfo.removeObserver(workInfoObserver) }
                workInfo.observeForever(workInfoObserver)
                return null
            }
        }
        var playerNotificationChannelName = notificationChannelName
        if (notificationChannelName == null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val importance = NotificationManager.IMPORTANCE_LOW
                val channel = NotificationChannel(
                    DEFAULT_NOTIFICATION_CHANNEL,
                    DEFAULT_NOTIFICATION_CHANNEL, importance
                )
                channel.description = DEFAULT_NOTIFICATION_CHANNEL
                val notificationManager = context.getSystemService(
                    NotificationManager::class.java
                )
                notificationManager.createNotificationChannel(channel)
                playerNotificationChannelName = DEFAULT_NOTIFICATION_CHANNEL
            }
        }

        playerNotificationManager = PlayerNotificationManager.Builder(
            context, NOTIFICATION_ID,
            playerNotificationChannelName!!
        ).setMediaDescriptionAdapter(mediaDescriptionAdapter).build()

        playerNotificationManager?.apply {

            exoPlayer?.let {
                setPlayer(ForwardingPlayer(exoPlayer))
                setUseNextAction(false)
                setUsePreviousAction(false)
                setUseStopAction(false)
            }

            setupMediaSession(context)?.let {
                setMediaSessionToken(it.sessionToken)
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
            refreshHandler = Handler(Looper.getMainLooper())
            refreshRunnable = Runnable {
                val playbackState: PlaybackStateCompat = if (exoPlayer?.isPlaying == true) {
                    PlaybackStateCompat.Builder()
                        .setActions(PlaybackStateCompat.ACTION_SEEK_TO)
                        .setState(PlaybackStateCompat.STATE_PLAYING, position, 1.0f)
                        .build()
                } else {
                    PlaybackStateCompat.Builder()
                        .setActions(PlaybackStateCompat.ACTION_SEEK_TO)
                        .setState(PlaybackStateCompat.STATE_PAUSED, position, 1.0f)
                        .build()
                }
                mediaSession?.setPlaybackState(playbackState)
                refreshHandler?.postDelayed(refreshRunnable!!, 1000)
            }
            refreshHandler?.postDelayed(refreshRunnable!!, 0)
        }
        exoPlayerEventListener = object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                updateNotificationDuration()
            }
        }
        updateNotificationDuration()
        exoPlayerEventListener?.let { exoPlayerEventListener ->
            exoPlayer?.addListener(exoPlayerEventListener)
        }
    }

    private fun updateNotificationDuration() {
        mediaSession?.setMetadata(
            MediaMetadataCompat.Builder()
                .putLong(MediaMetadataCompat.METADATA_KEY_DURATION, getDuration())
                .build()
        )
    }

    fun requestNotificationAfterPlayback(request: () -> Unit) {
        if (exoPlayer?.isPlaying == true) {
            request()
        } else {
            notificationAfterPlayback = request
        }
    }

    fun disposeRemoteNotifications() {
        exoPlayerEventListener?.let { exoPlayerEventListener ->
            exoPlayer?.removeListener(exoPlayerEventListener)
        }
        if (refreshHandler != null) {
            refreshHandler?.removeCallbacksAndMessages(null)
            refreshHandler = null
            refreshRunnable = null
        }
        if (playerNotificationManager != null) {
            playerNotificationManager?.setPlayer(null)
        }
        playerNotificationManager = null
        exoPlayerEventListener = null
        removeArtworkObservers.values.forEach { it() }
        removeArtworkObservers.clear()
        bitmap = null
    }

    private fun mediaSourceFactory(
        uri: Uri,
        mediaDataSourceFactory: DataSource.Factory,
        formatHint: String?,
        cacheKey: String?,
        context: Context,
        inlineDashManifest: String?,
        playbackCache: Map<*, *>?,
        mediaCompanions: Map<*, *>?
    ): MediaSourcePlan {
        val type: Int
        if (formatHint == null) {
            var lastPathSegment = uri.lastPathSegment
            if (lastPathSegment == null) {
                lastPathSegment = ""
            }
            type = Util.inferContentType(lastPathSegment)
        } else {
            type = when (formatHint) {
                FORMAT_SS -> C.TYPE_SS
                FORMAT_DASH -> C.TYPE_DASH
                FORMAT_HLS -> C.TYPE_HLS
                FORMAT_OTHER -> C.TYPE_OTHER
                else -> -1
            }
        }
        val mediaItemBuilder = MediaItem.Builder()
        mediaItemBuilder.setUri(uri)
        if (!cacheKey.isNullOrEmpty()) {
            mediaItemBuilder.setCustomCacheKey(cacheKey)
        }


        val admittedCache = if (isHTTP(uri) || playbackCache?.get("download") is Map<*, *>) playbackCache else null
        fun sourceFactory(request: PlaybackCacheRequest): DataSource.Factory =
            PlaybackMediaCache.factory(context, mediaDataSourceFactory, uri.toString(), admittedCache, request, mediaCompanions)
        fun manifestFactory(): DataSource.Factory {
            val factory = sourceFactory(PlaybackCacheRequest.BYPASS)
            return if (mediaCompanions == null && playbackCache?.get("pausedPlaybackToken") == null)
                ProxyDataSource.withLocalSources(context, factory) else factory
        }
        val mediaFactory = when (type) {
            C.TYPE_SS -> SsMediaSource.Factory(
                DefaultSsChunkSource.Factory(sourceFactory(PlaybackCacheRequest.ADAPTIVE_MEDIA)),
                manifestFactory()
            )

            C.TYPE_DASH -> DashMediaSource.Factory(
                DefaultDashChunkSource.Factory(sourceFactory(PlaybackCacheRequest.ADAPTIVE_MEDIA)),
                manifestFactory()
            )

            C.TYPE_HLS -> {
                // Keep the source's admission epochs even when a later playlist
                // creates a new chunk reader after an account/proxy transition.
                val media = sourceFactory(PlaybackCacheRequest.ADAPTIVE_MEDIA)
                val other = sourceFactory(PlaybackCacheRequest.BYPASS)
                HlsMediaSource.Factory(HlsDataSourceFactory { dataType ->
                    if (PlaybackMediaCache.requestForMedia3DataType(dataType) == PlaybackCacheRequest.ADAPTIVE_MEDIA)
                        media.createDataSource() else other.createDataSource()
                })
            }

            C.TYPE_OTHER -> ProgressiveMediaSource.Factory(
                sourceFactory(PlaybackCacheRequest.PROGRESSIVE),
                DefaultExtractorsFactory()
            )

            else -> {
                throw IllegalStateException("Unsupported type: $type")
            }
        }

        drmSessionManager?.let { drmSessionManager ->
            mediaFactory.setDrmSessionManagerProvider(DrmSessionManagerProvider { drmSessionManager })
        }

        val mediaItem = mediaItemBuilder.build()
        val manifest = inlineDashManifest?.let { inline ->
            require(mediaFactory is DashMediaSource.Factory && isHTTP(uri))
            inline.byteInputStream().use {
                DashManifestParser().parse(uri, it)
            }
        }
        val inlineVideoHeights = if (manifest != null && playbackCache?.get("pausedPlaybackToken") != null) {
            (0 until manifest.periodCount).flatMap { periodIndex ->
                manifest.getPeriod(periodIndex).adaptationSets
                    .filter { it.type == C.TRACK_TYPE_VIDEO }
                    .flatMap { group -> group.representations.map { it.format.height } }
                    .filter { it > 0 }
            }.distinct()
        } else emptyList()
        return MediaSourcePlan(
            { startupRetry ->
                mediaFactory.setLoadErrorHandlingPolicy(startupRetry ?: NerdVpnMediaLoadErrorPolicy())
                if (manifest != null && mediaFactory is DashMediaSource.Factory) {
                    mediaFactory.createMediaSource(manifest, mediaItem)
                } else {
                    mediaFactory.createMediaSource(mediaItem)
                }
            },
            inlineVideoHeights,
        )
    }

    private fun setupVideoPlayer(
        eventChannel: EventChannel,
        textureEntry: SurfaceTextureEntry,
        videoOutputEnabled: Boolean,
        result: MethodChannel.Result
    ) {
        eventChannel.setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(o: Any?, sink: EventSink) {
                    eventSink.setDelegate(sink)
                }

                override fun onCancel(o: Any?) {
                    eventSink.setDelegate(null)
                }
            })
        surface = Surface(textureEntry.surfaceTexture())
        exoPlayer?.setVideoFrameMetadataListener { mediaTimeUs, releaseTimeNs, _, _ ->
            reverseFrames?.onVideoFrame(mediaTimeUs, releaseTimeNs)
        }
        this.videoOutputEnabled = videoOutputEnabled
        exoPlayer?.addListener(object : Player.Listener {
            override fun onIsPlayingChanged(isPlaying: Boolean) {
                if (!isPlaying) return
                val request = notificationAfterPlayback
                notificationAfterPlayback = null
                request?.invoke()
            }

            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                val player = exoPlayer ?: return
                val activeKey = key ?: return
                if (disposed || !isInitialized || !podcastAudioPolicy || playWhenReady ||
                    player.playWhenReady) return
                if (reason != Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS &&
                    reason != Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_BECOMING_NOISY) return
                eventSink.success(mapOf(
                    "event" to "nativePause",
                    "key" to activeKey,
                    "position" to player.currentPosition
                ))
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                if (isPausedPreview) {
                    logPausedPreview("state")
                    when (playbackState) {
                        Player.STATE_READY -> reportPausedPreviewReady()
                        Player.STATE_ENDED -> expirePausedPreview("ended")
                    }
                    return
                }
                if (playbackState != Player.STATE_BUFFERING) loadControl.cancelRewindResume()
                when (playbackState) {
                    Player.STATE_BUFFERING -> {
                        sendBufferingUpdate(true)
                        val event: MutableMap<String, Any> = HashMap()
                        event["event"] = "bufferingStart"
                        eventSink.success(event)
                    }

                    Player.STATE_READY -> {
                        if (!isInitialized) {
                            dashStartupRetry?.finishStartup()
                            isInitialized = true
                            sendInitialized()
                        }
                        val event: MutableMap<String, Any> = HashMap()
                        event["event"] = "bufferingEnd"
                        eventSink.success(event)
                    }

                    Player.STATE_ENDED -> {
                        // A start position at the end can skip STATE_READY.
                        if (reportInitialPosition && !isInitialized && getDuration() >= 0L) {
                            dashStartupRetry?.finishStartup()
                            isInitialized = true
                            sendInitialized()
                        }
                        val event: MutableMap<String, Any?> = HashMap()
                        event["event"] = "completed"
                        event["key"] = key
                        eventSink.success(event)
                    }

                    Player.STATE_IDLE -> {
                        //no-op
                    }
                }
            }

            override fun onIsLoadingChanged(isLoading: Boolean) {
                if (isPausedPreview) {
                    logPausedPreview("loading", details = "loading=$isLoading")
                }
            }

            override fun onRenderedFirstFrame() {
                val preview = pausedPreview ?: return
                if (disposed || preview.expired) return
                preview.readiness.recordRenderedFrame()
                logPausedPreview("frame")
                reportPausedPreviewReady()
            }

            override fun onPlayerError(error: PlaybackException) {
                if (isPausedPreview) {
                    expirePausedPreview("nativeError", error)
                    return
                }
                val player = exoPlayer
                val failedPosition = if (isInitialized && reverseRun == null &&
                    player != null && !player.isCurrentMediaItemLive) {
                    player.currentPosition
                } else null
                loadControl.cancelRewindResume()
                endReversePlayback(resume = false, settle = false)
                val retry = BackendRetryability.classify(error)
                eventSink.error(
                    "VideoError",
                    "Video player had error $error",
                    mapOf(
                        "key" to key,
                        "positionMs" to failedPosition,
                        "backendRetryable" to retry.backendRetryable,
                        "refusalStatus" to retry.refusalStatus,
                        "networkTransportFailure" to retry.networkTransportFailure,
                        "instanceRetryable" to retry.instanceRetryable,
                        "instanceRetryDisallowed" to retry.instanceRetryDisallowed,
                        "nerdVpnRateLimited" to NerdVpnMediaLoadErrorPolicy.isRateLimited(error),
                        "mediaOriginBlocked" to MediaOriginFailure.isBlocked(error),
                        "nadekoMediaRefused" to NadekoMediaRefusal.isPresent(error),
                    )
                )
            }

            override fun onVideoSizeChanged(videoSize: VideoSize) {
                if (videoSize.width > 0 && videoSize.height > 0) {
                    reverseFrames?.resize(videoSize.width, videoSize.height)
                }
                if (isPausedPreview) {
                    logPausedPreview("videoSize", details = "width=" + videoSize.width +
                        " outputHeight=" + videoSize.height)
                    reportPausedPreviewReady()
                }
            }

            override fun onTracksChanged(tracks: Tracks) {
                val preview = pausedPreview
                if (preview != null && !isInitialized && !preview.expired && pausedDashHeightFloor != null) {
                    val heights = tracks.groups.filter { group -> group.type == C.TRACK_TYPE_VIDEO }
                        .flatMap { group ->
                            (0 until group.length).filter { index -> group.isTrackSupported(index) }.map { index ->
                                group.getTrackFormat(index).height
                            }
                        }.filter { it > 0 }
                    if (preview.quality?.allowNormalFallback(heights) == true) {
                        restorePausedDashHeightFloor()
                        logPausedPreview("qualityFallback", details = "reason=decoderHeightUnsupported")
                    }
                }
                if (isPausedPreview && Log.isLoggable(PAUSED_PREVIEW_TAG, Log.DEBUG)) {
                    val selected = tracks.groups.flatMap { group ->
                        (0 until group.length).filter(group::isTrackSelected).map { index ->
                            val format = group.getTrackFormat(index)
                            format.id?.toIntOrNull()?.toString() ?: "unknown"
                        }
                    }.take(32).joinToString(",")
                    logPausedPreview("tracks", details = "selected=$selected")
                }
                if (!reverseAllowed) {
                    reportPausedPreviewReady()
                    return
                }
                val hdr = tracks.groups.any { group ->
                    group.type == C.TRACK_TYPE_VIDEO && (0 until group.length).any { index ->
                        group.isTrackSelected(index) && ColorInfo.isTransferHdr(group.getTrackFormat(index).colorInfo)
                    }
                }
                if (hdr) {
                    // The rewind frame store is SDR. Preserve the direct HDR output.
                    endReversePlayback(resume = true, settle = true)
                    val previousDecoder = reverseDecoder
                    previousDecoder?.close()
                    reverseDecoder = null
                    configureReverseOutput(false, previousDecoder)
                }
                reportPausedPreviewReady()
            }

            override fun onPositionDiscontinuity(
                oldPosition: Player.PositionInfo,
                newPosition: Player.PositionInfo,
                reason: Int
            ) {
                if (reason != Player.DISCONTINUITY_REASON_SEEK_ADJUSTMENT) {
                    reverseFrames?.clearHistory()
                }
            }
        })
        val reply: MutableMap<String, Any> = HashMap()
        reply["textureId"] = textureEntry.id()
        result.success(reply)
    }

    fun setVideoOutputEnabled(enabled: Boolean) {
        // A Flutter texture may stop consuming frames with the screen off.
        // Keep the existing player and audio running without that output.
        if (!enabled) {
            endReversePlayback(resume = true, settle = true)
            reverseFrames?.clearHistory()
        }
        videoOutputEnabled = enabled
        if (!enabled) expirePausedPreview("screenOff")
        if (key != null) applyVideoOutput()
    }

    private fun applyVideoOutput() {
        val output = if (videoOutputEnabled && !reverseOutputClosing) {
            if (reverseFrames != null) bridgeInput else surface
        } else null
        attachVideoOutput(output)
    }

    private fun attachVideoOutput(output: Surface?) {
        if (attachedSurface === output) return
        attachedSurface = output
        val preview = pausedPreview
        preview?.readiness?.attachOutput(output)
        exoPlayer?.setVideoSurface(output)
        if (preview == null || disposed || preview.expired) return
        logPausedPreview("surface")
        if (isInitialized) {
            expirePausedPreview("surfaceChanged")
        } else {
            preparePausedPreviewIfOutputReady()
        }
    }

    private fun configureReverseOutput(enabled: Boolean, retiringDecoder: ReverseWindowDecoder? = reverseDecoder) {
        reverseAllowed = enabled
        reverseAudio.captureEnabled = enabled && !isPausedPreview
        if (reverseOutputClosing) return
        if (!enabled) {
            val previous = reverseFrames
            reverseFrames = null
            bridgeInput = null
            if (previous != null) {
                reverseOutputClosing = true
                applyVideoOutput()
                val afterSurfaceRelease = {
                    reverseOutputClosing = false
                    if (disposed) {
                        releaseVideoSurface()
                    } else {
                        configureReverseOutput(reverseAllowed)
                        applyVideoOutput()
                    }
                }
                if (retiringDecoder == null) {
                    previous.close(afterSurfaceRelease)
                } else {
                    retiringDecoder.cancel { previous.close(afterSurfaceRelease) }
                }
            }
            return
        }
        val output = surface ?: return
        if (reverseFrames != null) return
        // Detach the old producer before a new EGL producer connects.
        attachVideoOutput(null)
        lateinit var bridge: ReverseVideoFrames
        bridge = ReverseVideoFrames(output, textureEntry.surfaceTexture(), onReady = { input ->
            if (reverseFrames === bridge) {
                if (isPausedPreview) logPausedPreview("bridgeReady")
                bridgeInput = input
                val size = exoPlayer?.videoSize
                if (size != null && size.width > 0 && size.height > 0) {
                    bridge.resize(size.width, size.height)
                }
                applyVideoOutput()
            }
        }, onFailure = {
            if (reverseFrames === bridge) {
                if (isPausedPreview) logPausedPreview("bridgeFailed")
                endReversePlayback(resume = true, settle = true)
                configureReverseOutput(false)
            }
        })
        bridge.captureEnabled = !isPausedPreview
        reverseFrames = bridge
    }

    fun sendBufferingUpdate(isFromBufferingStart: Boolean) {
        val player = exoPlayer
        val initialPosition = restoreAdaptiveAfterPositionMs
        if (initialPosition != null && player?.isPlaying == true && player.currentPosition > initialPosition) {
            restorePausedDashHeightFloor()
        }
        val bufferedPosition = exoPlayer?.bufferedPosition ?: 0L
        if (isFromBufferingStart || bufferedPosition != lastSendBufferedPosition) {
            val event: MutableMap<String, Any> = HashMap()
            event["event"] = "bufferingUpdate"
            val range: List<Number?> = listOf(0, bufferedPosition)
            // iOS supports a list of buffered ranges, so here is a list with a single range.
            event["values"] = listOf(range)
            eventSink.success(event)
            lastSendBufferedPosition = bufferedPosition
        }
    }

    @Suppress("DEPRECATION")
    private fun updateAudioFocusPolicy() {
        val handleFocus = !isPausedPreview && (!mixWithOthers || podcastAudioPolicy)
        if (handlesAudioFocus == handleFocus) return
        handlesAudioFocus = handleFocus
        exoPlayer?.setAudioAttributes(audioAttributes, handleFocus)
    }

    fun play() {
        if (isPausedPreview) return
        endReversePlayback(resume = true, settle = true)
        exoPlayer?.playWhenReady = true
    }

    fun pause() {
        startupPlayRequested = false
        notificationAfterPlayback = null
        loadControl.cancelRewindResume()
        endReversePlayback(resume = false, settle = true)
        exoPlayer?.playWhenReady = false
    }

    fun setLooping(value: Boolean) {
        exoPlayer?.repeatMode = if (value) Player.REPEAT_MODE_ALL else Player.REPEAT_MODE_OFF
    }

    fun setVolume(value: Double) {
        val bracketedValue = max(0.0, min(1.0, value))
            .toFloat()
        exoPlayer?.volume = bracketedValue
        reverseAudio.setVolume(bracketedValue)
    }

    fun setSpeed(value: Double) {
        require(value.isFinite() && value > 0 && value.toFloat().isFinite() && value.toFloat() > 0)
        exoPlayer?.let { player ->
            player.playbackParameters = PlaybackParameters(
                value.toFloat(), player.playbackParameters.pitch
            )
        }
    }

    fun setPitch(value: Double) {
        require(value.isFinite() && value > 0 && value.toFloat().isFinite() && value.toFloat() > 0)
        exoPlayer?.let { player ->
            player.playbackParameters = PlaybackParameters(
                player.playbackParameters.speed, value.toFloat()
            )
        }
    }

    private fun restorePausedDashHeightFloor() {
        val floor = pausedDashHeightFloor ?: return
        pausedDashHeightFloor = null
        restoreAdaptiveAfterPositionMs = null
        trackSelector.setParameters(floor.restore(trackSelector.parameters))
    }

    fun setTrackParameters(width: Int, height: Int, bitrate: Int) {
        restorePausedDashHeightFloor()
        val parametersBuilder = trackSelector.buildUponParameters()
            .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
        if (width != 0 && height != 0) {
            parametersBuilder.setMaxVideoSize(width, height)
        }
        if (bitrate != 0) {
            parametersBuilder.setMaxVideoBitrate(bitrate)
        }
        if (width == 0 && height == 0 && bitrate == 0) {
            parametersBuilder.clearVideoSizeConstraints()
            parametersBuilder.setMaxVideoBitrate(Int.MAX_VALUE)
        }
        trackSelector.setParameters(parametersBuilder)
    }

    private fun dashVideoGroups(expectedKey: String?): List<Tracks.Group>? {
        if (expectedKey == null || expectedKey != key || !isDashSource || !isInitialized) return null
        return exoPlayer?.currentTracks?.groups?.filter { it.type == C.TRACK_TYPE_VIDEO }
    }

    fun getDashVideoHeights(expectedKey: String?): List<Int>? =
        dashVideoGroups(expectedKey)?.flatMap { group ->
            (0 until group.length).mapNotNull { index ->
                group.getTrackFormat(index).height.takeIf {
                    it in 1..16384 && group.isTrackSupported(index)
                }
            }
        }?.distinct()?.sortedDescending()

    fun selectDashVideoHeight(expectedKey: String?, height: Int?): Boolean {
        val parameters = trackSelector.parameters.withDashVideoHeight(
            height, getDashVideoHeights(expectedKey)
        ) ?: return false
        val floor = pausedDashHeightFloor
        pausedDashHeightFloor = null
        restoreAdaptiveAfterPositionMs = null
        trackSelector.setParameters(floor?.restore(parameters) ?: parameters)
        return true
    }

    fun seekTo(location: Int) {
        restorePausedDashHeightFloor()
        endReversePlayback(resume = false, settle = false)
        seekForwardPlayer(location.toLong())
    }

    private fun seekForwardPlayer(positionMs: Long, rewindResume: Boolean = false) {
        val player = exoPlayer ?: return
        loadControl.setRewindResumePending(rewindResume)
        player.seekTo(positionMs)
    }

    val position: Long
        get() = reverseRun?.clock?.positionMs(System.nanoTime())
            ?: exoPlayer?.currentPosition ?: 0L

    private class ReverseRun(
        val startMs: Long,
        val rate: Double,
        val playAudio: Boolean,
        val clock: RewindHoldClock,
    ) {
        var rendering = false
        var playingFrames = false
        var backfillUnavailable = false
    }

    private class ReverseBackfill(val joinMs: Long) {
        var video: ReverseVideoFrames.StagedFrames? = null
        var audio: VideoRewindAudio.Backfill? = null
        var range: LongRange? = null
    }

    fun startReversePlayback(rate: Double, playAudio: Boolean): Boolean {
        if (isPausedPreview) return false
        val player = exoPlayer ?: return false
        val frames = reverseFrames
        if (reverseRun != null || !videoOutputEnabled || bridgeInput == null ||
            !rate.isFinite() || rate !in 1.0..4.0 || !player.playWhenReady ||
            player.playbackState !in Player.STATE_BUFFERING..Player.STATE_READY ||
            !player.isCurrentMediaItemSeekable || player.isCurrentMediaItemLive || frames == null) {
            Log.d(REVERSE_TAG, "Reverse unavailable (output=${bridgeInput != null}, state=${player.playbackState}, seekable=${player.isCurrentMediaItemSeekable})")
            return false
        }
        val startMs = player.currentPosition
        if (startMs <= 0L) return false
        val backfillSupported = canBackfill(player)
        val history = frames.historyRangeMs
        // The audio clock may be ahead of the last available video frame.
        // Begin on the visible frame when it still belongs to this playhead.
        val newestAgeMs = history?.let { startMs - it.last }
        val warmStartMs = history?.last?.takeIf { startMs - it in 0L..MAX_RECENT_FRAME_AGE_MS } ?: startMs
        // Start with the frames already displayed after a seek. Even a short
        // history can rewind while the decoder fills the preceding range.
        val hasHistory = frames.beginReverse(warmStartMs)
        Log.d(REVERSE_TAG, if (hasHistory) "Reverse from frame history" else
            "Reverse requires a decoded window (historyMs=${history?.let { it.last - it.first }}, newestAgeMs=$newestAgeMs)")
        val nowNanos = System.nanoTime()
        val clock = RewindHoldClock(if (hasHistory) warmStartMs else startMs, rate, nowNanos)
        val run = ReverseRun(startMs, rate, playAudio, clock)
        run.rendering = hasHistory
        run.backfillUnavailable = !backfillSupported
        reverseRun = run
        player.playWhenReady = false
        renderReverseFrame(nowNanos)
        return true
    }

    private fun renderReverseFrame(frameTimeNanos: Long) {
        val run = reverseRun ?: return
        val frames = reverseFrames ?: return
        val target = run.clock.positionMs(frameTimeNanos)
        var range = frames.historyRangeMs?.takeIf { run.rendering }
        if ((range == null || target <= range.first + REVERSE_JOIN_MARGIN_MS) && adoptReverseBackfill()) {
            range = frames.historyRangeMs
            if (!run.rendering && range != null) {
                run.rendering = frames.beginReverse(range.last)
            }
        }

        val first = range?.first?.let { if (it <= 80L) 0L else it }
        val coversTarget = run.rendering && range != null && first != null &&
            target >= first && target <= range.last + REVERSE_JOIN_MARGIN_MS
        // Leave the most recent preview on screen through a gap. A late window
        // can still show its earliest frame without resetting the rewind clock.
        if (run.rendering && range != null && target <= range.last + REVERSE_JOIN_MARGIN_MS) {
            frames.renderReverse(target)
        }
        val playingFrames = coversTarget && target > 0L
        if (playingFrames != run.playingFrames && run.playAudio) {
            if (playingFrames) {
                reverseAudio.start(
                    { run.clock.positionUs(System.nanoTime()) },
                    run.rate,
                    exoPlayer?.volume ?: 0f,
                )
            } else {
                reverseAudio.stop()
            }
        }
        run.playingFrames = playingFrames
        val approachingWindow = run.rendering && range != null && target > range.last + REVERSE_JOIN_MARGIN_MS
        if (playingFrames || approachingWindow) {
            Choreographer.getInstance().postFrameCallback(reverseFrameCallback)
        }

        if (target > 0L && first != 0L && reverseBackfill == null && !run.backfillUnavailable &&
            (first == null || target - first <= REVERSE_LOOKAHEAD_MS)) {
            requestReverseBackfill(run, min(target, first ?: target))
        }
    }

    private fun canBackfill(player: ExoPlayer): Boolean =
        reverseDecoder != null && player.currentTimeline.periodCount == 1

    private fun requestReverseBackfill(run: ReverseRun, joinMs: Long) {
        val frames = reverseFrames ?: return
        val player = exoPlayer ?: return
        val decoder = reverseDecoder
        if (!canBackfill(player) || decoder == null) {
            run.backfillUnavailable = true
            return
        }
        val remainingHistoryMs = run.clock.positionMs(System.nanoTime()) - joinMs
        val windowMs = if (run.playingFrames && remainingHistoryMs / run.rate >= FULL_REVERSE_WINDOW_LEAD_MS) {
            REVERSE_WINDOW_MS
        } else {
            FIRST_REVERSE_WINDOW_MS
        }
        val startMs = (joinMs - windowMs).coerceAtLeast(0L)
        val endMs = (joinMs + REVERSE_OVERLAP_MS).coerceAtMost(player.duration)
        val fill = ReverseBackfill(joinMs)
        reverseBackfill = fill
        val parameters = trackSelector.parameters.buildUpon().apply {
            // The preview is smaller than normal playback. Adaptive sources can
            // decode a lower rendition while retaining the selected audio track.
            val original = trackSelector.parameters
            setMaxVideoSize(min(original.maxVideoWidth, 640), min(original.maxVideoHeight, 640))
            // Keep the forward player's selected language or alternate audio.
            for (group in player.currentTracks.groups) {
                if (group.type != C.TRACK_TYPE_AUDIO) continue
                val track = (0 until group.length).firstOrNull(group::isTrackSelected) ?: continue
                setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, track))
                break
            }
        }.build()
        val periodOffsetUs = player.currentTimeline.getPeriod(0, Timeline.Period()).positionInWindowUs
        fun isCurrent(): Boolean = reverseRun === run && reverseBackfill === fill
        fun failed() {
            if (!isCurrent()) return
            Log.d(REVERSE_TAG, "Could not fill a reverse playback window")
            run.backfillUnavailable = true
            discardReverseBackfill()
        }
        frames.beginBackfill(onReady = { stage ->
            if (!isCurrent()) {
                stage.close()
            } else {
                fill.video = stage
                if (run.playAudio && player.currentTracks.isTypeSelected(C.TRACK_TYPE_AUDIO)) {
                    fill.audio = reverseAudio.beginBackfill(startMs * 1_000, endMs * 1_000)
                }
                decoder.request(startMs, endMs, parameters, stage.surface, stage::tryQueueFrame,
                    fill.audio, periodOffsetUs) { decoded ->
                    if (!decoded) {
                        failed()
                    } else {
                        stage.finish { range ->
                            if (isCurrent()) {
                                if (range == null || range.first >= fill.joinMs ||
                                    range.last < fill.joinMs - REVERSE_JOIN_MARGIN_MS) {
                                    failed()
                                } else {
                                    fill.range = range
                                    fill.audio?.commit()
                                    if (!run.playingFrames) {
                                        renderReverseFrame(System.nanoTime())
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }, onFailure = ::failed)
    }

    private fun adoptReverseBackfill(): Boolean {
        val fill = reverseBackfill ?: return false
        val stage = fill.video ?: return false
        if (fill.range == null || reverseFrames?.adoptBackfill(stage) != true) return false
        reverseBackfill = null
        return true
    }

    private fun discardReverseBackfill() {
        val fill = reverseBackfill ?: return
        reverseBackfill = null
        fill.audio?.close()
        val stage = fill.video
        val decoder = reverseDecoder
        if (decoder != null) decoder.cancel { stage?.close() } else stage?.close()
    }

    fun stopReversePlayback(resume: Boolean, commitTarget: Boolean = true): Long? =
        endReversePlayback(resume, settle = true, touchRelease = true, commitTarget = commitTarget)

    private fun endReversePlayback(
        resume: Boolean,
        settle: Boolean,
        touchRelease: Boolean = false,
        commitTarget: Boolean = false,
    ): Long? {
        val run = reverseRun ?: return null
        val frames = reverseFrames
        val position = run.clock.settlePositionMs(
            System.nanoTime(),
            frames?.reverseFramePositionMs,
            commitTarget = commitTarget && resume,
        )
        reverseRun = null
        discardReverseBackfill()
        Choreographer.getInstance().removeFrameCallback(reverseFrameCallback)
        reverseAudio.stop()
        frames?.finishReverse()
        if (settle && position != null && position != run.startMs) {
            seekForwardPlayer(position, rewindResume = touchRelease && resume)
        }
        if (resume) exoPlayer?.playWhenReady = true
        return position
    }

    val absolutePosition: Long
        get() {
            val timeline = exoPlayer?.currentTimeline
            timeline?.let {
                if (!timeline.isEmpty) {
                    val windowStartTimeMs =
                        timeline.getWindow(0, Timeline.Window()).windowStartTimeMs
                    val pos = exoPlayer?.currentPosition ?: 0L
                    return windowStartTimeMs + pos
                }
            }
            return exoPlayer?.currentPosition ?: 0L
        }

    private fun sendInitialized() {
        if (isInitialized) {
            val event: MutableMap<String, Any?> = HashMap()
            event["event"] = "initialized"
            event["key"] = key
            event["duration"] = getDuration()
            if (startupPlayRequested && exoPlayer?.playWhenReady == true) {
                event["startedEarly"] = true
            }
            if (reportInitialPosition) {
                event["position"] = position
            }
            event["isLiveStream"] = exoPlayer?.isCurrentWindowLive
            if (exoPlayer?.videoFormat != null) {
                val videoFormat = exoPlayer.videoFormat
                var width = videoFormat?.width
                var height = videoFormat?.height
                val rotationDegrees = videoFormat?.rotationDegrees
                // Switch the width/height if video was taken in portrait mode
                if (rotationDegrees == 90 || rotationDegrees == 270) {
                    width = exoPlayer.videoFormat?.height
                    height = exoPlayer.videoFormat?.width
                }
                event["width"] = width
                event["height"] = height
            }
            eventSink.success(event)
        }
    }

    private fun getDuration(): Long = exoPlayer?.duration ?: 0L

    /**
     * Create media session which will be used in notifications, pip mode.
     *
     * @param context                - android context
     * @return - configured MediaSession instance
     */
    @SuppressLint("InlinedApi")
    fun setupMediaSession(context: Context?): MediaSessionCompat? {
        mediaSession?.release()
        context?.let {

            val mediaButtonIntent = Intent(Intent.ACTION_MEDIA_BUTTON)
            val pendingIntent = PendingIntent.getBroadcast(
                context,
                0, mediaButtonIntent,
                PendingIntent.FLAG_IMMUTABLE
            )
            val mediaSession = MediaSessionCompat(context, TAG, null, pendingIntent)
            mediaSession.setCallback(object : MediaSessionCompat.Callback() {
                override fun onSeekTo(pos: Long) {
                    sendSeekToEvent(pos)
                    super.onSeekTo(pos)
                }
            })
            mediaSession.isActive = true
            val sessionId = System.currentTimeMillis()
            exoPlayer?.let { player ->
                MediaSession.Builder(
                    context,
                    player
                ).setId(sessionId.toString()).build()
            }?.setPlayer(exoPlayer)
            this.mediaSession = mediaSession
            return mediaSession
        }
        return null
    }

    fun onPictureInPictureStatusChanged(inPip: Boolean) {
        val event: MutableMap<String, Any> = HashMap()
        event["event"] = if (inPip) "pipStart" else "pipStop"
        eventSink.success(event)
    }

    fun disposeMediaSession() {
        if (mediaSession != null) {
            mediaSession?.release()
        }
        mediaSession = null
    }

    private var audioSelectionGeneration = 0
    private val audioSelectionHandler = Handler(Looper.getMainLooper())

    fun selectedAudioTrack(): Map<String, Any?>? {
        val groups = exoPlayer?.currentTracks?.groups
            ?.filter { it.type == C.TRACK_TYPE_AUDIO } ?: return null
        val index = groups.indexOfFirst { it.isSelected }
        if (index < 0) return null
        val group = groups[index]
        return mapOf("index" to index, "adaptationSetId" to group.mediaTrackGroup.id)
    }

    fun setAudioTrack(
        name: String?,
        index: Int?,
        adaptationSetId: String?,
        language: String?,
        isDash: Boolean,
        complete: (Boolean) -> Unit
    ) {
        val player = exoPlayer
        if (player == null) {
            complete(false)
            return
        }
        val generation = ++audioSelectionGeneration
        val audioGroups = player.currentTracks.groups.filter { it.type == C.TRACK_TYPE_AUDIO }
        val previousOverrides = trackSelector.parameters.overrides.values
            .filter { it.type == C.TRACK_TYPE_AUDIO }

        fun compatible(group: Tracks.Group): Boolean =
            (0 until group.length).any { track ->
                val format = group.getTrackFormat(track)
                (language == null || format.language == null ||
                    language.equals(format.language, ignoreCase = true)) &&
                    (name == null || format.label == null || name == format.label)
            }

        // DASH adaptation identifiers identify the audio group even when
        // duplicated labels or representation IDs cannot identify it.
        val exactGroup = adaptationSetId?.let { id ->
            audioGroups.singleOrNull { it.mediaTrackGroup.id == id }
        }
        val indexedGroup = index?.let { audioGroups.getOrNull(it) }
            ?.takeIf(::compatible)
        val labelledGroup = if (isDash) null else audioGroups.singleOrNull { group ->
            (0 until group.length).any { name != null && group.getTrackFormat(it).label == name }
        }
        val group = exactGroup ?: indexedGroup ?: labelledGroup
        if (index != null && group == null) {
            complete(false)
            return
        }

        val builder = trackSelector.buildUponParameters().clearOverridesOfType(C.TRACK_TYPE_AUDIO)
        if (index != null && group != null) {
            val supported = (0 until group.length).filter { group.isTrackSupported(it) }
            if (supported.isEmpty()) {
                complete(false)
                return
            }
            // Keep adaptive bitrate selection within the chosen soundtrack.
            builder.setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, supported))
        }
        trackSelector.setParameters(builder)

        val mediaItem = player.currentMediaItem
        val deadline = android.os.SystemClock.elapsedRealtime() + 3000L
        fun verify() {
            if (generation != audioSelectionGeneration || player.currentMediaItem != mediaItem) {
                complete(false)
                return
            }
            val selected = player.currentTracks.groups.filter {
                it.type == C.TRACK_TYPE_AUDIO && it.isSelected
            }
            if (selected.isNotEmpty() && (index == null ||
                    selected.any { it.mediaTrackGroup == group?.mediaTrackGroup })) {
                complete(true)
                return
            }
            if (android.os.SystemClock.elapsedRealtime() >= deadline ||
                player.playerError != null) {
                val restore = trackSelector.buildUponParameters().clearOverridesOfType(C.TRACK_TYPE_AUDIO)
                previousOverrides.forEach { restore.addOverride(it) }
                trackSelector.setParameters(restore)
                complete(false)
                return
            }
            audioSelectionHandler.postDelayed({ verify() }, 50L)
        }
        if (index == null) {
            audioSelectionHandler.postDelayed({ verify() }, 100L)
        } else {
            verify()
        }
    }

    private fun sendSeekToEvent(positionMs: Long) {
        endReversePlayback(resume = true, settle = false)
        seekForwardPlayer(positionMs)
        val event: MutableMap<String, Any> = HashMap()
        event["event"] = "seek"
        event["position"] = positionMs
        eventSink.success(event)
    }

    fun setMixWithOthers(mixWithOthers: Boolean) {
        this.mixWithOthers = mixWithOthers
        updateAudioFocusPolicy()
    }

    fun dispose() {
        ++audioSelectionGeneration
        if (disposed) return
        if (isPausedPreview) logPausedPreview("disposed")
        disposed = true
        pausedPreviewHandler.removeCallbacks(pausedPreviewTimeout)
        endReversePlayback(resume = false, settle = false)
        val previousDecoder = reverseDecoder
        previousDecoder?.close()
        reverseDecoder = null
        configureReverseOutput(false, previousDecoder)
        reverseAudio.clear()
        disposeMediaSession()
        disposeRemoteNotifications()
        if (isInitialized) {
            exoPlayer?.stop()
        }
        eventChannel.setStreamHandler(null)
        exoPlayer?.release()
        if (!reverseOutputClosing) releaseVideoSurface()
    }

    private fun releaseVideoSurface() {
        surface?.release()
        surface = null
        textureEntry.release()
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other == null || javaClass != other.javaClass) return false
        val that = other as RiverPlayer
        if (if (exoPlayer != null) exoPlayer != that.exoPlayer else that.exoPlayer != null) return false
        return if (surface != null) surface == that.surface else that.surface == null
    }

    override fun hashCode(): Int {
        var result = exoPlayer?.hashCode() ?: 0
        result = 31 * result + if (surface != null) surface.hashCode() else 0
        return result
    }

    companion object {
        private const val PAUSED_PREVIEW_TAG = "ViderePausedPlayback"
        private const val PAUSED_PREVIEW_TIMEOUT_MS = 8_000L
        private const val REVERSE_TAG = "VidereReversePlayback"
        private const val FULL_REVERSE_WINDOW_LEAD_MS = 2_000L
        private const val MAX_RECENT_FRAME_AGE_MS = 600L
        private const val FIRST_REVERSE_WINDOW_MS = 2_500L
        private const val REVERSE_WINDOW_MS = 8_000L
        private const val REVERSE_LOOKAHEAD_MS = 16_000L
        private const val REVERSE_OVERLAP_MS = 260L
        private const val REVERSE_JOIN_MARGIN_MS = 90L
        private const val TAG = "BetterPlayer"
        private const val FORMAT_SS = "ss"
        private const val FORMAT_DASH = "dash"
        private const val FORMAT_HLS = "hls"
        private const val FORMAT_OTHER = "other"
        private const val DEFAULT_NOTIFICATION_CHANNEL = "BETTER_PLAYER_NOTIFICATION"
        private const val NOTIFICATION_ID = 20772077

        //Clear cache without accessing BetterPlayerCache.
        fun clearCache(context: Context?, result: MethodChannel.Result) {
            try {
                context?.let { context ->
                    val file = File(context.cacheDir, "betterPlayerCache")
                    deleteDirectory(file)
                }
                result.success(null)
            } catch (exception: Exception) {
                Log.e(TAG, exception.toString())
                result.error("", "", "")
            }
        }

        private fun deleteDirectory(file: File) {
            if (file.isDirectory) {
                val entries = file.listFiles()
                if (entries != null) {
                    for (entry in entries) {
                        deleteDirectory(entry)
                    }
                }
            }
            if (!file.delete()) {
                Log.e(TAG, "Failed to delete cache dir.")
            }
        }

        //Start pre cache of video. Invoke work manager job and start caching in background.
        fun preCache(
            context: Context?, dataSource: String?, preCacheSize: Long,
            maxCacheSize: Long, maxCacheFileSize: Long, headers: Map<String, String?>,
            cacheKey: String?, result: MethodChannel.Result
        ) {
            val dataBuilder = Data.Builder()
                .putString(RiverPlayerPlugin.URL_PARAMETER, dataSource)
                .putLong(RiverPlayerPlugin.PRE_CACHE_SIZE_PARAMETER, preCacheSize)
                .putLong(RiverPlayerPlugin.MAX_CACHE_SIZE_PARAMETER, maxCacheSize)
                .putLong(RiverPlayerPlugin.MAX_CACHE_FILE_SIZE_PARAMETER, maxCacheFileSize)
            if (cacheKey != null) {
                dataBuilder.putString(RiverPlayerPlugin.CACHE_KEY_PARAMETER, cacheKey)
            }
            for (headerKey in headers.keys) {
                dataBuilder.putString(
                    RiverPlayerPlugin.HEADER_PARAMETER + headerKey,
                    headers[headerKey]
                )
            }
            if (dataSource != null && context != null) {
                val cacheWorkRequest = OneTimeWorkRequest.Builder(CacheWorker::class.java)
                    .addTag(dataSource)
                    .setInputData(dataBuilder.build()).build()
                WorkManager.getInstance(context).enqueue(cacheWorkRequest)
            }
            result.success(null)
        }

        //Stop pre cache of video with given url. If there's no work manager job for given url, then
        //it will be ignored.
        fun stopPreCache(context: Context?, url: String?, result: MethodChannel.Result) {
            if (url != null && context != null) {
                WorkManager.getInstance(context).cancelAllWorkByTag(url)
            }
            result.success(null)
        }
    }

}
