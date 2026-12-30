package com.bostrot.weft.keepalive

import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/// The channel to [KeepAliveService], in every engine of the process.
class KeepAlivePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel

    /// What this engine holds, given up with it.
    private val tokens = mutableSetOf<String>()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "com.bostrot.weft/keep_alive")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        tokens.forEach(KeepAliveService::stop)
        tokens.clear()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val token = call.argument<String>("token")
        if (token == null) {
            result.error("bad_args", "token is required", null)
            return
        }
        when (call.method) {
            "start" -> {
                tokens += token
                KeepAliveService.start(
                    context,
                    token,
                    KeepAliveService.Notice(
                        channelId = call.argument<String>("channelId") ?: "",
                        title = call.argument<String>("title") ?: "",
                    ),
                    result::success,
                )
            }
            "stop" -> {
                tokens -= token
                KeepAliveService.stop(token)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }
}
