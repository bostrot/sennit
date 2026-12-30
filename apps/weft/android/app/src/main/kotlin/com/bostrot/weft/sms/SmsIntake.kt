package com.bostrot.weft.sms

/// A received text on its way into the system provider.
data class WaitingSms(
    val text: IncomingSms,
    /// How many texts just like it there were before it, in the provider and
    /// waiting. More in the provider now means that this one went in. Null when
    /// nobody counted: kept by an older version.
    val before: Int?,
)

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

        /// How many texts equal to [text] the provider has.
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
            copies = { phone.copies(text) + phone.waiting().count { it.text == text } },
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

    /// Puts what is waiting into the provider, in the order it came.
    fun retry() {
        var left = phone.waiting()
        val refused = mutableListOf<IncomingSms>()
        for (entry in left) {
            // One like it was refused and has to go in first, or this one would
            // be counted as that one.
            if (entry.text in refused) continue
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
