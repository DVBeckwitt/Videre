package com.github.dvbeckwitt.videre

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal interface WatchChromecast {
    fun startDiscovery()
    fun stopDiscovery()
    fun receivers(): List<Map<String, String>>
    fun handle(call: MethodCall, result: MethodChannel.Result)
    fun stop()
}
