package com.bostrot.weft.call

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import com.bostrot.weft.R

/// Keeps a call alive while Weft is in the background.
///
/// Without this a call is subject to every power-saving rule Android has: Doze
/// stops the network after a few minutes of a stationary screen-off device,
/// background execution limits stop the process doing work at all, and the peer
/// connection dies quietly with the audio still apparently running. A
/// `FOREGROUND_SERVICE_TYPE_PHONE_CALL` service is the documented exemption, and
/// its notification is the price — which is the right price, because a phone
/// call that is happening should say so.
///
/// The type matters as much as the service. From Android 14 a foreground service
/// must declare a type and hold the matching permission, and the `phoneCall`
/// type additionally requires that a self-managed `ConnectionService` call is in
/// progress — which is exactly what [WeftConnectionService] has just created. A
/// build that started this without one is refused at `startForeground` with a
/// `ForegroundServiceStartNotAllowedException`, so the ordering here is not a
/// style choice: the connection exists first, always.
class CallForegroundService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val name = intent?.getStringExtra(EXTRA_NAME) ?: "Call"
        val video = intent?.getBooleanExtra(EXTRA_VIDEO, false) ?: false

        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        if (manager != null) CallNotifications.ensureOngoingChannel(this, manager)

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    ongoing(name, video),
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL,
                )
            } else {
                startForeground(NOTIFICATION_ID, ongoing(name, video))
            }
        } catch (e: Exception) {
            // Android 14+ refuses the `phoneCall` type when Telecom has no call
            // — the fallback path where the phone account could not be
            // registered at all. The call carries on in the foreground; what is
            // lost is surviving Doze, which is a degraded call rather than none.
            //
            // Stopping is only safe because [start] used `startService` while
            // the app was in front. A service started with
            // `startForegroundService` that stops before `startForeground`
            // succeeded is not refused, it takes the whole process down
            // ("did not then call Service.startForeground()").
            stopSelf()
            return START_NOT_STICKY
        }
        // Not sticky: a restarted service with no call behind it would show an
        // ongoing-call notification for a call that ended while the process was
        // dead.
        return START_NOT_STICKY
    }

    private fun ongoing(name: String, video: Boolean): Notification {
        val launch = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            // Tapping the notification is asking for the call. The bar at the
            // top of the app would get there too, but only in a second tap.
            putExtra(CallBridge.EXTRA_OPEN_CALL, true)
        } ?: Intent()
        val pending = PendingIntent.getActivity(
            this,
            // Its own request code: `PendingIntent`s are matched without their
            // extras, so sharing 0 with other launch intents would hand them
            // this one's "open the call" with `FLAG_UPDATE_CURRENT`.
            NOTIFICATION_ID,
            launch,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            },
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(applicationInfo.icon)
            .setContentTitle(name)
            .setContentText(
                getString(
                    if (video) {
                        R.string.call_in_progress_video
                    } else {
                        R.string.call_in_progress
                    },
                ),
            )
            .setContentIntent(pending)
            .setOngoing(true)
            .setCategory(Notification.CATEGORY_CALL)
            // No full-screen intent and no sound: this one is a status line, not
            // a summons. The ringing notification is `CallNotifications`.
            .setOnlyAlertOnce(true)
            .build()
    }

    companion object {
        private const val CHANNEL_ID = CallNotifications.ONGOING_CHANNEL_ID
        private const val NOTIFICATION_ID = 0x7CA12
        private const val EXTRA_NAME = "com.bostrot.weft.call.NAME"
        private const val EXTRA_VIDEO = CallBridge.EXTRA_VIDEO

        /// [promise] false never falls back to `startForegroundService`: for
        /// a caller that cannot tell whether the app is still in front.
        fun start(context: Context, name: String, video: Boolean, promise: Boolean = true) {
            val intent = Intent(context, CallForegroundService::class.java).apply {
                putExtra(EXTRA_NAME, name)
                putExtra(EXTRA_VIDEO, video)
            }
            // A plain `startService` first. Whoever starts a call has Sennit
            // in front of them, and so does whoever answers it inside the app,
            // and a service started that way that cannot go foreground simply
            // stops. `startForegroundService` makes a promise instead: miss
            // `startForeground` — a refused type, or `stop` arriving before
            // `onStartCommand` ran — and Android kills the app. That is the
            // caller's crash this guards against, so the promise is only made
            // where it is the sole way in: answering from the lock screen,
            // with the app in the background, where `startService` throws.
            try {
                context.startService(intent)
                return
            } catch (e: IllegalStateException) {
                // Background start refused (Android 8+). Fall through.
            } catch (e: SecurityException) {
                return
            }
            if (!promise || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            try {
                context.startForegroundService(intent)
            } catch (e: Exception) {
                // Started from the background on a build that refuses it. Same
                // trade as the `startForeground` failure above.
            }
        }

        fun stop(context: Context) {
            try {
                context.stopService(Intent(context, CallForegroundService::class.java))
            } catch (e: Exception) {
                // Already gone.
            }
        }
    }
}
