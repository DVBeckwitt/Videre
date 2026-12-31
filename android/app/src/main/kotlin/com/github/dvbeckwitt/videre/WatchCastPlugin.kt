package com.github.dvbeckwitt.videre

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

@Suppress("DEPRECATION")
internal class WatchCastPlugin : FlutterPlugin {
    private val main = Handler(Looper.getMainLooper())
    private lateinit var context: Context
    private var channel: MethodChannel? = null
    private var chromecast: WatchChromecast? = null
    private var discovery: NsdManager.DiscoveryListener? = null
    private val nsd get() = context.getSystemService(NsdManager::class.java)
    private val fcast = mutableMapOf<String, Map<String, Any>>()
    private val unresolved = linkedMapOf<String, NsdServiceInfo>()
    private var resolving = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        chromecast = createWatchChromecast(context)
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
        chromecast?.startDiscovery()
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
        chromecast?.stopDiscovery()
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startDiscovery" -> { discover(); result.success(null) }
            "stopDiscovery" -> { stopDiscovery(); result.success(null) }
            "receivers" -> result.success(fcast.values.toList() + chromecast?.receivers().orEmpty())
            else -> chromecast?.handle(call, result) ?: result.notImplemented()
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        stopDiscovery()
        chromecast?.stop()
        chromecast = null
        channel?.setMethodCallHandler(null)
        channel = null
    }
}
