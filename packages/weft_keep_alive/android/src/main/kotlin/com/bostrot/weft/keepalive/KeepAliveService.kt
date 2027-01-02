package com.bostrot.weft.keepalive

import android.app.Notification
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log

/// Keeps the process running while somebody holds it. Does no work itself.
class KeepAliveService : Service(), Holds.Host<KeepAliveService.Notice> {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        holds.started(this)
        return START_NOT_STICKY
    }

    override fun toForeground(notice: Notice): Boolean {
        val type = typeFor(Build.VERSION.SDK_INT)
        try {
            if (type == null) {
                startForeground(NOTIFICATION, build(notice))
            } else {
                startForeground(NOTIFICATION, build(notice), type)
            }
        } catch (e: Exception) {
            Log.i(TAG, "No foreground service: ${e.javaClass.simpleName}")
            return false
        }
        // Battery use set to "Restricted" refuses it without an error.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || isForeground(foregroundServiceType)) {
            return true
        }
        Log.i(TAG, "No foreground service: refused without an error")
        return false
    }

    private fun build(notice: Notice): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, notice.channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(applicationInfo.icon)
            .setContentTitle(notice.title)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setProgress(0, 0, true)
            .setOngoing(true)
            .setLocalOnly(true)
            .build()
    }

    /// The minutes of a short service are over.
    override fun onTimeout(startId: Int) = timeOver()

    override fun onTimeout(startId: Int, fgsType: Int) = timeOver()

    private fun timeOver() {
        Log.i(TAG, "The system ended the time")
        holds.timeOver(this)
    }

    override fun end() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        holds.destroyed(this)
        super.onDestroy()
    }

    class Notice(val channelId: String, val title: String)

    companion object {
        private const val TAG = "SennitKeepAlive"
        private const val NOTIFICATION = 7412

        private val holds = Holds<Notice>()

        /// The kind without a daily limit where there is one.
        internal fun typeFor(sdk: Int): Int? = when {
            sdk >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE ->
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE
            sdk >= Build.VERSION_CODES.Q -> ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            else -> null
        }

        /// Whether a service that says it is of [type] is in the foreground.
        internal fun isForeground(type: Int): Boolean =
            type != ServiceInfo.FOREGROUND_SERVICE_TYPE_NONE

        /// [answered] gets whether the process is kept running.
        fun start(context: Context, token: String, notice: Notice, answered: (Boolean) -> Unit) =
            holds.start(token, notice, answered) {
                try {
                    // `startService`, not `startForegroundService`: that one is
                    // a promise Android crashes the app over when the foreground
                    // is refused afterwards. A button on a notification may use
                    // both.
                    context.startService(Intent(context, KeepAliveService::class.java))
                    true
                } catch (e: Exception) {
                    Log.i(TAG, "No service: ${e.javaClass.simpleName}")
                    false
                }
            }

        fun stop(token: String) = holds.stop(token)
    }
}
