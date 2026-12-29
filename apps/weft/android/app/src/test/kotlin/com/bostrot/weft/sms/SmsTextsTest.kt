package com.bostrot.weft.sms

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SmsTextsTest {
    @Test
    fun `texts kept aside survive a restart as they were`() {
        val texts = listOf(
            IncomingSms("+15550100001", "line one\nline \"two\" 👋", 1_700_000_000_000, 2),
            IncomingSms("SHOP", "", 1, null),
        )
        assertEquals(texts, SmsUnstored.decode(SmsUnstored.encode(texts)))
        assertEquals(emptyList<IncomingSms>(), SmsUnstored.decode(null))
        assertEquals(emptyList<IncomingSms>(), SmsUnstored.decode("{broken"))
    }

    @Test
    fun `a reply goes out through the card the text came in on`() {
        val cards = setOf(1, 2)
        fun card(asked: Int?, received: Int?) =
            SmsSender.replyCard(asked, { received }, { it in cards })

        assertEquals(2, card(asked = null, received = 2))
        assertEquals(1, card(asked = null, received = 1))
        // Named by the notification that is answered.
        assertEquals(1, card(asked = 1, received = 2))
        assertEquals(2, card(asked = -1, received = 2))
        // Out of the phone since, unknown, or nothing received: its own choice.
        assertNull(card(asked = null, received = 7))
        assertEquals(2, card(asked = 7, received = 2))
        assertNull(card(asked = null, received = -1))
        assertNull(card(asked = null, received = null))
    }

    @Test
    fun `a reply that cannot use its card says so, and only then`() {
        fun gone(asked: Int?, received: Int?): Int? {
            var gone: Int? = null
            SmsSender.replyCard(asked, { received }, { it in setOf(1, 2) }, { gone = it })
            return gone
        }

        assertEquals(7, gone(asked = null, received = 7))
        assertEquals(7, gone(asked = 7, received = null))
        assertNull(gone(asked = null, received = 2))
        assertNull(gone(asked = 7, received = 2))
        // Nothing received, or the phone never noted the card.
        assertNull(gone(asked = null, received = null))
        assertNull(gone(asked = -1, received = -1))
    }

    @Test
    fun `a missing card is said once per conversation`() {
        assertTrue(SmsOtherCard.isNews(said = -1, gone = 7))
        assertFalse(SmsOtherCard.isNews(said = 7, gone = 7))
        assertTrue(SmsOtherCard.isNews(said = 7, gone = 8))
    }

    /// Type, transaction id, version, then From, as a carrier sends them.
    private fun notice(vararg from: Int): ByteArray =
        (listOf(0x8C, 0x82, 0x98, 0x54, 0x31, 0x00, 0x8D, 0x92, 0x89) + from.toList())
            .map { it.toByte() }.toByteArray() + "x".toByteArray()

    private fun text(value: String) = value.map { it.code }.toIntArray()

    @Test
    fun `an MMS notice names its sender`() {
        val number = text("+15550100001/TYPE=PLMN")
        assertEquals(
            "+15550100001",
            MmsNotice.sender(notice(number.size + 2, 0x80, *number, 0)),
        )
        // With a character set in front, and a length over 30 octets.
        assertEquals(
            "+15550100001",
            MmsNotice.sender(
                notice(0x1F, number.size + 4, 0x80, number.size + 2, 0xEA, *number, 0),
            ),
        )
    }

    @Test
    fun `a withheld or broken sender is no sender`() {
        assertNull(MmsNotice.sender(notice(1, 0x81)))
        assertNull(MmsNotice.sender(notice(20, 0x80, 0x2B)))
        assertNull(MmsNotice.sender(byteArrayOf()))
        assertNull(MmsNotice.sender(null))
    }
}
