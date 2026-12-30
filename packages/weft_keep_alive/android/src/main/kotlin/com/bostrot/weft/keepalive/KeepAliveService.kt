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
///
/// Main thread only, as Flutter's channels are.
class KeepAliveService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notice = holds.values.lastOrNull()
        if (notice == null) {
            // Over before the service was up.
            answer(false)
            finish()
            return START_NOT_STICKY
        }
        val running = instance === this
        val kept = try {
            val notification = build(notice)
            when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE ->
                    startForeground(NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE)
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q ->
                    startForeground(NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
                else -> startForeground(NOTIFICATION, notification)
            }
            instance = this
            true
        } catch (e: Exception) {
            Log.i(TAG, "No foreground service: ${e.javaClass.simpleName}")
            // What an earlier hold started goes on.
            running
        }
        answer(kept)
        if (!kept) finish()
        return START_NOT_STICKY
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

    /// The minutes of a short service are over. Staying would end the app.
    override fun onTimeout(startId: Int) = timeOver()

    override fun onTimeout(startId: Int, fgsType: Int) = timeOver()

    private fun timeOver() {
        Log.i(TAG, "The system ended the time")
        holds.clear()
        finish()
    }

    private fun finish() {
        if (instance === this) instance = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    class Notice(val channelId: String, val title: String)

    companion object {
        private const val TAG = "SennitKeepAlive"
        private const val NOTIFICATION = 7412

        /// The one in the foreground, or null.
        private var instance: KeepAliveService? = null
        private val holds = LinkedHashMap<String, Notice>()
        private val asking = mutableListOf<(Boolean) -> Unit>()

        private fun answer(kept: Boolean) {
            val asked = asking.toList()
            asking.clear()
            asked.forEach { it(kept) }
        }

        /// [answered] gets whether the process is kept running.
        fun start(context: Context, token: String, notice: Notice, answered: (Boolean) -> Unit) {
            holds[token] = notice
            asking += answered
            try {
                // `startService`, not `startForegroundService`: that one is a
                // promise Android crashes the app over when the foreground is
                // refused afterwards. A button on a notification may use both.
                context.startService(Intent(context, KeepAliveService::class.java))
            } catch (e: Exception) {
                Log.i(TAG, "No service: ${e.javaClass.simpleName}")
                answer(instance != null)
            }
        }

        fun stop(token: String) {
            if (holds.remove(token) == null || holds.isNotEmpty()) return
            instance?.finish()
        }
    }
}
