package com.bostrot.weft.sms

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Telephony
import android.telephony.SmsManager
import android.telephony.SubscriptionManager
import android.util.Log

/// Hands a message to the radio, and records what came back.
///
/// Sending is three separate events, not one call, and conflating them is how
/// an SMS app comes to show a tick for a message that never left the building:
///
/// 1. the row is written to the provider's **outbox**, which is what the
///    timeline draws as "sending";
/// 2. the *sent* broadcast says the radio accepted it — the row moves to the
///    sent box, or to failed with the reason;
/// 3. the *delivery report*, if the carrier sends one at all, says the handset
///    at the other end received it — the row's `status` column changes and only
///    then has anything been delivered.
///
/// [SmsStatusReceiver] handles 2 and 3. Both are broadcasts because
/// `sendTextMessage` returns `void`: there is no result to await, and a send
/// started from [HeadlessSmsSendService] routinely outlives the process that
/// started it.
object SmsSender {
    private const val TAG = "WeftSms"

    /// Why a text was not even handed to Android. The strings are what Dart gets.
    enum class Refusal(val code: String) {
        /// No telephony on this device.
        NO_TELEPHONY("no_telephony"),

        /// The phone would not store it. It is not sent then: what the user is
        /// told about a text, and when it is sent again, hangs on that row.
        NOT_STORED("not_stored"),

        /// Android 8.0 without the permission it wants for every text; see
        /// [SmsRole.needsPhoneState]. Only the app can ask for it.
        NEEDS_PHONE_STATE("phone_state"),

        /// The text to send again is no failed one any more.
        NOT_FAILED("not_failed"),
    }

    /// What became of a text: its row in the store, and the reason if Android
    /// was not even given it. With such a reason there is only a row when the
    /// text was to be kept; see [send].
    class Outcome(val row: Map<String, Any?>?, val refusal: Refusal? = null) {
        /// Handed to Android. Whether it arrives is later news, on a broadcast.
        val isOnItsWay: Boolean
            get() = refusal == null && row != null &&
                row["type"] != Telephony.Sms.MESSAGE_TYPE_FAILED

        /// Says what became of a reply: [show] its row, if there is one, and
        /// either that it is [sent] or that it is [notSent] and why. Never
        /// neither: nobody is looking at the chat.
        fun report(
            show: (Map<String, Any?>) -> Unit,
            sent: () -> Unit,
            notSent: (Refusal?) -> Unit,
        ) {
            row?.let(show)
            if (isOnItsWay) sent() else notSent(refusal)
        }
    }

    /// Sends [body] to [address]. Without a [Refusal] there is a row for it,
    /// marked as failed if Android refused the text at once.
    ///
    /// It goes out through [subscriptionId], or else the SIM card the last text
    /// from [address] came in on; see [replyCard].
    ///
    /// Multipart always, never `sendTextMessage`. A body over one segment sent
    /// as a single message is silently truncated by some stacks and rejected by
    /// others, and `divideMessage` splits on the same septet boundaries
    /// `segmentMessage` counts in `weft_sms` — so what the composer warned
    /// about and what the radio does are the same split.
    ///
    /// [keep] is for a reply from a notification or the call screen, which has
    /// no text field its words could go back to: refused, it is stored as
    /// failed, and the chat offers to try it again.
    fun send(
        context: Context,
        address: String,
        body: String,
        subscriptionId: Int? = null,
        timestampMs: Long = System.currentTimeMillis(),
        keep: Boolean = false,
    ): Outcome {
        var gone: Int? = null
        val card = replyCard(
            asked = subscriptionId,
            received = { SmsProvider.lastReceivedOn(context, address) },
            isInPhone = { isInPhone(slotOf(it)) },
            onGone = { gone = it },
        )
        val manager = smsManager(context, card)
        return deliver(
            refusal = refusal(SmsRole.needsPhoneState(context), hasTelephony = manager != null),
            keep = keep,
            store = { type -> SmsProvider.writeOwn(context, address, body, timestampMs, type, card) },
            handOver = { row ->
                val parts = manager!!.divideMessage(body)
                manager.sendMultipartTextMessage(
                    address,
                    null,
                    parts,
                    // One PendingIntent per part.
                    reports(context, SmsStatusReceiver.ACTION_SENT, row, timestampMs, parts.size),
                    reports(context, SmsStatusReceiver.ACTION_DELIVERED, row, timestampMs, parts.size),
                )
            },
            accepted = { gone?.let { SmsOtherCard.say(context, address, it) } },
            fail = { row, why ->
                Log.w(TAG, "a send failed: ${why.javaClass.simpleName}")
                SmsProvider.updateType(context, row, Telephony.Sms.MESSAGE_TYPE_FAILED)
            },
            read = { row, failed ->
                SmsProvider.messageAt(context, row)
                    ?: unread(context, row, address, body, timestampMs, card, failed)
            },
        )
    }

    /// Sends the failed text with the number [id] again, by the same rules as a
    /// new one: its SIM card may be back, or gone.
    fun resend(context: Context, id: Long): Outcome {
        val failed = SmsProvider.failedMessage(context, id)
        return replace(
            address = failed?.get("address") as? String,
            body = failed?.get("body") as? String,
            send = { address, body, card -> send(context, address, body, card) },
            drop = { SmsProvider.delete(context, id) },
        )
    }

    /// Whether [row] is a text of the user's that did not go out.
    fun hasFailed(row: Map<String, Any?>): Boolean = when (row["type"]) {
        Telephony.Sms.MESSAGE_TYPE_FAILED -> true
        // As another SMS app may have left it.
        Telephony.Sms.MESSAGE_TYPE_SENT -> row["status"] == Telephony.Sms.STATUS_FAILED
        else -> false
    }

    /// Lets a new text take the place of a failed one. The old row goes only
    /// when there is a new one, failed or not, so the words are never lost and
    /// not left twice. A new row rather than the old one again: reports about
    /// the first attempt may still come, and are about that.
    fun replace(
        address: String?,
        body: String?,
        send: (address: String, body: String, card: Int?) -> Outcome,
        drop: () -> Unit,
    ): Outcome {
        if (address.isNullOrEmpty() || body == null) return Outcome(null, Refusal.NOT_FAILED)
        // No card named: the one of the first try may be gone, or back.
        return send(address, body, null).also { if (it.row != null) drop() }
    }

    /// Why a text cannot be handed to Android at all, or null.
    fun refusal(needsPhoneState: Boolean, hasTelephony: Boolean): Refusal? = when {
        needsPhoneState -> Refusal.NEEDS_PHONE_STATE
        !hasTelephony -> Refusal.NO_TELEPHONY
        else -> null
    }

    /// The order a text is sent in: stored first, and without a row not at all.
    /// Sent without one it could only be reported as not sent, and be sent
    /// again by hand.
    ///
    /// With a [refusal] it is not sent, and only stored when it is to be kept:
    /// as failed from the start, so that Sennit being ended leaves nothing that
    /// claims to be on its way.
    fun <T : Any> deliver(
        refusal: Refusal?,
        keep: Boolean,
        store: (type: Int) -> T?,
        handOver: (T) -> Unit,
        accepted: () -> Unit,
        fail: (T, Exception) -> Unit,
        read: (row: T, failed: Boolean) -> Map<String, Any?>,
    ): Outcome {
        if (refusal != null) {
            val kept = if (keep) store(Telephony.Sms.MESSAGE_TYPE_FAILED) else null
            return Outcome(kept?.let { read(it, true) }, refusal)
        }
        val row = store(Telephony.Sms.MESSAGE_TYPE_OUTBOX) ?: return Outcome(null, Refusal.NOT_STORED)
        val failed = try {
            handOver(row)
            false
        } catch (e: Exception) {
            // The send itself threw — an unroutable address, or the role
            // revoked between the write and the call. The row exists and must
            // not be left claiming to be on its way.
            fail(row, e)
            true
        }
        // What is true of a text that goes out, and is remembered as said, is
        // not said about one that does not.
        if (!failed) accepted()
        return Outcome(read(row, failed))
    }

    /// The row as it was written, for the case that the store takes a text and
    /// does not give it back: no reason to say that it was not sent.
    private fun unread(
        context: Context,
        row: Uri,
        address: String,
        body: String,
        timestampMs: Long,
        card: Int?,
        failed: Boolean,
    ): Map<String, Any?> = mapOf(
        "id" to (row.lastPathSegment ?: ""),
        "threadId" to (SmsProvider.threadFor(context, address) ?: ""),
        "address" to address,
        "body" to body,
        "timestamp" to timestampMs,
        "type" to if (failed) Telephony.Sms.MESSAGE_TYPE_FAILED else Telephony.Sms.MESSAGE_TYPE_OUTBOX,
        "status" to Telephony.Sms.STATUS_NONE,
        "read" to true,
        "subscriptionId" to card,
    )

    /// The SIM card a message goes out through, or null for the phone's own
    /// choice: the one the caller [asked] for, else the one the conversation
    /// came in on. A card that is no longer in the phone cannot send; when
    /// that leaves the choice to the phone, [onGone] hears which one it was.
    fun replyCard(
        asked: Int?,
        received: () -> Int?,
        isInPhone: (Int) -> Boolean,
        onGone: (Int) -> Unit = {},
    ): Int? {
        val wanted = sequence {
            yield(asked)
            yield(received())
        }.filterNotNull().filter { it >= 0 }
        var gone: Int? = null
        for (card in wanted) {
            if (isInPhone(card)) return card
            gone = card
        }
        gone?.let(onGone)
        return null
    }

    /// A card without a slot is not in the phone. Where the phone does not say
    /// (null), the card is tried. What becomes of the text if that card is gone
    /// is then up to Android: 8.0 refuses it, 8.1 and 9 may take another card
    /// without a word.
    fun isInPhone(slot: Int?): Boolean = slot == null || slot >= 0

    /// The slot a card is in, negative for none, null for no answer. Needs no
    /// permission.
    ///
    /// Public since Android 10 and there under these names before. The state
    /// of the card is no way around it: until then the phone answers for its
    /// first slot when asked about a card that is gone.
    private fun slotOf(subscriptionId: Int): Int? = try {
        when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q ->
                SubscriptionManager.getSlotIndex(subscriptionId)
            else -> {
                val name =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) "getSlotIndex"
                    else "getSlotId"
                SubscriptionManager::class.java
                    .getMethod(name, Int::class.javaPrimitiveType)
                    .invoke(null, subscriptionId) as? Int
            }
        }
    } catch (e: Exception) {
        null
    }

    /// The `SmsManager` for [subscriptionId], or the default subscription.
    ///
    /// Dual-SIM is the normal case on a lot of the world's phones, and a reply
    /// that goes out on the other SIM arrives from a number the recipient does
    /// not recognise — and is billed to the wrong account.
    private fun smsManager(context: Context, subscriptionId: Int?): SmsManager? = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val base = context.getSystemService(SmsManager::class.java)
            if (subscriptionId == null) base else base?.createForSubscriptionId(subscriptionId)
        } else {
            // `createForSubscriptionId` came with Android 12. Called before
            // that it is an Error, which no `catch (e: Exception)` holds.
            @Suppress("DEPRECATION")
            if (subscriptionId == null) {
                SmsManager.getDefault()
            } else {
                SmsManager.getSmsManagerForSubscriptionId(subscriptionId)
            }
        }
    } catch (e: Exception) {
        null
    }

    private fun reports(
        context: Context,
        action: String,
        row: Uri,
        timestampMs: Long,
        parts: Int,
    ): ArrayList<PendingIntent> = ArrayList(
        SmsReport.each(ContentUris.parseId(row), timestampMs, parts).map { report ->
            PendingIntent.getBroadcast(
                context,
                0,
                Intent(context, SmsStatusReceiver::class.java)
                    .setAction(action)
                    .setData(Uri.fromParts(SmsReport.SCHEME, report.encode(), null)),
                // MUTABLE: the system fills in the result code and, for a delivery
                // report, the PDU. An immutable one arrives with neither, which
                // looks exactly like a message that was never acknowledged.
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
            )
        },
    )
}

/// Send outcomes and delivery reports, landing as broadcasts.
///
/// Registered in the manifest rather than at runtime because the process that
/// called `send` is frequently gone by the time the carrier answers — a
/// respond-via-message from the call screen starts a service, sends, and stops
/// itself in under a second, while a delivery report can take minutes.
class SmsStatusReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val report = SmsReport.decode(intent.data?.schemeSpecificPart) ?: return
        val app = context.applicationContext
        val sent = resultCode == Activity.RESULT_OK
        SmsWork.run(this) { update(app, intent, report, sent) }
    }

    private fun update(context: Context, intent: Intent, report: SmsReport, sent: Boolean) {
        val uri = SmsProvider.messageUri(report.rowId)
        val before = SmsProvider.messageAt(context, uri)
        val step = intent.action ?: return
        val failed = when (step) {
            ACTION_SENT -> !sent
            // A report arrives whether it says delivered or not, and the
            // distinction is in the PDU's status byte. Anything that fails
            // to parse is treated as delivered rather than failed: the
            // report only exists because the network acknowledged the
            // message, and inventing a failure from an unreadable PDU is
            // worse than the missing detail.
            ACTION_DELIVERED -> deliveryFailed(intent)
            else -> return
        }
        val verdict = SmsParts.verdict(SmsParts.notes(context), step, report, before, failed) ?: return
        if (step == ACTION_SENT) {
            SmsProvider.updateType(context, uri, verdict.type)
        } else {
            SmsProvider.updateStatus(context, uri, verdict.status, failed = failed)
        }
        // Said once, however many parts fail.
        val notSent = failed && before?.get("type") != Telephony.Sms.MESSAGE_TYPE_FAILED

        val row = SmsProvider.messageAt(context, uri) ?: return
        SmsBridge.deliverStatus(row)
        if (notSent) {
            // The bubble says so too, but the person may have answered from the
            // notification or put the phone away since.
            SmsNotifications.showNotSent(
                context,
                row["threadId"] as? String ?: return,
                row["address"] as? String ?: "",
            )
        }
    }

    private fun deliveryFailed(intent: Intent): Boolean = try {
        val pdu = intent.getByteArrayExtra("pdu")
        val format = intent.getStringExtra("format")
        val message = if (pdu != null) {
            android.telephony.SmsMessage.createFromPdu(pdu, format)
        } else {
            null
        }
        // 3GPP TS 23.040 §9.2.3.15: 0x00–0x1F is success or pending, 0x40 and
        // above is a permanent or temporary failure.
        message != null && message.status >= 0x40
    } catch (e: Exception) {
        false
    }

    companion object {
        const val ACTION_SENT = "com.bostrot.weft.sms.SENT"
        const val ACTION_DELIVERED = "com.bostrot.weft.sms.DELIVERED"
    }
}
