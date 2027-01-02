package com.bostrot.weft.sms

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/// An MMS notice as it came, before anything has been made of it.
class RawNotice(val pdu: ByteArray, val subscriptionId: Int?, val receivedAt: Long) {
    override fun equals(other: Any?) =
        other is RawNotice && subscriptionId == other.subscriptionId && pdu.contentEquals(other.pdu)

    override fun hashCode() = pdu.contentHashCode()
}

/// MMS notices that are not in the message store, as [SmsUnstored] keeps texts:
/// the store would not take them, or Sennit finds no address in them. The
/// notice is the only copy of the address the message waits at.
object MmsUnstored {
    private const val PREFS = "weft_mms_unstored"
    private const val KEY = "notices"

    @Synchronized
    fun keep(context: Context, notice: RawNotice) {
        val list = load(context)
        if (notice !in list) save(context, limited(list + notice))
    }

    /// Hands every kept notice to [store], which answers whether it is in.
    @Synchronized
    fun retry(context: Context, store: (RawNotice) -> Boolean) {
        val list = load(context)
        if (list.isEmpty()) return
        val left = list.filterNot(store)
        if (left.size != list.size) save(context, left)
    }

    /// Anybody can send notices that name no message, so only the newest of
    /// those stay. One that does name a message always stays.
    fun limited(notices: List<RawNotice>): List<RawNotice> {
        val unread = notices.filter { MmsNotice.parse(it.pdu, it.receivedAt) == null }
        return notices - unread.dropLast(MAX_UNREAD).toSet()
    }

    private const val MAX_UNREAD = 20

    fun encode(notices: List<RawNotice>): String = JSONArray().apply {
        for (notice in notices) {
            put(
                JSONObject()
                    .put("pdu", notice.pdu.joinToString("") { "%02x".format(it) })
                    .put("subscription", notice.subscriptionId ?: -1)
                    .put("receivedAt", notice.receivedAt),
            )
        }
    }.toString()

    fun decode(json: String?): List<RawNotice> {
        val list = try {
            JSONArray(json ?: return emptyList())
        } catch (e: Exception) {
            return emptyList()
        }
        return (0 until list.length()).mapNotNull { list.optJSONObject(it) }.mapNotNull {
            RawNotice(
                pdu = try {
                    it.optString("pdu").chunked(2) { octet -> octet.toString().toInt(16).toByte() }
                        .toByteArray()
                } catch (e: NumberFormatException) {
                    return@mapNotNull null
                },
                subscriptionId = it.optInt("subscription", -1).takeIf { id -> id >= 0 },
                receivedAt = it.optLong("receivedAt"),
            )
        }
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun load(context: Context) = decode(prefs(context).getString(KEY, null))

    // `commit`: the process may be gone as soon as the broadcast is over.
    private fun save(context: Context, notices: List<RawNotice>) {
        val edit = prefs(context).edit()
        if (notices.isEmpty()) edit.remove(KEY) else edit.putString(KEY, encode(notices))
        edit.commit()
    }
}
