package com.bostrot.weft.sms

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import android.util.Log

/// `WAP_PUSH_DELIVER` — an MMS is waiting at the carrier.
///
/// The receiver exists for two reasons, and only the first is about MMS at all.
///
/// **Eligibility.** Android will not offer an app the default-SMS role unless
/// it declares this receiver, alongside [SmsReceiver] and
/// [HeadlessSmsSendService] and the four SMS permissions. An app missing any
/// one of them does not appear in the "Default SMS app" picker — with no error,
/// no log line and nothing to debug.
///
/// **What actually arrives.** Not the message: a WAP push carrying an
/// `M-Notification.ind` PDU, which says *that* an MMS is waiting and where to
/// fetch it. No other app on the phone is told, and it is told once, so the
/// notice goes into the message store before anything else ([MmsStore]), as a
/// text does in [SmsReceiver], then into the notification and to Dart.
class MmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.WAP_PUSH_DELIVER_ACTION) return
        if (intent.type != MMS_MIME_TYPE) return
        val raw = RawNotice(
            pdu = intent.getByteArrayExtra("data") ?: ByteArray(0),
            subscriptionId = intent.getIntExtra("subscription", -1).takeIf { it >= 0 },
            receivedAt = System.currentTimeMillis() / 1000,
        )
        val app = context.applicationContext
        SmsWork.run(this) { receive(app, raw) }
    }

    companion object {
        private const val TAG = "WeftSms"
        private const val MMS_MIME_TYPE = "application/vnd.wap.mms-message"

        /// Stores the notice, shows it and tells Dart. On [SmsWork]'s thread.
        fun receive(context: Context, raw: RawNotice) {
            if (!MmsNotice.isNotice(raw.pdu)) return
            if (!take(context, raw)) {
                // The one copy there is. One that names no message is kept as
                // well: a later version may read more of it.
                Log.w(TAG, "an MMS notice could not be stored yet")
                MmsUnstored.keep(context, raw)
                SmsNotifications.showMms(context, MmsNotice.parse(raw.pdu, raw.receivedAt)?.sender)
            }
            retry(context)
        }

        /// Stores what could not be stored before.
        fun retry(context: Context) = MmsUnstored.retry(context) { take(context, it) }

        /// Whether [raw] is in the message store now. Never throws: whatever
        /// is wrong with it must not cost it, or the ones after it.
        private fun take(context: Context, raw: RawNotice): Boolean = try {
            val notice = MmsNotice.parse(raw.pdu, raw.receivedAt)
            notice != null && store(context, raw, notice)
        } catch (e: RuntimeException) {
            Log.w(TAG, "an MMS notice was not stored: ${e.javaClass.simpleName}")
            false
        }

        private fun store(context: Context, raw: RawNotice, notice: MmsNotice): Boolean {
            val id = MmsStore.writeNotice(context, notice, raw.subscriptionId, raw.receivedAt)
                ?: return false
            MmsStore.row(context, id)?.let { SmsReceiver.announce(context, it) }
            return true
        }
    }
}
