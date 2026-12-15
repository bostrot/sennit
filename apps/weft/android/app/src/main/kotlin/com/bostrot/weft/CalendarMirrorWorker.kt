package com.bostrot.weft

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import com.bostrot.weft.call.WebRtcAudioOwner
import com.bostrot.weft.sync.SyncEngineHolder
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/// Keeps the "Sennit" calendar in the phone's calendar store in step while
/// Sennit is closed: shared calendars move, invitations end. Every few hours
/// WorkManager runs this, which starts a headless engine on the
/// `--calendar-mirror` entrypoint (`calendar_mirror_background.dart`), waits
/// for it to say it is done, and destroys it.
///
/// Stands aside while the UI or the sync daemon runs: both have the stores
/// open, and the UI syncs the calendar itself on start.
class CalendarMirrorWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result {
        if (SyncEngineHolder.engineAlive) return Result.success()
        val done = CountDownLatch(1)
        val engine = AtomicReference<FlutterEngine?>()
        val main = Handler(Looper.getMainLooper())
        main.post {
            try {
                val loader = FlutterInjector.instance().flutterLoader()
                if (!loader.initialized()) {
                    loader.startInitialization(applicationContext)
                    loader.ensureInitializationComplete(applicationContext, null)
                }
                val started = FlutterEngine(applicationContext)
                engine.set(started)
                MethodChannel(started.dartExecutor.binaryMessenger, CHANNEL)
                    .setMethodCallHandler { call, result ->
                        if (call.method == "done") {
                            result.success(null)
                            done.countDown()
                        } else {
                            result.notImplemented()
                        }
                    }
                GeneratedPluginRegistrant.registerWith(started)
                WebRtcAudioOwner.keepOut(started)
                started.dartExecutor.executeDartEntrypoint(
                    DartExecutor.DartEntrypoint.createDefault(),
                    listOf(ARGUMENT),
                )
            } catch (e: Exception) {
                done.countDown()
            }
        }
        done.await(TIMEOUT_SECONDS, TimeUnit.SECONDS)
        main.post { engine.getAndSet(null)?.destroy() }
        return Result.success()
    }

    companion object {
        private const val WORK = "sennit-calendar-mirror"
        private const val CHANNEL = "com.bostrot.weft/calendar_mirror"
        private const val ARGUMENT = "--calendar-mirror"
        private const val TIMEOUT_SECONDS = 90L

        /// Runs the sync every six hours while [enabled], and never once off.
        fun schedule(context: Context, enabled: Boolean) {
            val work = WorkManager.getInstance(context)
            if (!enabled) {
                work.cancelUniqueWork(WORK)
                return
            }
            work.enqueueUniquePeriodicWork(
                WORK,
                ExistingPeriodicWorkPolicy.KEEP,
                PeriodicWorkRequestBuilder<CalendarMirrorWorker>(6, TimeUnit.HOURS).build(),
            )
        }
    }
}
