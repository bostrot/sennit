package com.bostrot.weft.sms

import java.nio.charset.Charset

/// An encoded string of an MMS: its bytes, and the IANA number of the
/// character set they are in.
class MmsText(val bytes: ByteArray, val charset: Int) {
    override fun toString(): String = String(bytes, charsetOf(charset))

    override fun equals(other: Any?) =
        other is MmsText && charset == other.charset && bytes.contentEquals(other.bytes)

    override fun hashCode() = bytes.contentHashCode()

    companion object {
        const val UTF_8 = 106

        /// Android's message store keeps the bytes of such a string as
        /// characters of ISO 8859-1, with the character set beside them.
        fun fromStore(text: String, charset: Int?): String {
            if (charset == null || charset == 0 || text.any { it.code > 0xFF }) return text
            val decoded = String(text.toByteArray(Charsets.ISO_8859_1), charsetOf(charset))
            // Written as plain characters after all, by an app that did not know.
            return if ('\uFFFD' in decoded) text else decoded
        }

        private fun charsetOf(number: Int): Charset = when (number) {
            4 -> Charsets.ISO_8859_1
            1000, 1013 -> Charsets.UTF_16BE
            1014 -> Charsets.UTF_16LE
            1015 -> Charsets.UTF_16
            else -> Charsets.UTF_8
        }
    }
}

/// The notice of an MMS (`M-Notification.ind`): all a phone gets until the
/// message is fetched, and the only place that says where to fetch it.
///
/// Android keeps its own reader to itself, and that one refuses a notice with
/// any header missing. This one reads what is there: only [location] is
/// needed to fetch the message, and a notice refused is a message lost.
/// Headers it does not know are stepped over by the general rule of WAP-230
/// 8.4.1.2: a value is one octet, a length and that many octets, or a text
/// ending in 0.
data class MmsNotice(
    /// Where the carrier keeps the message. A stranger's words like the rest:
    /// only ever handed to Android's own MMS transport.
    val location: String,
    val transactionId: String? = null,
    /// The number or name, without its `/TYPE=PLMN`; null when withheld.
    val sender: String? = null,
    val subject: MmsText? = null,
    val messageClass: String? = null,
    val sizeBytes: Long? = null,
    /// Seconds since 1970, by this phone's clock.
    val expiresAt: Long? = null,
    val version: Int = VERSION_1_2,
) {
    /// Whether this is the notice stored under the same [location] with
    /// [transaction] once more. Some carriers give a repeat a new number. While
    /// the first still [waits], both are one message all the same: they lead
    /// to one address. Unless that address lacks its end, which some carriers
    /// leave to the number.
    fun repeats(transaction: String?, waits: Boolean): Boolean =
        transaction == transactionId || waits && !location.endsWith("=")

    companion object {
        const val VERSION_1_2 = 0x12

        /// Longer than any number, address or name a message is really from.
        const val MAX_ADDRESS = 320
        private const val MAX_SUBJECT = 1000

        /// No carrier keeps a message longer than days or weeks. A time beyond
        /// this is no time, and the days Dart can count end somewhere too.
        private const val MAX_WAIT_SECONDS = 366L * 24 * 60 * 60

        private const val LOCATION = 0x83
        private const val EXPIRY = 0x88
        private const val FROM = 0x89
        private const val MESSAGE_CLASS = 0x8A
        private const val MESSAGE_TYPE = 0x8C
        private const val VERSION = 0x8D
        private const val SIZE = 0x8E
        private const val SUBJECT = 0x96
        private const val TRANSACTION_ID = 0x98

        private const val TYPE_NOTIFICATION = 0x82
        private const val ADDRESS_PRESENT = 0x80
        private const val ABSOLUTE = 0x80
        private val CLASSES = listOf("personal", "advertisement", "informational", "auto")

        /// What [pdu] says, [now] being the time it came in seconds; null when
        /// it names no message to fetch.
        fun parse(pdu: ByteArray?, now: Long): MmsNotice? {
            val read = MmsHeaders()
            val reader = Reader(pdu ?: return null)
            try {
                while (reader.hasMore) reader.header(read, now)
            } catch (e: RuntimeException) {
                // Cut off or broken. What came before is still good.
            }
            if (!isNotice(pdu)) return null
            return MmsNotice(
                location = read.location?.takeIf { it.startsWith("http", ignoreCase = true) }
                    ?: findLocation(pdu) ?: read.location ?: return null,
                transactionId = read.transactionId,
                sender = read.sender,
                subject = read.subject,
                messageClass = read.messageClass,
                sizeBytes = read.sizeBytes,
                expiresAt = read.expiresAt,
                version = read.version ?: VERSION_1_2,
            )
        }

        /// The address, looked for by its first letters: a wrong length in
        /// front of it leads past it, and without it the message is lost.
        private fun findLocation(pdu: ByteArray): String? {
            val text = String(pdu, Charsets.ISO_8859_1)
            return Regex("\u0083(https?://[^\u0000-\u0020]+)\u0000", RegexOption.IGNORE_CASE)
                .find(text)?.groupValues?.get(1)
        }

        /// Whether [pdu] is a notice at all. The same broadcast also brings
        /// delivery and read reports, which no one is to be told about.
        fun isNotice(pdu: ByteArray?): Boolean =
            pdu == null || pdu.size < 2 || pdu[0].toInt() and 0xFF != MESSAGE_TYPE ||
                pdu[1].toInt() and 0xFF == TYPE_NOTIFICATION
    }

    private class MmsHeaders {
        var location: String? = null
        var transactionId: String? = null
        var sender: String? = null
        var subject: MmsText? = null
        var messageClass: String? = null
        var sizeBytes: Long? = null
        var expiresAt: Long? = null
        var version: Int? = null
    }

    private class Reader(private val pdu: ByteArray) {
        private var at = 0

        /// Where the value being read ends: nothing reads past it.
        private var end = pdu.size
        private var inside = false

        val hasMore get() = at < pdu.size

        private fun peek(): Int {
            if (at >= end) throw IndexOutOfBoundsException()
            return pdu[at].toInt() and 0xFF
        }

        private fun next() = peek().also { at++ }

        fun header(into: MmsHeaders, now: Long) {
            val field = next()
            if (field < 0x80) {
                // A header spelled out: its name, then its value, both texts.
                at--
                text()
                text()
                return
            }
            when (field) {
                LOCATION -> into.location = plain()
                TRANSACTION_ID -> into.transactionId = plain()
                VERSION -> into.version = next() and 0x7F
                SIZE -> into.sizeBytes = long()?.takeIf { it <= Int.MAX_VALUE }
                SUBJECT -> into.subject = encoded()?.let(::short)
                FROM -> into.sender = from()
                EXPIRY -> inValue {
                    val absolute = next() == ABSOLUTE
                    val seconds = long()
                    val wait = if (absolute) seconds?.minus(now) else seconds
                    into.expiresAt = wait?.takeIf { it in -now + 1..MAX_WAIT_SECONDS }?.plus(now)
                }
                MESSAGE_CLASS -> into.messageClass =
                    if (peek() >= 0x80) CLASSES.getOrNull(next() and 0x7F) else plain()
                else -> skipValue()
            }
        }

        private fun from(): String? {
            var sender: String? = null
            inValue {
                if (next() == ADDRESS_PRESENT) {
                    sender = encoded()?.toString()
                        ?.substringBefore("/TYPE=")
                        ?.trim()
                        // Half an address would be somebody else's.
                        ?.takeIf { it.isNotEmpty() && it.length <= MAX_ADDRESS }
                }
            }
            return sender
        }

        private fun short(subject: MmsText): MmsText =
            if (subject.bytes.size <= MAX_SUBJECT) {
                subject
            } else {
                MmsText(subject.toString().take(MAX_SUBJECT / 4).toByteArray(), MmsText.UTF_8)
            }

        /// A text, maybe with its length and character set in front.
        private fun encoded(): MmsText? {
            if (peek() > 31) return MmsText(text(), MmsText.UTF_8)
            var found: MmsText? = null
            inValue {
                val charset = if (peek() >= 0x80) next() and 0x7F else long()?.toInt()
                if (peek() == QUOTE) at++
                var stop = end
                // The closing 0, and only that one: UTF-16 has others.
                if (stop > at && pdu[stop - 1] == 0.toByte()) stop--
                found = MmsText(pdu.copyOfRange(at, stop), charset ?: MmsText.UTF_8)
            }
            return found
        }

        private fun plain(): String? =
            String(text(), Charsets.ISO_8859_1).trim().takeIf { it.isNotEmpty() }

        private fun text(): ByteArray {
            // A quote in front only marks a text starting above 127.
            if (peek() == QUOTE) at++
            val start = at
            // In a value the length says where it ends, 0 or not.
            while (at < end && pdu[at] != 0.toByte()) at++
            if (at == end && !inside) throw IndexOutOfBoundsException()
            return pdu.copyOfRange(start, at).also { if (at < end) at++ }
        }

        private fun long(): Long? {
            val count = length()
            var value = 0L
            repeat(count) { value = (value shl 8) or next().toLong() }
            return value.takeIf { count in 1..8 && it >= 0 }
        }

        private fun skipValue() {
            val first = peek()
            when {
                first <= 31 -> inValue { }
                first < 0x80 -> text()
                else -> at++
            }
        }

        /// Reads a value that says its length first, and ends up behind it
        /// whatever [read] made of it: a broken field costs only itself.
        private inline fun inValue(read: () -> Unit) {
            val count = length()
            val outer = end to inside
            end = at + count
            inside = true
            try {
                read()
            } catch (e: RuntimeException) {
                // What was read of it is all there is.
            }
            at = end
            end = outer.first
            inside = outer.second
        }

        private fun length(): Int {
            val short = next()
            var value = short.toLong()
            if (short >= 31) {
                value = 0
                do {
                    val octet = next()
                    value = (value shl 7) or (octet and 0x7F).toLong()
                } while (octet and 0x80 != 0 && value <= pdu.size)
            }
            // Never backwards, and never past the end.
            if (value > end - at) throw IndexOutOfBoundsException()
            return value.toInt()
        }

        private companion object {
            const val QUOTE = 0x7F
        }
    }
}
