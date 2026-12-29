package com.bostrot.weft.sms

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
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

    /// The store and the notes of a phone that may go down at any time.
    private class Phone : SmsArrivals.Notes {
        val notes = mutableMapOf<String, Int>()
        val stored = mutableListOf<IncomingSms>()

        override fun get(key: String) = notes[key]
        override fun set(key: String, copies: Int) = notes.set(key, copies)
        override fun remove(key: String) {
            notes.remove(key)
        }

        /// [down] is when the phone goes down: before or after storing.
        fun deliver(text: IncomingSms, down: String? = null) {
            val left = mutableMapOf<String, Int>()
            SmsArrivals.take(this, text, { stored.count { it == text } }) { repeated ->
                left += notes
                if (!repeated && down != "before") stored += text
            }
            if (down != null) notes += left
        }
    }

    private val ok = IncomingSms("+15550100001", "ok", 1_700_000_000_000, 1)

    @Test
    fun `two texts with the same words in the same second are both kept`() {
        val phone = Phone()
        phone.deliver(ok)
        phone.deliver(ok)
        assertEquals(listOf(ok, ok), phone.stored)
        assertTrue(phone.notes.isEmpty())
    }

    @Test
    fun `the same alert on both SIM cards is kept twice`() {
        val phone = Phone()
        phone.deliver(ok, down = "after")
        phone.deliver(ok.copy(subscriptionId = 2))
        assertEquals(2, phone.stored.size)
    }

    @Test
    fun `a text handed over again after the phone went down is one text`() {
        val phone = Phone()
        phone.deliver(ok, down = "after")
        phone.deliver(ok)
        assertEquals(listOf(ok), phone.stored)

        // A second one that waited behind it is not taken for it.
        phone.deliver(ok)
        assertEquals(listOf(ok, ok), phone.stored)
    }

    @Test
    fun `a text the phone went down over before it was stored is not lost`() {
        val phone = Phone()
        phone.deliver(ok)
        phone.deliver(ok, down = "before")
        phone.deliver(ok)
        assertEquals(listOf(ok, ok), phone.stored)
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
    fun `a card without a slot is gone, one nobody can tell about is tried`() {
        assertTrue(SmsSender.isInPhone(slot = 0))
        assertTrue(SmsSender.isInPhone(slot = 1))
        assertFalse(SmsSender.isInPhone(slot = -1))
        assertTrue(SmsSender.isInPhone(slot = null))
    }

    @Test
    fun `only Android 8_0 needs one more permission to send`() {
        assertTrue(SmsRole.needsPhoneState(sdk = 26, granted = false))
        assertFalse(SmsRole.needsPhoneState(sdk = 26, granted = true))
        assertFalse(SmsRole.needsPhoneState(sdk = 25, granted = false))
        assertFalse(SmsRole.needsPhoneState(sdk = 27, granted = false))
    }

    /// Sends one text, counting how often Android gets it.
    private fun deliver(
        row: String?,
        refused: Boolean = false,
        accepted: () -> Unit = {},
    ): Pair<SmsSender.Outcome, Int> {
        var handedOver = 0
        val outcome = SmsSender.deliver(
            store = { row },
            handOver = {
                handedOver++
                if (refused) throw SecurityException()
            },
            accepted = accepted,
            fail = { _, _ -> },
            read = { id, failed -> mapOf("id" to id, "type" to if (failed) 5 else 4) },
        )
        return outcome to handedOver
    }

    @Test
    fun `a text the phone cannot store is not sent, and that is said`() {
        val (outcome, handedOver) = deliver(row = null)
        assertEquals(0, handedOver)
        assertEquals(SmsSender.Refusal.NOT_STORED, outcome.refusal)
        assertFalse(outcome.isOnItsWay)
    }

    @Test
    fun `a stored text is sent once, and one Android refuses has failed`() {
        val (sent, handedOver) = deliver(row = "7")
        assertEquals(1, handedOver)
        assertNull(sent.refusal)
        assertTrue(sent.isOnItsWay)

        val (failed, _) = deliver(row = "8", refused = true)
        assertNull(failed.refusal)
        assertEquals("8", failed.row?.get("id"))
        assertFalse(failed.isOnItsWay)
    }

    @Test
    fun `a text waits for the answer to the question it raised`() {
        var missing = true
        var asked = 0
        val sent = mutableListOf<String>()
        val question = SmsQuestion(isOpen = { missing }, ask = { asked++; true })
        fun send(text: String) = question.before { sent += if (missing) "$text refused" else text }

        send("one")
        send("two")
        assertEquals(1, asked)
        assertEquals(emptyList<String>(), sent)
        missing = false
        question.answered()
        assertEquals(listOf("one", "two"), sent)

        send("three")
        assertEquals(1, asked)
        assertEquals("three", sent.last())
    }

    @Test
    fun `after a no, or with no screen to ask on, a text says why`() {
        val sent = mutableListOf<String>()
        val question = SmsQuestion(isOpen = { true }, ask = { true })
        question.before { sent += "refused" }
        question.answered()
        assertEquals(listOf("refused"), sent)

        SmsQuestion(isOpen = { true }, ask = { false }).before { sent += "nowhere to ask" }
        assertEquals("nowhere to ask", sent.last())
    }

    @Test
    fun `the other SIM card is only mentioned for a text that goes out`() {
        var said = 0
        deliver(row = null) { said++ }
        deliver(row = "8", refused = true) { said++ }
        assertEquals(0, said)
        deliver(row = "9") { said++ }
        assertEquals(1, said)
    }

    @Test
    fun `a report names its text and part, and no other`() {
        val report = SmsReport(rowId = 7, writtenAtMs = 1_700_000_000_123, part = 1, parts = 3)
        assertEquals(report, SmsReport.decode(report.encode()))
        // Two that differ in anything are two intents.
        val others = listOf(
            report.copy(rowId = 8),
            report.copy(writtenAtMs = 1),
            report.copy(part = 2),
        )
        assertEquals(4, (others + report).map { it.encode() }.toSet().size)
        assertNull(SmsReport.decode(null))
        assertNull(SmsReport.decode("7/1"))
        assertNull(SmsReport.decode("a/b/c/d"))
    }

    @Test
    fun `a late report does not land on the text that took the row's number`() {
        val report = SmsReport(rowId = 7, writtenAtMs = 1000, part = 0, parts = 1)
        assertTrue(report.isAbout(mapOf("id" to "7", "timestamp" to 1000L)))
        assertFalse(report.isAbout(mapOf("id" to "7", "timestamp" to 2000L)))
    }

    private class PartNotes : SmsParts.Notes {
        val kept = mutableMapOf<String, Set<Int>>()
        override fun get(key: String) = kept[key] ?: emptySet()
        override fun set(key: String, parts: Set<Int>) = kept.set(key, parts)
        override fun remove(key: String) {
            kept.remove(key)
        }
    }

    @Test
    fun `a long text is through when every part is, in any order`() {
        val notes = PartNotes()
        val text = SmsReport(rowId = 7, writtenAtMs = 1000, part = 0, parts = 3)
        assertFalse(SmsParts.isWhole(notes, "sent", text.copy(part = 2)))
        // The same part twice, another step and another text do not count.
        assertFalse(SmsParts.isWhole(notes, "sent", text.copy(part = 2)))
        assertFalse(SmsParts.isWhole(notes, "delivered", text.copy(part = 1)))
        assertFalse(SmsParts.isWhole(notes, "sent", text.copy(rowId = 8, part = 1)))
        assertFalse(SmsParts.isWhole(notes, "sent", text.copy(part = 0)))
        assertTrue(SmsParts.isWhole(notes, "sent", text.copy(part = 1)))
        assertEquals(setOf("delivered/7/1000", "sent/8/1000"), notes.kept.keys)
    }

    @Test
    fun `a text whose first part failed is never through`() {
        val notes = PartNotes()
        val text = SmsReport(rowId = 7, writtenAtMs = 1000, part = 0, parts = 3)
        // Part 0 failed, and is not noted.
        assertFalse(SmsParts.isWhole(notes, "sent", text.copy(part = 1)))
        assertFalse(SmsParts.isWhole(notes, "sent", text.copy(part = 2)))
        // What is left of it goes after a while.
        assertEquals(emptyList<String>(), SmsParts.outdated(notes.kept.keys, 2000))
        assertEquals(listOf("sent/7/1000"), SmsParts.outdated(notes.kept.keys, 1_000_000_000))
    }

    @Test
    fun `a short text needs no notes`() {
        val notes = PartNotes()
        val text = SmsReport(rowId = 7, writtenAtMs = 1000, part = 0, parts = 1)
        assertTrue(SmsParts.isWhole(notes, "sent", text))
        assertTrue(notes.kept.isEmpty())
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
