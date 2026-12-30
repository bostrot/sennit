package com.bostrot.weft.sms

/// Which text, and which part of it, a sent or delivered report is about.
///
/// It travels in the data of the report's intent: extras do not tell two
/// PendingIntents apart, so with the row in the extras a late report carried
/// whichever row was written there last.
data class SmsReport(
    val rowId: Long,
    /// When the text was written. The store gives a deleted row's number to the
    /// next text, and a report can outlive the row it is about.
    val writtenAtMs: Long,
    val part: Int,
    val parts: Int,
) {
    fun encode(): String = "$rowId/$writtenAtMs/$part/$parts"

    fun isAbout(row: Map<String, Any?>): Boolean =
        row["id"] == rowId.toString() && row["timestamp"] == writtenAtMs

    companion object {
        const val SCHEME = "sms-report"

        /// One for each part of a text, in their order.
        fun each(rowId: Long, writtenAtMs: Long, parts: Int): List<SmsReport> =
            (0 until parts).map { SmsReport(rowId, writtenAtMs, it, parts) }

        fun decode(data: String?): SmsReport? {
            val numbers = data?.split('/')?.map { it.toLongOrNull() ?: return null }
            if (numbers?.size != 4) return null
            return SmsReport(numbers[0], numbers[1], numbers[2].toInt(), numbers[3].toInt())
        }
    }
}
