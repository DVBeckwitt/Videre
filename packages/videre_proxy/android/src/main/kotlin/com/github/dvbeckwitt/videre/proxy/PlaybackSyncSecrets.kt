package com.github.dvbeckwitt.videre.proxy

import android.content.Context
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal const val PLAYBACK_SYNC_PREFERENCES = "videre_playback_sync"

internal class PlaybackSyncSecrets(context: Context) {
    private val preferences = context.applicationContext.getSharedPreferences(
        PLAYBACK_SYNC_PREFERENCES, Context.MODE_PRIVATE)
    private val encryption = AndroidRecordEncryption("videre_playback_sync_v1")
    private val profileId = Regex("^[a-zA-Z0-9_-]{1,128}$")

    private fun binding(id: String): ByteArray {
        require(profileId.matches(id))
        return "playback-sync:$id".toByteArray(Charsets.UTF_8)
    }

    fun read(id: String): String? {
        val aad = binding(id)
        return preferences.getString(id, null)?.let { encryption.open(it, aad) }
    }

    fun write(id: String, value: String) {
        val aad = binding(id)
        require(value.length in 1..16000)
        check(preferences.edit().putString(id, encryption.seal(value, aad)).commit())
    }

    fun remove(id: String) {
        require(profileId.matches(id))
        check(preferences.edit().remove(id).commit())
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            val id = call.argument<String>("profileId") ?: throw IllegalArgumentException()
            when (call.method) {
                "read" -> result.success(read(id))
                "write" -> {
                    val value = call.argument<String>("value") ?: throw IllegalArgumentException()
                    write(id, value)
                    result.success(null)
                }
                "remove" -> {
                    remove(id)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            result.error("PLAYBACK_SYNC_STORAGE", "Playback sync storage is unavailable.", null)
        }
    }
}
