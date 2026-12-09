package com.bostrot.weft

import android.content.Context
import android.net.ConnectivityManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// Whether the network the phone is on costs the user per byte, for the
/// "Prefetch media" setting. Android's own answer, which counts mobile data,
/// a phone's hotspot and a Wi-Fi network the user marked as metered alike.
object NetworkChannel {
    private const val NAME = "com.bostrot.weft/network"

    fun register(context: Context, engine: FlutterEngine) {
        val app = context.applicationContext
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "isMetered" -> {
                    val manager = app.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                    // No manager to ask: answer metered, so nothing is spent.
                    result.success(manager?.isActiveNetworkMetered ?: true)
                }
                else -> result.notImplemented()
            }
        }
    }
}
