package com.bostrot.weft.call

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.view.WindowManager
import java.lang.ref.WeakReference

/// Puts Sennit in front of the keyguard while a call rings or runs.
///
/// A full-screen intent on a locked phone starts the activity, but an activity
/// that does not ask to be shown when locked starts *behind* the keyguard: the
/// phone wakes, rings, and shows the lock screen. So the activity asks — only
/// when it was opened for a call, and only until the call is over. Showing the
/// whole app over the lock screen for longer would hand every conversation to
/// whoever picks the phone up.
///
/// Two intents open the activity for a call: the ringing notification posted
/// by [CallNotifications] (with [CallBridge.EXTRA_CALL_ID]), and the one the
/// headless stack posts under the same notification id before the app runs.
object CallLockScreen {
    /// `flutter_local_notifications` puts the notification id on the intent it
    /// opens the app with, under this key.
    private const val PLUGIN_NOTIFICATION_ID = "notificationId"

    private var shownFor: WeakReference<Activity>? = null

    fun onIntent(activity: Activity, intent: Intent?) {
        if (intent == null || !isForCall(intent)) return
        show(activity, true)
        shownFor = WeakReference(activity)
        // Answered from the notification: the app is opening now, which is
        // what lets the call service go foreground and the microphone run.
        // Only with the token from that notification, for the call ringing
        // now: this activity is exported, and another app's intent must not
        // be able to pick up a call.
        if (CallNotifications.takeAnswer(intent, CallBridge.currentCallId())) {
            CallBridge.answerFromNotification(activity.applicationContext)
        }
    }

    fun isForCall(intent: Intent): Boolean =
        intent.hasExtra(CallBridge.EXTRA_CALL_ID) ||
            intent.getIntExtra(PLUGIN_NOTIFICATION_ID, -1) == CallNotifications.NOTIFICATION_ID

    /// Gives the lock screen back once no call is left.
    fun releaseIfIdle(activity: Activity) {
        if (CallBridge.hasCall()) return
        release(activity)
    }

    /// Called as the call ends, wherever the activity is.
    fun release() {
        shownFor?.get()?.let { activity -> activity.runOnUiThread { release(activity) } }
    }

    fun forget(activity: Activity) {
        if (shownFor?.get() === activity) shownFor = null
    }

    private fun release(activity: Activity) {
        if (shownFor?.get() !== activity) return
        shownFor = null
        show(activity, false)
    }

    @Suppress("DEPRECATION")
    private fun show(activity: Activity, enabled: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            activity.setShowWhenLocked(enabled)
            activity.setTurnScreenOn(enabled)
        } else {
            val flags = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            if (enabled) activity.window.addFlags(flags) else activity.window.clearFlags(flags)
        }
    }
}
