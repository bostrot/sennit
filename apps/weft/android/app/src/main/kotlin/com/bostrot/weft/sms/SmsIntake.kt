package com.bostrot.weft.sms

import android.provider.Telephony

/// A received text on its way into the system provider.
data class WaitingSms(
    val text: IncomingSms,
    /// How many texts just like it there were before it, in the provider and
    /// waiting. More in the provider now means that this one went in. Null when
    /// nobody counted: kept by an older version.
    val before: Int?,
)

/// Where the provider has [text], as a selection and its values: sender, words,
/// time and SIM card. The card too, because the same alert may come in on both,
/// and one must not count as the other.
///
/// Not the card of a text that names none: Android 14 and later store such a
/// text under the phone's own choice, and it would not be found again.
fun inboxSearch(text: IncomingSms): Pair<String, List<String>> {
    val search = listOfNotNull(
        Telephony.Sms.ADDRESS to text.address,
        Telephony.Sms.DATE_SENT to text.sentAtMs.toString(),
        Telephony.Sms.BODY to text.body,
        text.subscriptionId?.let { Telephony.Sms.SUBSCRIPTION_ID to it.toString() },
    )
    return search.joinToString(" AND ") { "${it.first} = ?" } to search.map { it.second }
}

/// Takes received texts in, so that Sennit being ended at any point neither
/// loses one nor stores it twice.
///
/// The phone hands a text over once. So it is written down in the app's own
/// storage before anything else is done with it, then put into the provider,
/// then crossed off. Cut off in between, [retry] goes on with it: the count
/// says whether it is in the provider already. Whether a text is a repeat of
/// one that was cut off is for [SmsArrivals] to say.
///
/// On one thread only, [SmsWork]'s.
class SmsIntake<Row : Any>(private val phone: Phone<Row>) {
    interface Phone<Row : Any> {
        val notes: SmsArrivals.Notes

        fun waiting(): List<WaitingSms>

        /// Whether it is written down. If not, [waiting] knows it all the same,
        /// until the app is ended.
        fun save(waiting: List<WaitingSms>): Boolean

        /// How many texts the provider has for [inboxSearch].
        fun copies(text: IncomingSms): Int

        /// The newest of those.
        fun find(text: IncomingSms): Row?

        /// Puts [text] into the provider; null when it would not take it.
        fun store(text: IncomingSms): Row?

        fun onStored(text: IncomingSms, row: Row)

        fun onNotStored(text: IncomingSms)
    }

    fun receive(text: IncomingSms) {
        SmsArrivals.take(
            phone.notes,
            text,
            copies = { phone.copies(text) + phone.waiting().count { mayCountAs(it.text, text) } },
        ) { repeated, before ->
            val written = repeated || phone.save(phone.waiting() + WaitingSms(text, before))
            // Older ones go in first, but not before this one is written down.
            retry()
            if (repeated) phone.find(text)?.let { phone.onStored(text, it) }
            if (phone.waiting().any { it.text == text }) {
                phone.onNotStored(text)
                // A last try. Without it, what [onNotStored] shows is all there is.
                if (!written) phone.save(phone.waiting())
            }
        }
    }

    /// Whether [one], once stored, may be among the copies of [other]. Without a
    /// card it may be stored under any, and is searched for under any.
    private fun mayCountAs(one: IncomingSms, other: IncomingSms) =
        one == other || (one.subscriptionId == null || other.subscriptionId == null) &&
            one.copy(subscriptionId = null) == other.copy(subscriptionId = null)

    /// Puts what is waiting into the provider, in the order it came.
    fun retry() {
        var left = phone.waiting()
        val refused = mutableListOf<IncomingSms>()
        for (entry in left) {
            // One like it was refused and has to go in first, or this one would
            // be counted as that one.
            if (refused.any { mayCountAs(it, entry.text) }) continue
            val isIn = entry.before != null && phone.copies(entry.text) > entry.before
            val row = if (isIn) phone.find(entry.text) else phone.store(entry.text)
            if (row == null) {
                refused += entry.text
                continue
            }
            left = left - entry
            phone.save(left)
            phone.onStored(entry.text, row)
        }
    }
}
