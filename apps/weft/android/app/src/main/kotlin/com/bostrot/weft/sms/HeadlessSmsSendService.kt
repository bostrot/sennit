package com.bostrot.weft.sms

import android.app.Service
import android.content.Intent
import android.net.Uri
import android.os.IBinder
import android.telephony.TelephonyManager
import android.util.Log

/// "Respond via message" — the quick reply on the incoming-call screen.
///
/// Required of the default SMS app: without this service declared, Weft is not
/// eligible for the role, and the dialer's message button has nowhere to go.
///
/// Headless is the whole design. This is started by the *dialer*, while a call
/// is ringing, often over a locked screen, and frequently with Weft not running
/// at all. Starting a Flutter engine to send eight words would take longer than
/// the call rings and would need the user to unlock first — so the send happens
/// entirely in Kotlin, through the same [SmsSender] the app uses, and the
/// message lands in the system provider where Dart will read it the next time
/// it looks. That path is not a shortcut around the app's own send; it is the
/// same write, reached without an engine.
///
/// Android's own phone app does not start this: since Android 8 at the latest
/// Telecom sends the answer itself. Another phone app that came with the phone
/// may, with `startService` or with `startForegroundService`, and does not say
/// which. The second is a promise that [startForeground] is called, whatever
/// the intent holds; one that is not kept ends the whole app.
///
/// The service stops itself as soon as the send is handed to the radio.
/// Delivery arrives later on a broadcast, which [SmsStatusReceiver] handles in
/// whatever process is alive by then.
class HeadlessSmsSendService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        serve(
            // The type is the manifest's.
            promise = { startForeground(SmsNotifications.ID_SENDING, SmsNotifications.sending(this)) },
            work = { handle(intent) },
            end = {
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf(startId)
            },
            failed = ::say,
        )
        return START_NOT_STICKY
    }

    private fun say(step: String, why: Exception) {
        Log.w(TAG, "respond-via-message: $step failed: ${why.javaClass.simpleName}")
    }

    private fun handle(intent: Intent?) {
        if (intent?.action != TelephonyManager.ACTION_RESPOND_VIA_MESSAGE) return

        val body = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim()
        if (body.isNullOrEmpty()) return

        each(recipients(intent.data), failed = ::say) { address ->
            SmsSender.send(this, address, body, keep = true).report(
                // An open chat shows it at once, also one that is there to be
                // tried again.
                show = SmsBridge::deliverSent,
                sent = {},
                notSent = { why ->
                    SmsProvider.threadFor(this, address)?.let {
                        SmsNotifications.showNotSent(this, it, address, why)
                    }
                },
            )
        }
    }

    /// The numbers behind `sms:`, `smsto:`, `mms:` or `mmsto:`.
    ///
    /// The dialer may pass several, separated by `;` or `,`, and writes them
    /// into the URI's opaque part — `sms:+441234567890`, not `sms://…` — so
    /// `Uri.host` is null here and `schemeSpecificPart` is the only field that
    /// holds anything. An empty list is a normal outcome for a malformed intent
    /// and sends nothing rather than throwing.
    private fun recipients(data: Uri?): List<String> {
        val raw = data?.schemeSpecificPart ?: return emptyList()
        return raw.split(';', ',')
            .map { Uri.decode(it).trim() }
            .filter { it.isNotEmpty() }
    }

    companion object {
        private const val TAG = "WeftSms"

        /// The order that is right for both ways of being started: the
        /// [promise] before anything is looked at, and the [end] whatever
        /// happened.
        ///
        /// Android 12 and later may refuse the promise. It then was not asked
        /// for, and the [work] is done all the same. Nor does an exception from
        /// [work] go any further: it would be a crash on the call screen, in
        /// another app's task.
        fun serve(
            promise: () -> Unit,
            work: () -> Unit,
            end: () -> Unit,
            failed: (step: String, why: Exception) -> Unit,
        ) {
            for ((step, act) in listOf("startForeground" to promise, "sending" to work, "ending" to end)) {
                try {
                    act()
                } catch (e: Exception) {
                    failed(step, e)
                }
            }
        }

        /// Runs [send] for every one of [recipients], also after one it failed
        /// for.
        fun <T> each(
            recipients: List<T>,
            failed: (step: String, why: Exception) -> Unit,
            send: (T) -> Unit,
        ) {
            for (one in recipients) {
                try {
                    send(one)
                } catch (e: Exception) {
                    failed("sending", e)
                }
            }
        }
    }
}
