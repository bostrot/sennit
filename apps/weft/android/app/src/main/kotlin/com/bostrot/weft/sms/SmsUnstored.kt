package com.bostrot.weft.sms

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject

/// Where received texts are kept until the system provider has them; see
/// [SmsIntake].
///
/// Usually for a moment only. Longer when Sennit was ended in that moment, or
/// when the provider would not take one: a full disk, a provider that is just
/// restarting, a role changing hands. It goes in at the next chance, which is
/// the next text or the next time Sennit reads threads.
object SmsUnstored {
    private const val PREFS = "weft_sms_unstored"
    private const val KEY = "messages"

    fun encode(messages: List<WaitingSms>): String = JSONArray().apply {
        for ((message, before) in messages) {
            put(
                JSONObject()
                    .put("address", message.address)
                    .put("body", message.body)
                    .put("sentAt", message.sentAtMs)
                    .put("subscription", message.subscriptionId ?: -1)
                    .put("before", before ?: -1),
            )
        }
    }.toString()

    fun decode(json: String?): List<WaitingSms> {
        val list = try {
            JSONArray(json ?: return emptyList())
        } catch (e: Exception) {
            return emptyList()
        }
        return (0 until list.length()).mapNotNull { list.optJSONObject(it) }.map {
            WaitingSms(
                IncomingSms(
                    address = it.optString("address"),
                    body = it.optString("body"),
                    sentAtMs = it.optLong("sentAt"),
                    subscriptionId = it.optInt("subscription", -1).takeIf { id -> id >= 0 },
                ),
                before = it.optInt("before", -1).takeIf { count -> count >= 0 },
            )
        }
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun load(context: Context) = decode(prefs(context).getString(KEY, null))

    /// Whether it is on disk; in memory it is either way.
    ///
    /// `commit`: the process may be gone as soon as the broadcast is over.
    fun save(context: Context, messages: List<WaitingSms>): Boolean {
        val edit = prefs(context).edit()
        if (messages.isEmpty()) edit.remove(KEY) else edit.putString(KEY, encode(messages))
        return edit.commit().also { if (!it) Log.w("WeftSms", "a received text could not be written down") }
    }
}
