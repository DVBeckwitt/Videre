package com.github.dvbeckwitt.videre

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.annotation.Keep
import androidx.mediarouter.media.MediaRouter
import com.google.android.gms.cast.CastMediaControlIntent
import com.google.android.gms.cast.MediaInfo
import com.google.android.gms.cast.MediaLoadRequestData
import com.google.android.gms.cast.MediaMetadata
import com.google.android.gms.cast.MediaSeekOptions
import com.google.android.gms.cast.MediaStatus
import com.google.android.gms.cast.framework.CastContext
import com.google.android.gms.cast.framework.CastOptions
import com.google.android.gms.cast.framework.OptionsProvider
import com.google.android.gms.cast.framework.SessionProvider
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.DatagramSocket

@Keep
class WatchCastOptionsProvider : OptionsProvider {
    override fun getCastOptions(context: Context): CastOptions =
        CastOptions.Builder()
            .setReceiverApplicationId(CastMediaControlIntent.DEFAULT_MEDIA_RECEIVER_APPLICATION_ID)
            .setResumeSavedSession(false)
            .build()

    override fun getAdditionalSessionProviders(context: Context): List<SessionProvider> = emptyList()
}

@Suppress("DEPRECATION")
internal class WatchCastPlugin : FlutterPlugin {
    private val main = Handler(Looper.getMainLooper())
    private lateinit var context: Context
    private var channel: MethodChannel? = null
    private var cast: CastContext? = null
    private var router: MediaRouter? = null
    private var discovery: NsdManager.DiscoveryListener? = null
    private val nsd get() = context.getSystemService(NsdManager::class.java)
    private val fcast = mutableMapOf<String, Map<String, Any>>()
    private val unresolved = linkedMapOf<String, NsdServiceInfo>()
    private var resolving = false
    private var routeId: String? = null
    private var contentId: String? = null
    private var sawCurrentContent = false
    private val routeCallback = object : MediaRouter.Callback() {}

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "videre/watch_cast").also {
            it.setMethodCallHandler { call, result ->
                try {
                    handle(call, result)
                } catch (_: Exception) {
                    result.error("CAST_UNAVAILABLE", "The receiver is unavailable.", null)
                }
            }
        }
    }

    private fun discover() {
        if (discovery != null) return
        cast = runCatching { CastContext.getSharedInstance(context) }.getOrNull()
        cast?.mergedSelector?.let { selector ->
            router = MediaRouter.getInstance(context).apply {
                addCallback(selector, routeCallback, MediaRouter.CALLBACK_FLAG_PERFORM_ACTIVE_SCAN)
            }
        }
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onStartDiscoveryFailed(type: String, reason: Int) = Unit
            override fun onStopDiscoveryFailed(type: String, reason: Int) = Unit
            override fun onServiceFound(info: NsdServiceInfo) {
                main.post {
                    if (discovery !== this) return@post
                    unresolved[info.serviceName] = info
                    resolveNext()
                }
            }
            override fun onServiceLost(info: NsdServiceInfo) {
                main.post {
                    if (discovery !== this) return@post
                    unresolved.remove(info.serviceName)
                    fcast.remove(info.serviceName)
                }
            }
        }
        discovery = listener
        runCatching { nsd.discoverServices("_fcast._tcp.", NsdManager.PROTOCOL_DNS_SD, listener) }
    }

    private fun resolveNext() {
        val owner = discovery ?: return
        if (resolving) return
        val info = unresolved.values.firstOrNull() ?: return
        resolving = true
        fun finish(service: NsdServiceInfo?) {
            main.post {
                resolving = false
                if (discovery === owner && unresolved[info.serviceName] === info) {
                    unresolved.remove(info.serviceName)
                    val hosts = if (service == null) {
                        emptyList()
                    } else if (Build.VERSION.SDK_INT >= 34) {
                        service.hostAddresses
                    } else {
                        listOfNotNull(service.host)
                    }
                    val address = (hosts.firstOrNull { it.address.size == 4 && it.isSiteLocalAddress } ?:
                        hosts.firstOrNull { it.address.size == 16 && (it.address[0].toInt() and 0xfe) == 0xfc })?.hostAddress
                    if (address != null && service != null && service.port in 1..65535) {
                        fcast[info.serviceName] = mapOf(
                            "type" to "fcast", "id" to info.serviceName, "name" to info.serviceName,
                            "address" to address, "port" to service.port,
                            "version" to (service.attributes["v"]?.toString(Charsets.UTF_8)?.toIntOrNull() ?: 0),
                        )
                    }
                }
                resolveNext()
            }
        }
        runCatching {
            nsd.resolveService(info, object : NsdManager.ResolveListener {
                override fun onResolveFailed(info: NsdServiceInfo, reason: Int) = finish(null)
                override fun onServiceResolved(info: NsdServiceInfo) = finish(info)
            })
        }.onFailure { finish(null) }
    }

    private fun stopDiscovery() {
        discovery?.let { runCatching { nsd.stopServiceDiscovery(it) } }
        discovery = null
        unresolved.clear()
        fcast.clear()
        router?.removeCallback(routeCallback)
    }

    private fun routes(): List<MediaRouter.RouteInfo> {
        val selector = cast?.mergedSelector ?: return emptyList()
        return router?.routes.orEmpty().filter { it.isEnabled && it.matchesSelector(selector) }
    }

    private fun stopCast() {
        val id = routeId ?: return
        routeId = null
        val expectedContent = contentId
        contentId = null
        sawCurrentContent = false
        val manager = cast?.sessionManager ?: return
        if (router?.selectedRoute?.id != id) return
        val client = manager.currentCastSession?.remoteMediaClient
        val currentContent = client?.mediaInfo?.contentId
        val ownsMedia = expectedContent != null && (currentContent == null || currentContent == expectedContent)
        if (ownsMedia) client?.stop()
        manager.endCurrentSession(ownsMedia)
        // Cancel a selection that has not started a Cast session yet.
        if (router?.selectedRoute?.id == id) router?.defaultRoute?.select()
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val session = cast?.sessionManager?.currentCastSession
        val client = session?.remoteMediaClient
        when (call.method) {
            "startDiscovery" -> { discover(); result.success(null) }
            "stopDiscovery" -> { stopDiscovery(); result.success(null) }
            "receivers" -> result.success(fcast.values.toList() + routes().map {
                mapOf("type" to "chromecast", "id" to it.id, "name" to it.name)
            })
            "select" -> {
                val route = routes().first { it.id == call.argument<String>("id") }
                routeId = route.id
                route.select()
                result.success(null)
            }
            "connection" -> {
                val receiver = session?.castDevice?.inetAddress
                if (session?.isConnected != true || client == null || receiver == null ||
                    routeId == null || router?.selectedRoute?.id != routeId) {
                    result.success(null)
                    return
                }
                val local = DatagramSocket().use {
                    it.connect(receiver, 8009)
                    it.localAddress
                }
                result.success(mapOf("remote" to receiver.hostAddress, "local" to local.hostAddress))
            }
            "load" -> {
                val url = requireNotNull(call.argument<String>("url"))
                val metadata = MediaMetadata(MediaMetadata.MEDIA_TYPE_MOVIE).apply {
                    putString(MediaMetadata.KEY_TITLE, requireNotNull(call.argument<String>("title")))
                }
                val media = MediaInfo.Builder(url)
                    .setContentType(requireNotNull(call.argument<String>("mime")))
                    .setStreamType(MediaInfo.STREAM_TYPE_BUFFERED)
                    .setMetadata(metadata)
                    .build()
                contentId = url
                sawCurrentContent = false
                requireNotNull(client).load(
                    MediaLoadRequestData.Builder().setMediaInfo(media).setAutoplay(true)
                        .setCurrentTime(requireNotNull(call.argument<Number>("time")).toLong()).build(),
                ).setResultCallback {
                    if (it.status.isSuccess) result.success(null)
                    else result.error("CAST_LOAD_FAILED", "The receiver could not load the video.", null)
                }
            }
            "status" -> {
                val status = client?.mediaStatus
                val sameContent = contentId != null && status?.mediaInfo?.contentId == contentId
                if (sameContent) sawCurrentContent = true
                val phase = when {
                    session?.isConnected != true || router?.selectedRoute?.id != routeId -> "lost"
                    !sameContent -> if (sawCurrentContent) "lost" else "waiting"
                    status?.playerState == MediaStatus.PLAYER_STATE_PLAYING -> "playing"
                    status?.playerState == MediaStatus.PLAYER_STATE_PAUSED -> "paused"
                    status?.playerState == MediaStatus.PLAYER_STATE_IDLE -> "ended"
                    else -> "waiting"
                }
                result.success(mapOf("phase" to phase, "time" to (client?.approximateStreamPosition ?: 0L)))
            }
            "play", "pause", "seek" -> {
                require(client != null && client.mediaInfo?.contentId == contentId && contentId != null)
                val request = when (call.method) {
                    "play" -> client.play()
                    "pause" -> client.pause()
                    else -> client.seek(
                        MediaSeekOptions.Builder().setPosition(requireNotNull(call.argument<Number>("time")).toLong()).build()
                    )
                }
                request.setResultCallback {
                    if (it.status.isSuccess) result.success(null)
                    else result.error("CAST_CONTROL_FAILED", "The receiver did not accept the command.", null)
                }
            }
            "stop" -> { stopCast(); result.success(null) }
            else -> result.notImplemented()
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        stopDiscovery()
        stopCast()
        channel?.setMethodCallHandler(null)
        channel = null
    }
}
