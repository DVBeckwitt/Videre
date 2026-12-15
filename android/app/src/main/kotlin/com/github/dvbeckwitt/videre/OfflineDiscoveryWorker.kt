package com.github.dvbeckwitt.videre

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.concurrent.futures.CallbackToFutureAdapter
import androidx.core.content.ContextCompat
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ListenableWorker
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.google.common.util.concurrent.ListenableFuture
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.TimeUnit

private const val offlineDiscoveryWork = "Videre offline Discover refresh"

/**
 * WorkManager uses the retained writes/playback engine even when no Activity
 * exists. The foreground does not wait for a worker or touch a second downloads
 * database. This worker bounds its own wait for engine readiness and completion.
 */
class OfflineDiscoveryWorker(context: Context, parameters: WorkerParameters) :
    ListenableWorker(context, parameters) {
    private val handler = Handler(Looper.getMainLooper())
    private var stop: (() -> Unit)? = null

    override fun startWork(): ListenableFuture<Result> =
        CallbackToFutureAdapter.getFuture { future ->
            try {
                val engine = AudioServicePlugin.getFlutterEngine(applicationContext)
                prepareMediaFlutterEngine(engine)
                val plugin = engine.plugins.get(OfflineDiscoveryPlugin::class.java)
                    as? OfflineDiscoveryPlugin
                if (plugin == null) {
                    future.set(Result.retry())
                } else {
                    var completed = false
                    val cancel = plugin.refresh { successful ->
                        completed = true
                        handler.removeCallbacksAndMessages(this)
                        stop = null
                        future.set(if (successful) Result.success() else Result.retry())
                    }
                    if (!completed) {
                        stop = cancel
                        handler.postAtTime({
                            cancel()
                            stop = null
                            future.set(Result.retry())
                        }, this, SystemClock.uptimeMillis() + TimeUnit.MINUTES.toMillis(8))
                    }
                }
            } catch (_: Exception) {
                future.set(Result.retry())
            }
            offlineDiscoveryWork
        }

    override fun onStopped() {
        handler.post {
            handler.removeCallbacksAndMessages(this)
            stop?.invoke()
            stop = null
        }
    }
}

internal class OfflineDiscoveryPlugin : FlutterPlugin {
    private class Job(val id: Int, val done: (Boolean) -> Unit) {
        var sent = false
    }

    private var sequence = 0
    private var active: Job? = null
    private var ready = false
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "videre/offline_discovery").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "ready" -> {
                        ready = true
                        result.success(null)
                        sendIfReady()
                    }
                    "schedule" -> {
                        try {
                            val work = WorkManager.getInstance(context)
                            val operation = if (call.arguments == true) {
                                val request = PeriodicWorkRequestBuilder<OfflineDiscoveryWorker>(
                                    24, TimeUnit.HOURS,
                                ).setConstraints(
                                    Constraints.Builder()
                                        .setRequiredNetworkType(NetworkType.UNMETERED)
                                        .build(),
                                ).build()
                                work.enqueueUniquePeriodicWork(
                                    offlineDiscoveryWork, ExistingPeriodicWorkPolicy.KEEP, request,
                                )
                            } else {
                                work.cancelUniqueWork(offlineDiscoveryWork)
                            }
                            operation.result.addListener({
                                try {
                                    operation.result.get()
                                    result.success(null)
                                } catch (_: Exception) {
                                    result.error("DISCOVERY_SCHEDULE", "WorkManager did not save the schedule", null)
                                }
                            }, ContextCompat.getMainExecutor(context))
                        } catch (_: Exception) {
                            result.error("DISCOVERY_SCHEDULE", "WorkManager is unavailable", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /** A pending cold job is dispatched once Dart has installed its handler. */
    fun refresh(done: (Boolean) -> Unit): () -> Unit {
        if (active != null) {
            Handler(Looper.getMainLooper()).post { done(false) }
            return {}
        }
        val job = Job(++sequence, done)
        active = job
        sendIfReady()
        return {
            if (active === job) {
                active = null
                if (job.sent) channel?.invokeMethod("stop", job.id)
            }
        }
    }

    private fun sendIfReady() {
        val job = active ?: return
        if (!ready || job.sent) return
        val dart = channel ?: return
        job.sent = true
        dart.invokeMethod("refresh", job.id, object : MethodChannel.Result {
            override fun success(result: Any?) = finish(result == true)
            override fun error(code: String, message: String?, details: Any?) = finish(false)
            override fun notImplemented() = finish(false)

            private fun finish(successful: Boolean) {
                if (active !== job) return
                active = null
                job.done(successful)
            }
        })
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val job = active
        active = null
        ready = false
        channel?.setMethodCallHandler(null)
        channel = null
        job?.done?.invoke(false)
    }
}
