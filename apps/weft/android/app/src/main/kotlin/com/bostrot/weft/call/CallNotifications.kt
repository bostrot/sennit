package com.bostrot.weft.call

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.os.Build
import android.provider.Settings
import com.bostrot.weft.R
import java.security.MessageDigest
import java.security.SecureRandom

/// The incoming-call notification, and the actions on it.
///
/// Kotlin rather than `flutter_local_notifications`, which posts every other
/// notification in Weft, and the reason is the same one that made [SmsBridge] a
/// singleton: **this has to be postable with no Flutter engine.** Telecom binds
/// [WeftConnectionService] to deliver an incoming call, and on a phone that has
/// been asleep that bind can be the thing that starts the process. A
/// notification posted from Dart would arrive after the engine had started, the
/// client had synced and the invite had been decrypted — by which time the call
/// has been ringing silently for several seconds it did not have.
///
/// ## The channel is Dart's
///
/// `weft.calls.ringing` is declared in `notification_channels.dart` and created
/// on every launch. Android fixes a channel's importance and sound at creation
/// and ignores every later attempt to change them, so on a first launch that
/// begins with a call — where this code gets there first — it must be created
/// **exactly as Dart creates it**: `Importance.max`, the phone's ringtone as a
/// ringtone (`USAGE_NOTIFICATION_RINGTONE`) and the same vibration. That is the
/// whole reason the constants below are written out.
///
/// ## Why it rings
///
/// Telecom plays no ringtone for a self-managed call; the app has to. The
/// channel's ringtone sound, with `FLAG_INSISTENT` on the notification, is that
/// ringtone: it repeats until the notification is cancelled — answered,
/// declined, or hung up by the caller, all of which go through
/// [dismissIncoming] — and, being a ringtone, it follows the ring volume and
/// the phone's silent and vibrate modes. The calls channel of 1.0.40 and before
/// (`weft.calls`) had the one-shot notification sound and is deleted here.
object CallNotifications {
    /// Must match `kCallsChannelId` in `notification_channels.dart`.
    const val CHANNEL_ID = "weft.calls.ringing"

    /// Must match `kLegacyCallsChannelId` in `notification_channels.dart`.
    private const val LEGACY_CHANNEL_ID = "weft.calls"

    /// Must match `Importance.max` in `notification_channels.dart`, which is
    /// `IMPORTANCE_MAX` and not `IMPORTANCE_HIGH`. Deprecated in the framework
    /// and still exactly what the plugin sends, so matching it is not a choice.
    private const val IMPORTANCE_MAX = 5

    /// Must match `kCallVibrationPattern` in `notification_channels.dart`.
    private val VIBRATION = longArrayOf(0, 1000, 1000)

    private val ringtoneAttributes: AudioAttributes
        get() = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
            .build()

    const val NOTIFICATION_ID = 0x7CA11

    const val ACTION_ANSWER = "com.bostrot.weft.call.ANSWER"
    const val ACTION_DECLINE = "com.bostrot.weft.call.DECLINE"
    const val EXTRA_CALL_ID = CallBridge.EXTRA_CALL_ID

    /// On the activity intent behind the Answer button. An activity rather
    /// than a broadcast: Android 12 stopped a receiver started from a
    /// notification from opening an activity, so the old broadcast answered
    /// the call with Sennit still behind the lock screen — and on Android 14
    /// an app in the background gets a silenced microphone.
    const val EXTRA_ANSWER = "com.bostrot.weft.call.ANSWER"

    /// Proof that an answer intent came from this process's own notification.
    /// The activity it opens is exported — the launcher, links and the share
    /// sheet all need it — so an answer extra alone could come from any app.
    /// The token lives only in this process and in the immutable
    /// `PendingIntent`, and is spent on first use.
    const val EXTRA_ANSWER_TOKEN = "com.bostrot.weft.call.ANSWER_TOKEN"

    private val random = SecureRandom()

    @Volatile
    private var answerToken: String? = null

    @Volatile
    private var answerTokenCall: String? = null

    /// Whether [intent] is the Answer button of the ringing notification for
    /// [currentCallId]. Spends the token, so a replayed intent answers nothing.
    @Synchronized
    fun takeAnswer(intent: Intent, currentCallId: String?): Boolean {
        if (!intent.getBooleanExtra(EXTRA_ANSWER, false)) return false
        val presented = intent.getStringExtra(EXTRA_ANSWER_TOKEN)
        intent.removeExtra(EXTRA_ANSWER)
        intent.removeExtra(EXTRA_ANSWER_TOKEN)
        val expected = answerToken ?: return false
        val ringing = answerTokenCall ?: return false
        if (presented == null) return false
        if (intent.getStringExtra(EXTRA_CALL_ID) != ringing) return false
        // Before Android 8 there is no Telecom call to compare with.
        if (currentCallId != null && currentCallId != ringing) return false
        if (!MessageDigest.isEqual(presented.toByteArray(), expected.toByteArray())) return false
        answerToken = null
        answerTokenCall = null
        return true
    }

    @Synchronized
    private fun newAnswerToken(callId: String): String {
        val bytes = ByteArray(32)
        random.nextBytes(bytes)
        val token = bytes.joinToString("") { "%02x".format(it) }
        answerToken = token
        answerTokenCall = callId
        return token
    }

    /// Posts the full-screen incoming-call notification.
    ///
    /// The full-screen intent is what turns a heads-up card into a ringing
    /// phone: on a locked device Android launches the intent instead of showing
    /// the notification, and on an unlocked one it shows the card and keeps the
    /// intent for the tap. Weft's own `CallOverlay` draws the sheet once the
    /// activity is up, so the intent is a plain launch rather than a route — the
    /// ringing call is already in `CallServiceState` and the overlay is watching
    /// it.
    fun showIncoming(context: Context, callId: String, callerName: String, video: Boolean) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        ensureChannel(context, manager)

        val full = launchIntent(context, callId)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }

        builder
            // The launcher icon, which is what `flutter_local_notifications` is
            // initialised with (`AndroidInitializationSettings('@mipmap/ic_launcher')`)
            // and therefore what every other Weft notification already shows.
            // Read off `applicationInfo` rather than through `R` so this file
            // stays independent of the generated resource class.
            .setSmallIcon(context.applicationInfo.icon)
            .setContentTitle(callerName)
            .setContentText(
                context.getString(
                    if (video) R.string.call_incoming_video else R.string.call_incoming,
                ),
            )
            .setContentIntent(full)
            .setFullScreenIntent(full, true)
            // Ongoing and non-dismissible: a swipe that removed this would leave
            // a call ringing with nothing on screen to answer it.
            .setOngoing(true)
            .setAutoCancel(false)
            // `CATEGORY_CALL` is what lets this through Do Not Disturb's
            // "allow calls" setting, which is the setting a user who wants to be
            // reachable actually turns on.
            .setCategory(Notification.CATEGORY_CALL)
            // Decline first, answer second: on a watch and in a car the actions
            // are read in order and the destructive one being last is how a
            // scroll ends a call.
            .addAction(
                action(context, android.R.drawable.ic_menu_close_clear_cancel, context.getString(R.string.call_decline), ACTION_DECLINE, callId),
            )
            .addAction(answerAction(context, callId))

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
            builder.setVisibility(Notification.VISIBILITY_PUBLIC)
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            // Before channels the notification carries its own sound.
            @Suppress("DEPRECATION")
            builder
                .setPriority(Notification.PRIORITY_MAX)
                .setSound(Settings.System.DEFAULT_RINGTONE_URI, ringtoneAttributes)
                .setVibrate(VIBRATION)
        }

        val notification = builder.build()
        // Ring until cancelled, rather than once.
        notification.flags = notification.flags or Notification.FLAG_INSISTENT

        try {
            manager.notify(NOTIFICATION_ID, notification)
        } catch (e: SecurityException) {
            // POST_NOTIFICATIONS not granted on 13+. Nothing to do about it from
            // here, and the call is still ringing inside the app.
        }
    }

    fun dismissIncoming(context: Context) {
        synchronized(this) {
            answerToken = null
            answerTokenCall = null
        }
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        manager?.cancel(NOTIFICATION_ID)
    }

    /// Creates `weft.calls.ringing` when it does not exist yet, and removes the
    /// silent calls channel older builds made. See the class comment for why
    /// every value is written out.
    fun ensureChannel(context: Context, manager: NotificationManager) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (manager.getNotificationChannel(LEGACY_CHANNEL_ID) != null) {
            manager.deleteNotificationChannel(LEGACY_CHANNEL_ID)
        }
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            context.getString(R.string.call_channel_name),
            IMPORTANCE_MAX,
        ).apply {
            description = context.getString(R.string.call_channel_description)
            setShowBadge(true)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            setSound(Settings.System.DEFAULT_RINGTONE_URI, ringtoneAttributes)
            enableVibration(true)
            vibrationPattern = VIBRATION
        }
        manager.createNotificationChannel(channel)
    }

    /// The channel of the ongoing-call notification [CallForegroundService]
    /// shows: a status line, so low importance and no sound. Separate from
    /// the ringing channel, whose ringtone would otherwise play when a call
    /// connects.
    const val ONGOING_CHANNEL_ID = "weft.calls.ongoing"

    fun ensureOngoingChannel(context: Context, manager: NotificationManager) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (manager.getNotificationChannel(ONGOING_CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            ONGOING_CHANNEL_ID,
            context.getString(R.string.call_ongoing_channel_name),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = context.getString(R.string.call_ongoing_channel_description)
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
        }
        manager.createNotificationChannel(channel)
    }

    /// A launch of the app itself, brought to the front.
    private fun answerAction(context: Context, callId: String): Notification.Action {
        val intent = context.packageManager
            .getLaunchIntentForPackage(context.packageName)
            ?.apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                putExtra(EXTRA_CALL_ID, callId)
                putExtra(EXTRA_ANSWER, true)
                putExtra(EXTRA_ANSWER_TOKEN, newAnswerToken(callId))
            }
            ?: Intent()
        // Its own request code, so it does not overwrite the content intent's
        // extras: both point at the same activity.
        val pending = PendingIntent.getActivity(context, 1, intent, pendingFlags())
        val title = context.getString(R.string.call_answer)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Notification.Action.Builder(
                android.graphics.drawable.Icon.createWithResource(context, android.R.drawable.ic_menu_call),
                title,
                pending,
            ).build()
        } else {
            @Suppress("DEPRECATION")
            Notification.Action.Builder(android.R.drawable.ic_menu_call, title, pending).build()
        }
    }

    private fun launchIntent(context: Context, callId: String): PendingIntent {
        val intent = context.packageManager
            .getLaunchIntentForPackage(context.packageName)
            ?.apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                putExtra(EXTRA_CALL_ID, callId)
            }
            ?: Intent()
        return PendingIntent.getActivity(context, 0, intent, pendingFlags())
    }

    private fun action(
        context: Context,
        icon: Int,
        title: String,
        action: String,
        callId: String,
    ): Notification.Action {
        val intent = Intent(context, CallActionReceiver::class.java).apply {
            this.action = action
            putExtra(EXTRA_CALL_ID, callId)
            setPackage(context.packageName)
        }
        val pending = PendingIntent.getBroadcast(
            context,
            action.hashCode(),
            intent,
            pendingFlags(),
        )
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Notification.Action.Builder(
                android.graphics.drawable.Icon.createWithResource(context, icon),
                title,
                pending,
            ).build()
        } else {
            @Suppress("DEPRECATION")
            Notification.Action.Builder(icon, title, pending).build()
        }
    }

    /// `FLAG_IMMUTABLE` from 23, and required from 31. The intents here carry
    /// everything they need, so there is nothing for a recipient to fill in.
    private fun pendingFlags(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
}

/// Answer and decline, from the notification.
///
/// A broadcast receiver rather than an activity, and it deliberately does *not*
/// wake Flutter to decide anything: the answer goes to [CallBridge], which holds
/// it if Dart is not listening and replays it when it is. That replay is the
/// whole reason answering from a locked screen works at all — the tap arrives
/// long before an engine exists.
///
/// Answering also launches the app, because the peer connection lives in the
/// main isolate. That is a property of the architecture rather than a bug to fix
/// here: the same wall that makes every message action `showsUserInterface: true`
/// stands in front of a call, and harder, because there is a camera behind it.
class CallActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val callId = intent.getStringExtra(CallNotifications.EXTRA_CALL_ID)
        CallNotifications.dismissIncoming(context)

        when (intent.action) {
            CallNotifications.ACTION_ANSWER -> {
                CallBridge.onAnswer()
                context.packageManager
                    .getLaunchIntentForPackage(context.packageName)
                    ?.apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        putExtra(CallNotifications.EXTRA_CALL_ID, callId)
                    }
                    ?.let { context.startActivity(it) }
            }

            CallNotifications.ACTION_DECLINE -> CallBridge.onDecline()
        }
    }
}
