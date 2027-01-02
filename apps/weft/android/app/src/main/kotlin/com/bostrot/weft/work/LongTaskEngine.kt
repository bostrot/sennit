package com.bostrot.weft.work

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.bostrot.weft.NetworkChannel
import com.bostrot.weft.call.WebRtcAudioOwner
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant

/// Goes on with downloads while the app is closed: an engine without a window
/// on the `--long-tasks` entrypoint (`long_tasks_background.dart`), which
/// opens neither the app's stores nor its Matrix client.
///
/// Main thread only, like the engine itself.
object LongTaskEngine {
    private const val NAME = "com.bostrot.weft/long_tasks_run"
    private const val ARGUMENT = "--long-tasks"
    private const val STOP_GRACE_MS = 3000L

    private val main = Handler(Looper.getMainLooper())
    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null
    private var owner: LongTasks.Owner? = null
    private var app: Context? = null

    @Volatile
    var idle = true
        private set

    fun start(context: Context) {
        if (engine != null || LongTasks.windowOpen) return
        val app = context.applicationContext
        this.app = app
        try {
            val loader = FlutterInjector.instance().flutterLoader()
            if (!loader.initialized()) {
                loader.startInitialization(app)
                loader.ensureInitializationComplete(app, null)
            }
            val started = FlutterEngine(app)
            engine = started
            idle = false
            channel = MethodChannel(started.dartExecutor.binaryMessenger, NAME).apply {
                setMethodCallHandler { call, result ->
                    if (call.method == "done") {
                        result.success(null)
                        main.post { destroy(started) }
                    } else {
                        result.notImplemented()
                    }
                }
            }
            GeneratedPluginRegistrant.registerWith(started)
            WebRtcAudioOwner.keepOut(started)
            NetworkChannel.register(app, started)
            owner = LongTasks.register(app, started, window = false)
            started.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint.createDefault(),
                listOf(ARGUMENT),
            )
        } catch (e: Exception) {
            Log.w(LongTasks.TAG, "Long tasks did not start: ${e.javaClass.simpleName}")
            engine?.let(::destroy)
        }
    }

    /// Leaves the downloads where they are, for the app or a later run to go
    /// on with. Destroyed after a grace period if it does not answer; the
    /// file each one is written to is good up to its last byte either way.
    fun stop() {
        val running = engine ?: return
        try {
            channel?.invokeMethod("suspend", null)
        } catch (e: Exception) {
            destroy(running)
            return
        }
        main.postDelayed({ destroy(running) }, STOP_GRACE_MS)
    }

    private fun destroy(which: FlutterEngine) {
        if (engine !== which) return
        engine = null
        channel = null
        idle = true
        which.destroy()
        val app = app ?: return
        owner?.let { LongTasks.engineGone(app, it) }
        owner = null
    }
}
