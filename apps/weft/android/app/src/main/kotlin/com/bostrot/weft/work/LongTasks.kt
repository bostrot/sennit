package com.bostrot.weft.work

import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import com.bostrot.weft.MainActivity
import com.bostrot.weft.sync.SyncEngineHolder
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.TimeUnit

/// The Android end of `BackgroundWork`: one notification for every long task,
/// [LongTaskService] behind it while the system allows, and [LongTaskWorker]
/// for what is left when it does not. See `docs/architecture/long-tasks.md`.
object LongTasks {
    private const val NAME = "com.bostrot.weft/long_tasks"
    private const val PREFS = "sennit_long_tasks"
    private const val KEY_PENDING = "pending"
    private const val KEY_WIFI_ONLY = "wifi_only"
    private const val PERIODIC = "sennit-long-tasks"
    private const val SOON = "sennit-long-tasks-soon"
    const val EXTRA_ACTION = "action"

    /// What `BackgroundWork` wants shown.
    class Status(
        val id: Int,
        val channelId: String,
        val title: String,
        val text: String,
        val percent: Int?,
        val lines: List<String>,
        val actionId: Int?,
        val actionLabel: String?,
        val link: String?,
        val keepAwake: Boolean,
        val brief: Boolean,
    )

    private val main = Handler(Looper.getMainLooper())
    private var owner: MethodChannel? = null

    /// Null when nothing runs.
    var status: Status? = null
        private set

    /// When a task last got further, on the clock that runs while the phone
    /// sleeps.
    @Volatile
    var movedAt = 0L
        private set

    /// The engine that was registered last has the tasks: the app's, or the
    /// one [LongTaskEngine] starts without it.
    fun register(context: Context, engine: FlutterEngine) {
        val app = context.applicationContext
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, NAME)
        owner = channel
        channel.setMethodCallHandler { call, result ->
            // An engine on its way out has nothing more to say about the
            // notification of the one that took over.
            if (owner !== channel) {
                result.success(false)
                return@setMethodCallHandler
            }
            when (call.method) {
                "show" -> {
                    ensureChannel(app, call.arguments())
                    val last = status
                    status = read(call.arguments())
                    if (last != null && last.percent != status?.percent) {
                        movedAt = SystemClock.elapsedRealtime()
                    }
                    result.success(present(app))
                }
                "stop" -> {
                    stop(app)
                    result.success(null)
                }
                "tell" -> {
                    ensureChannel(app, call.arguments())
                    tell(app, call.arguments())
                    result.success(null)
                }
                "resumeLater" -> {
                    plan(
                        app,
                        pending = call.argument<Boolean>("pending") ?: false,
                        wifiOnly = call.argument<Boolean>("wifiOnly") ?: false,
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun read(map: Map<String, Any?>?): Status? {
        if (map == null) return null
        return Status(
            id = (map["id"] as Number).toInt(),
            channelId = map["channelId"] as String,
            title = map["title"] as String,
            text = map["text"] as? String ?: "",
            percent = (map["percent"] as? Number)?.toInt(),
            lines = (map["lines"] as? List<*>)?.filterIsInstance<String>() ?: emptyList(),
            actionId = (map["actionId"] as? Number)?.toInt(),
            actionLabel = map["actionLabel"] as? String,
            link = map["link"] as? String,
            keepAwake = map["keepAwake"] as? Boolean ?: true,
            brief = map["brief"] as? Boolean ?: false,
        )
    }

    /// Whether the system keeps the app running for [status] now.
    private fun present(context: Context): Boolean {
        val service = LongTaskService.instance
        if (service != null) {
            service.update()
            return true
        }
        // With the app away the system would refuse a service at every step.
        if (LongTaskWorker.active && !isVisible()) return presentWithoutService(context)
        try {
            // `startService`, not `startForegroundService`: the app is in
            // front or was a moment ago, where both may start one, and this
            // one makes no promise that Android crashes the app over when the
            // task ends before the service is up.
            context.startService(Intent(context, LongTaskService::class.java))
            return true
        } catch (e: IllegalStateException) {
            Log.i(TAG, "No service from the background: ${e.javaClass.simpleName}")
        }
        return presentWithoutService(context)
    }

    private fun isVisible(): Boolean {
        val process = ActivityManager.RunningAppProcessInfo()
        ActivityManager.getMyMemoryState(process)
        return process.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE
    }

    /// While [LongTaskWorker] runs, it is what keeps the process up, and the
    /// notification is an ordinary one.
    fun presentWithoutService(context: Context): Boolean {
        val status = status ?: return false
        if (!LongTaskWorker.active) return false
        manager(context).notify(status.id, build(context, status))
        return true
    }

    private fun stop(context: Context) {
        val last = status
        status = null
        LongTaskService.instance?.finish()
        if (last != null) manager(context).cancel(last.id)
        // Stopped with something left to do: it waits for a network.
        if (isPending(context)) soon(context)
    }

    /// The system ended the service or refused it. The task goes on in this
    /// process for as long as that lasts, and after it where it can.
    fun stoppedBySystem(context: Context) {
        val last = status
        status = null
        if (last != null) manager(context).cancel(last.id)
        owner?.invokeMethod("stopped", null)
        if (isPending(context)) soon(context)
    }

    /// [LongTaskWorker]'s time is over. [again] when there is a point in
    /// another run right away; otherwise the next one comes with the period.
    fun runEnded(context: Context, again: Boolean) {
        // The app was opened, or may run a service from the background.
        if (LongTaskService.instance != null) return
        if (!SyncEngineHolder.uiRunning) {
            owner = null
            LongTaskEngine.stop()
        }
        val last = status
        status = null
        if (last != null) {
            manager(context).cancel(last.id)
            owner?.invokeMethod("stopped", null)
        }
        if (again && isPending(context)) soon(context, ExistingWorkPolicy.APPEND_OR_REPLACE)
    }

    /// [LongTaskEngine] is done. Without the app, nothing else has a task.
    fun engineGone(context: Context) {
        if (SyncEngineHolder.uiRunning) return
        owner = null
        if (status != null) stop(context)
    }

    /// Something keeps the process running again: show what runs.
    fun allowed() {
        main.post { owner?.invokeMethod("allowed", null) }
    }

    fun onAction(id: Int) {
        owner?.invokeMethod("action", id)
    }

    /// The app's window is gone, and with it the engine its tasks ran in.
    /// Downloads go on in one of their own; for the rest the notification
    /// would claim work that no longer happens.
    fun onUiGone(context: Context) {
        val app = context.applicationContext
        owner = null
        main.postDelayed({
            if (SyncEngineHolder.uiRunning) return@postDelayed
            if (isPending(app)) {
                LongTaskEngine.start(app)
            } else if (LongTaskEngine.idle) {
                stop(app)
            }
        }, 500)
    }

    // ------------------------------------------------------------- later

    fun isPending(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_PENDING, false)

    private fun plan(context: Context, pending: Boolean, wifiOnly: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putBoolean(KEY_PENDING, pending)
            .putBoolean(KEY_WIFI_ONLY, wifiOnly)
            .apply()
        val work = WorkManager.getInstance(context)
        if (!pending) {
            work.cancelUniqueWork(PERIODIC)
            work.cancelUniqueWork(SOON)
            return
        }
        // The net under everything else: a process that was ended, a phone
        // that was restarted.
        work.enqueueUniquePeriodicWork(
            PERIODIC,
            ExistingPeriodicWorkPolicy.UPDATE,
            PeriodicWorkRequestBuilder<LongTaskWorker>(15, TimeUnit.MINUTES)
                .setInitialDelay(15, TimeUnit.MINUTES)
                .setConstraints(network(context))
                .build(),
        )
    }

    /// As soon as there is the network it needs.
    private fun soon(
        context: Context,
        policy: ExistingWorkPolicy = ExistingWorkPolicy.KEEP,
    ) {
        WorkManager.getInstance(context).enqueueUniqueWork(
            SOON,
            policy,
            OneTimeWorkRequestBuilder<LongTaskWorker>()
                .setInitialDelay(5, TimeUnit.SECONDS)
                .setConstraints(network(context))
                .build(),
        )
    }

    private fun network(context: Context): Constraints {
        val wifiOnly = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getBoolean(KEY_WIFI_ONLY, false)
        return Constraints.Builder()
            .setRequiredNetworkType(if (wifiOnly) NetworkType.UNMETERED else NetworkType.CONNECTED)
            .build()
    }

    // ----------------------------------------------------- notifications

    private fun manager(context: Context) =
        context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun ensureChannel(context: Context, map: Map<String, Any?>?) {
        if (map == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        manager(context).createNotificationChannel(
            NotificationChannel(
                map["channelId"] as String,
                map["channelName"] as String,
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = map["channelDescription"] as? String
                setShowBadge(false)
                setSound(null, null)
                enableVibration(false)
            },
        )
    }

    fun build(context: Context, status: Status): Notification {
        val builder = NotificationCompat.Builder(context, status.channelId)
            .setSmallIcon(context.applicationInfo.icon)
            .setContentTitle(status.title)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setShowWhen(false)
            .setLocalOnly(true)
            .setProgress(100, status.percent ?: 0, status.percent == null)
            .setContentIntent(open(context, status.id, status.link))
            // Right after it began a task may be a short one: the system then
            // holds the notification back for ten seconds.
            .setForegroundServiceBehavior(
                if (status.brief) {
                    NotificationCompat.FOREGROUND_SERVICE_DEFERRED
                } else {
                    NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE
                },
            )
        if (status.text.isNotEmpty()) builder.setContentText(status.text)
        if (status.lines.isNotEmpty()) {
            val style = NotificationCompat.InboxStyle()
            status.lines.forEach(style::addLine)
            builder.setStyle(style)
        }
        if (status.actionId != null && status.actionLabel != null) {
            builder.addAction(
                0,
                status.actionLabel,
                PendingIntent.getService(
                    context,
                    status.actionId,
                    Intent(context, LongTaskService::class.java)
                        .putExtra(EXTRA_ACTION, status.actionId),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
        }
        return builder.build()
    }

    private fun tell(context: Context, map: Map<String, Any?>?) {
        if (map == null) return
        val id = (map["id"] as Number).toInt()
        val notification = NotificationCompat.Builder(context, map["channelId"] as String)
            .setSmallIcon(context.applicationInfo.icon)
            .setContentTitle(map["title"] as String)
            .setContentText(map["text"] as? String)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setSilent(true)
            .setLocalOnly(true)
            .setAutoCancel(true)
            .setContentIntent(open(context, id, map["link"] as? String))
            .build()
        manager(context).notify(id, notification)
    }

    private fun open(context: Context, id: Int, link: String?): PendingIntent {
        val intent = if (link == null) {
            Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                .setClass(context, MainActivity::class.java)
        } else {
            Intent(Intent.ACTION_VIEW, Uri.parse(link), context, MainActivity::class.java)
        }
        return PendingIntent.getActivity(
            context,
            id,
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    const val TAG = "SennitLongTasks"
}
