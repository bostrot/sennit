package com.bostrot.weft.sms

import java.util.TimeZone
import org.json.JSONArray
import org.json.JSONObject

/// What the user's notification settings say about SMS, in a form a broadcast
/// receiver can apply with no Flutter engine and no database key.
///
/// Dart writes it whenever a setting or a chat changes (`SmsNotificationRules`
/// in `sms_notification_rules.dart`); the policy itself stays there. The rules
/// are the ones `evaluateNotification` applies in the app and `PushQuiet.swift`
/// applies on iPhone, and the tests run them over the same cases.
///
/// Nothing written yet, or something unreadable, means "notify": a text that
/// is announced against a setting is a nuisance, one that is not announced at
/// all is lost to the person waiting for it.
class SmsNotificationRules private constructor(private val root: JSONObject) {
    enum class Delivery { ALERT, SILENT, NOTHING }

    /// Whether the text itself may be shown.
    val showPreviews: Boolean get() = root.optBoolean("showPreviews", true)

    /// Whether the user lets Sennit use names from the address book.
    val contactNames: Boolean get() = root.optBoolean("contactNames", false)

    private fun thread(threadId: String): JSONObject? =
        root.optJSONObject("threads")?.optJSONObject(threadId)

    /// The chat [threadId] is a part of: another id when it is merged with a
    /// chat on another network.
    fun chatId(threadId: String): String =
        thread(threadId)?.optString("chat")?.takeIf { it.isNotEmpty() }
            ?: "sms:thread:$threadId"

    /// What Sennit calls the chat, or null for one it has not listed yet.
    fun title(threadId: String): String? =
        thread(threadId)?.optString("title")?.takeIf { it.isNotEmpty() }

    fun isGroup(threadId: String): Boolean = thread(threadId)?.optBoolean("group") ?: false

    /// The channel for the sound the user picked, or null for the network's.
    fun sound(threadId: String): Sound? =
        (thread(threadId) ?: root).optJSONObject("sound")?.let {
            Sound(
                channelId = it.optString("channel"),
                name = it.optString("name"),
                description = it.optString("description"),
                uri = it.optString("uri"),
            )
        }

    data class Sound(val channelId: String, val name: String, val description: String, val uri: String)

    fun delivery(
        threadId: String,
        body: String,
        nowMs: Long,
        zone: TimeZone = TimeZone.getDefault(),
    ): Delivery = delivery(threadId, mentions(body), nowMs, zone)

    fun delivery(threadId: String, mentioned: Boolean, nowMs: Long, zone: TimeZone): Delivery {
        if (root.optBoolean("off")) return Delivery.NOTHING
        val thread = thread(threadId)
        // Archived and kept there: not even a mention.
        if (thread?.optBoolean("quiet") == true) return Delivery.NOTHING
        val mute = (thread ?: root).optJSONObject("mute")
        if (mute != null && silences(mute, nowMs, mentioned)) return Delivery.NOTHING

        val quiet = root.optJSONObject("quiet")
        if (quiet != null &&
            thread?.optBoolean("bypassQuiet") != true &&
            !(mentioned && quiet.optBoolean("mentions")) &&
            quietAt(quiet, nowMs, zone)
        ) {
            return if (quiet.optBoolean("silent")) Delivery.SILENT else Delivery.NOTHING
        }
        return if (thread?.optBoolean("silent") == true) Delivery.SILENT else Delivery.ALERT
    }

    /// `DeviceMute.silences`.
    private fun silences(mute: JSONObject, nowMs: Long, mentioned: Boolean): Boolean {
        if (mute.optBoolean("off")) return true
        if (!(mentioned && mute.optBoolean("mentions", true))) {
            if (mute.optBoolean("muted")) return true
            if (nowMs < mute.optLong("until", 0L)) return true
            val hours = mute.optJSONArray("hours")
            if (hours != null && hours.length() > 0 && hours.objects().none { hoursAt(it, nowMs) }) {
                return true
            }
        }
        return mute.optBoolean("mentionsOnly") && !mentioned
    }

    /// `LabelSchedule.isActiveAt`: days are 1 for Monday to 7 for Sunday.
    private fun hoursAt(hours: JSONObject, nowMs: Long): Boolean {
        val minutes = Math.floorDiv(nowMs, 60_000L) + hours.optInt("offset")
        val minute = Math.floorMod(minutes, DAY.toLong()).toInt()
        // 1 January 1970 was a Thursday.
        val today = Math.floorMod(Math.floorDiv(minutes, DAY.toLong()) + 3, 7L).toInt() + 1
        val yesterday = if (today == 1) 7 else today - 1
        val list = hours.optJSONArray("days") ?: JSONArray()
        val days = (0 until list.length()).map { list.optInt(it) }.toSet()
        val start = Math.floorMod(hours.optInt("start"), DAY)
        val end = Math.floorMod(hours.optInt("end"), DAY)
        return when {
            start == end -> today in days
            start < end -> today in days && minute in start until end
            else -> (today in days && minute >= start) || (yesterday in days && minute < end)
        }
    }

    /// `QuietHours.isActiveAt`, on the phone's clock as it is now.
    private fun quietAt(quiet: JSONObject, nowMs: Long, zone: TimeZone): Boolean {
        val start = Math.floorMod(quiet.optInt("start"), DAY)
        val end = Math.floorMod(quiet.optInt("end"), DAY)
        val local = Math.floorDiv(nowMs + zone.getOffset(nowMs), 60_000L)
        val minute = Math.floorMod(local, DAY.toLong()).toInt()
        return when {
            start == end -> false
            start < end -> minute in start until end
            else -> minute >= start || minute < end
        }
    }

    /// Whether [body] names the user; `mentionsUser` in `weft_notify`.
    private fun mentions(body: String): Boolean {
        val names = root.optJSONArray("names") ?: return false
        val text = body.lowercase()
        return (0 until names.length()).any { containsWord(text, names.optString(it).trim().lowercase()) }
    }

    private fun containsWord(text: String, word: String): Boolean {
        if (word.length < 2) return false
        var at = text.indexOf(word)
        while (at >= 0) {
            val end = at + word.length
            if (!isWord(text.getOrNull(at - 1)) && !isWord(text.getOrNull(end))) return true
            at = text.indexOf(word, at + 1)
        }
        return false
    }

    private fun isWord(char: Char?): Boolean =
        char != null && (char in '0'..'9' || char in 'a'..'z' || char == '_' || char.code > 0x7F)

    companion object {
        private const val DAY = 24 * 60

        fun parse(json: String?): SmsNotificationRules = SmsNotificationRules(
            try {
                if (json == null) JSONObject() else JSONObject(json)
            } catch (e: Exception) {
                JSONObject()
            },
        )

        private fun JSONArray.objects(): List<JSONObject> =
            (0 until length()).mapNotNull { optJSONObject(it) }
    }
}
