package com.bostrot.weft.work

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log

/// Keeps the process running, and the processor on, while a long task does.
///
/// Does no work of its own; the tasks run in the Flutter engine. Started and
/// stopped by [LongTasks] with the first and the last of them, so it never
/// runs for nothing.
class LongTaskService : Service() {
    private var awake: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.hasExtra(LongTasks.EXTRA_ACTION) == true) {
            LongTasks.onAction(intent.getIntExtra(LongTasks.EXTRA_ACTION, 0))
            if (instance == null) stopSelf()
            return START_NOT_STICKY
        }
        val status = LongTasks.status
        if (status == null) {
            // Over before the service was up.
            finish()
            return START_NOT_STICKY
        }
        try {
            val notification = LongTasks.build(this, status)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    status.id,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(status.id, notification)
            }
            instance = this
            holdAwake(LongTasks.keepAwake)
        } catch (e: Exception) {
            // Started too long after the app was left, or today's time for
            // this kind of service is used up.
            Log.i(LongTasks.TAG, "No foreground service: ${e.javaClass.simpleName}")
            finish()
            if (!LongTasks.presentWithoutService(this)) LongTasks.stoppedBySystem(this)
        }
        // Not sticky: without the engine there is nothing to keep running.
        // `LongTaskWorker` brings back what can go on.
        return START_NOT_STICKY
    }

    fun update() {
        val status = LongTasks.status ?: return
        val manager =
            getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
        manager.notify(status.id, LongTasks.build(this, status))
        holdAwake(LongTasks.keepAwake)
    }

    /// Android 15 gives this kind of service six hours a day, and ends the
    /// app if it has not stopped a few seconds after this.
    override fun onTimeout(startId: Int, fgsType: Int) {
        Log.i(LongTasks.TAG, "The system ended the time for long tasks")
        finish()
        LongTasks.stoppedBySystem(this)
    }

    fun finish() {
        instance = null
        holdAwake(false)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        holdAwake(false)
        super.onDestroy()
    }

    /// With a limit, set anew by every step forward: a task that hangs lets
    /// the phone sleep.
    private fun holdAwake(hold: Boolean) {
        if (!hold) {
            awake?.let { if (it.isHeld) it.release() }
            awake = null
            return
        }
        val lock = awake ?: (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "sennit:long-task")
            .apply { setReferenceCounted(false) }
            .also { awake = it }
        lock.acquire(AWAKE_MS)
    }

    companion object {
        private const val AWAKE_MS = 10 * 60 * 1000L

        /// The one in the foreground, or null.
        var instance: LongTaskService? = null
            private set
    }
}
