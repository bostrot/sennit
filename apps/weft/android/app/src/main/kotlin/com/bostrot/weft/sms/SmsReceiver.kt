package com.bostrot.weft.sms

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import android.util.Log

/// One received text, its parts joined.
data class IncomingSms(
    val address: String,
    val body: String,
    /// The network's stamp, not this phone's clock: a message the carrier held
    /// while the phone was off is ordered by when it was sent, which is the
    /// order the conversation happened in.
    val sentAtMs: Long,
    val subscriptionId: Int?,
)

/// `SMS_DELIVER` — a received text, delivered to the default app and no one
/// else.
///
/// Three obligations, in this order, and the order is the point:
///
/// 1. **Write it to the system provider.** No other app on the device will.
///    `SMS_DELIVER` is not `SMS_RECEIVED` — the read-only broadcast every app
///    gets — and nothing in the platform stores the message on the default
///    app's behalf. Skipping this write does not lose the message from *Weft*;
///    it loses it from the phone.
/// 2. **Show the notification.** Here, in Kotlin: the process was often
///    started for this broadcast alone, with no Flutter engine and no database
///    key, and a text must not wait for either. See [SmsNotifications].
/// 3. **Tell Dart**, so the thread updates while the app is open. Best-effort:
///    Flutter may not be running, and Dart reads the provider when it starts.
///
/// All of it off the main thread, one message after the other, and inside the
/// broadcast ([goAsync]) so the process is not frozen or killed half way.
///
/// A multipart message arrives here as several PDUs in one intent, already
/// reassembled by the platform in the sense that they all turn up together —
/// but not concatenated. Joining them is this receiver's job, and a receiver
/// that reads only `messages[0]` shows the first 153 characters of a long text
/// and drops the rest.
class SmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_DELIVER_ACTION) return
        val app = context.applicationContext
        SmsWork.run(this) { read(intent)?.let { receive(app, it) } }
    }

    private fun read(intent: Intent): IncomingSms? {
        val parts = try {
            Telephony.Sms.Intents.getMessagesFromIntent(intent)
        } catch (e: Exception) {
            Log.w(TAG, "unreadable SMS_DELIVER payload: ${e.javaClass.simpleName}")
            null
        }
        val first = parts?.firstOrNull() ?: return null
        return IncomingSms(
            address = first.displayOriginatingAddress ?: first.originatingAddress ?: return null,
            body = parts.joinToString("") { it.displayMessageBody ?: it.messageBody ?: "" },
            sentAtMs = first.timestampMillis.takeIf { it > 0 } ?: System.currentTimeMillis(),
            subscriptionId = intent.getIntExtra("subscription", -1).takeIf { it >= 0 },
        )
    }

    companion object {
        private const val TAG = "WeftSms"

        /// Stores [message], shows it and tells Dart. On [SmsWork]'s thread.
        fun receive(context: Context, message: IncomingSms) {
            SmsUnstored.retry(context)
            SmsArrivals.take(
                SmsArrivals.notes(context),
                message,
                copies = {
                    SmsProvider.inboxCopies(context, message) + SmsUnstored.copies(context, message)
                },
            ) { repeated -> store(context, message, repeated) }
        }

        private fun store(context: Context, message: IncomingSms, repeated: Boolean) {
            val row = SmsProvider.writeInbox(context, message, repeated)
            if (row == null) {
                // The one copy there is. Kept until the provider takes it, and
                // shown now: it may be a while.
                Log.w(TAG, "received a message that could not be stored yet")
                if (!repeated) SmsUnstored.keep(context, message)
                SmsNotifications.showUnstored(context, message)
                return
            }
            announce(context, row)
        }

        fun announce(context: Context, row: Map<String, Any?>) {
            val threadId = row["threadId"] as? String ?: return
            SmsNotifications.showThread(context, threadId)
            SmsBridge.deliverReceived(row + ("unreadCount" to SmsProvider.unreadIn(context, threadId)))
        }
    }
}
