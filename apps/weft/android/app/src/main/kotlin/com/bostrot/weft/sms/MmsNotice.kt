package com.bostrot.weft.sms

/// Who an MMS notice (`M-Notification.ind`) is from.
///
/// The notice is all a phone gets until the message is fetched, and Android
/// keeps its parser to itself. Only the sender is read here; the headers in
/// front of it are stepped over by the general rule of WAP-230 8.4.1.2: a
/// value is one octet, a length and that many octets, or a text ending in 0.
object MmsNotice {
    private const val FROM = 0x89
    private const val ADDRESS_PRESENT = 0x80

    /// The number or name, without its `/TYPE=PLMN`; null when it is withheld
    /// or [pdu] is not what it should be.
    fun sender(pdu: ByteArray?): String? = try {
        if (pdu == null) null else Reader(pdu).sender()
    } catch (e: IndexOutOfBoundsException) {
        null
    }

    private class Reader(private val pdu: ByteArray) {
        private var at = 0

        private fun peek() = pdu[at].toInt() and 0xFF

        private fun next() = peek().also { at++ }

        fun sender(): String? {
            while (at < pdu.size) {
                if (next() == FROM) return from()
                skipValue()
            }
            return null
        }

        private fun from(): String? {
            val end = length() + at
            if (next() != ADDRESS_PRESENT) return null
            // An encoded string may start with its length and character set.
            if (peek() <= 31) {
                length()
                if (peek() >= 0x80) at++ else at += length()
            }
            // A quote in front only marks a text starting above 127.
            if (peek() == 0x7F) at++
            val start = at
            while (at < end && pdu[at] != 0.toByte()) at++
            return String(pdu, start, at - start, Charsets.UTF_8)
                .substringBefore("/TYPE=")
                .trim()
                .takeIf { it.isNotEmpty() }
        }

        private fun skipValue() {
            val first = peek()
            when {
                first >= 0x80 -> at++
                first <= 31 -> at += length()
                else -> while (next() != 0) Unit
            }
        }

        private fun length(): Int {
            val short = next()
            if (short < 31) return short
            var value = 0
            while (true) {
                val octet = next()
                value = (value shl 7) or (octet and 0x7F)
                if (octet and 0x80 == 0) return value
            }
        }
    }
}
