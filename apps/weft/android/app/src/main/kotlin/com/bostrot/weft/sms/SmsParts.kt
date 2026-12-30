package com.bostrot.weft.sms

import android.content.Context
import android.provider.Telephony

/// Whether a long text is through as a whole.
///
/// It goes out in parts, and each reports for itself, in any order and for a
/// process that may have been started for that one report. So the parts that
/// went well are noted until all of them are there. One that fails decides for
/// all, and then "all" never comes.
object SmsParts {
    interface Notes {
        operator fun get(key: String): Set<Int>
        operator fun set(key: String, parts: Set<Int>)
        fun remove(key: String)
    }

    /// What the reports so far say about a text, and where it goes for it.
    enum class Verdict(val type: Int, val status: Int) {
        THROUGH(Telephony.Sms.MESSAGE_TYPE_SENT, Telephony.Sms.STATUS_COMPLETE),
        FAILED(Telephony.Sms.MESSAGE_TYPE_FAILED, Telephony.Sms.STATUS_FAILED),
    }

    /// What [report] decides about [row], the text that has its number now. Null
    /// when that is nothing: deleted since, another text in its place, or not
    /// every part is through yet. [failed] is what the report says of its part;
    /// one missing is a text nobody can read, so it decides at once.
    fun verdict(
        notes: Notes,
        step: String,
        report: SmsReport,
        row: Map<String, Any?>?,
        failed: Boolean,
    ): Verdict? = when {
        row == null || !report.isAbout(row) -> null
        failed -> Verdict.FAILED
        isWhole(notes, step, report) -> Verdict.THROUGH
        else -> null
    }

    /// Notes that the part [report] is about went through [step], and answers
    /// whether it was the last one missing.
    fun isWhole(notes: Notes, step: String, report: SmsReport): Boolean {
        if (report.parts <= 1) return true
        val key = "$step/${report.rowId}/${report.writtenAtMs}"
        val through = notes[key] + report.part
        if (through.size < report.parts) {
            notes[key] = through
            return false
        }
        notes.remove(key)
        return true
    }

    /// Of [keys], those of texts so old that no report comes any more: what is
    /// left when a part failed or the network never answered.
    fun outdated(keys: Set<String>, nowMs: Long): List<String> = keys.filter {
        nowMs - (it.substringAfterLast('/').toLongOrNull() ?: 0) > KEEP_MS
    }

    private const val KEEP_MS = 7 * 24 * 60 * 60 * 1000L

    fun notes(context: Context): Notes {
        val prefs = context.getSharedPreferences("weft_sms_parts", Context.MODE_PRIVATE)
        return object : Notes {
            override fun get(key: String) =
                prefs.getStringSet(key, null)?.mapNotNull { it.toIntOrNull() }?.toSet() ?: emptySet()

            // `commit`: the process may be gone as soon as the broadcast is over.
            override fun set(key: String, parts: Set<Int>) {
                val edit = prefs.edit().putStringSet(key, parts.map { it.toString() }.toSet())
                outdated(prefs.all.keys, System.currentTimeMillis()).forEach(edit::remove)
                edit.commit()
            }

            override fun remove(key: String) {
                prefs.edit().remove(key).commit()
            }
        }
    }
}
