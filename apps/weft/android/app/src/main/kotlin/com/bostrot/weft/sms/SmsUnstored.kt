package com.bostrot.weft.sms

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/// Received texts the system provider would not take.
///
/// Rare: a full disk, a provider that is just restarting, a role changing
/// hands. But the phone hands a text over once, so the alternative is losing
/// it. Kept in the app's private storage and written to the provider at the
/// next chance, which is the next text or the next time Sennit reads threads.
object SmsUnstored {
    private const val PREFS = "weft_sms_unstored"
    private const val KEY = "messages"

    @Synchronized
    fun keep(context: Context, message: IncomingSms) {
        save(context, load(context) + message)
    }

    /// How many texts like [message] are waiting; two may say the same.
    @Synchronized
    fun copies(context: Context, message: IncomingSms): Int =
        load(context).count { it == message }

    /// Writes what is waiting, and tells Dart about what went in.
    @Synchronized
    fun retry(context: Context) {
        var left = load(context)
        for (message in left) {
            val row = SmsProvider.writeInbox(context, message) ?: continue
            // One by one: cut off half way, at most this one goes in again.
            left = left - message
            save(context, left)
            SmsNotifications.clearUnstored(context, message)
            SmsReceiver.announce(context, row)
        }
    }

    fun encode(messages: List<IncomingSms>): String = JSONArray().apply {
        for (message in messages) {
            put(
                JSONObject()
                    .put("address", message.address)
                    .put("body", message.body)
                    .put("sentAt", message.sentAtMs)
                    .put("subscription", message.subscriptionId ?: -1),
            )
        }
    }.toString()

    fun decode(json: String?): List<IncomingSms> {
        val list = try {
            JSONArray(json ?: return emptyList())
        } catch (e: Exception) {
            return emptyList()
        }
        return (0 until list.length()).mapNotNull { list.optJSONObject(it) }.map {
            IncomingSms(
                address = it.optString("address"),
                body = it.optString("body"),
                sentAtMs = it.optLong("sentAt"),
                subscriptionId = it.optInt("subscription", -1).takeIf { id -> id >= 0 },
            )
        }
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun load(context: Context) = decode(prefs(context).getString(KEY, null))

    // `commit`: the process may be gone as soon as the broadcast is over.
    private fun save(context: Context, messages: List<IncomingSms>) {
        val edit = prefs(context).edit()
        if (messages.isEmpty()) edit.remove(KEY) else edit.putString(KEY, encode(messages))
        edit.commit()
    }
}
