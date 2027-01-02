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
            WaitingSms(IncomingSms("+15550100001", "line one\nline \"two\" 👋", 1_700_000_000_000, 2), 3),
            WaitingSms(IncomingSms("SHOP", "", 1, null), null),
        )
        assertEquals(texts, SmsUnstored.decode(SmsUnstored.encode(texts)))
        assertEquals(emptyList<WaitingSms>(), SmsUnstored.decode(null))
        assertEquals(emptyList<WaitingSms>(), SmsUnstored.decode("{broken"))
    }

    private class Down : Error()

    /// A phone on which Sennit may be ended before any step it takes.
    private class Phone : SmsIntake.Phone<Int> {
        val marks = mutableMapOf<String, Int>()
        val stored = mutableListOf<IncomingSms>()
        val unstored = mutableListOf<IncomingSms>()
        private var waiting = emptyList<WaitingSms>()
        var takesTexts = true

        /// Steps until the end; null for never. Nothing is written after it,
        /// also not by a `finally`.
        private var left: Int? = null
        private var ended = false

        private fun step() {
            if (ended || left == 0) {
                ended = true
                throw Down()
            }
            left = left?.minus(1)
        }

        override val notes = object : SmsArrivals.Notes {
            override fun get(key: String) = marks[key]
            override fun set(key: String, copies: Int) = step().also { marks[key] = copies }
            override fun remove(key: String) = step().also { marks.remove(key) }
        }

        /// Writes that fail from now on, and what is there after a restart.
        var failedWrites = 0
        var onDisk = emptyList<WaitingSms>()
        var refuseNext = 0

        override fun waiting() = waiting
        override fun save(waiting: List<WaitingSms>): Boolean {
            step()
            this.waiting = waiting
            if (failedWrites-- > 0) return false
            onDisk = waiting
            return true
        }

        /// The card a text without one is stored under: none, or from Android 14
        /// on the phone's own choice.
        var ownChoice = -1

        private fun isFound(row: IncomingSms, text: IncomingSms): Boolean {
            val columns = mapOf(
                "address" to row.address,
                "date_sent" to row.sentAtMs.toString(),
                "body" to row.body,
                "sub_id" to (row.subscriptionId ?: ownChoice).toString(),
            )
            val (where, values) = inboxSearch(text)
            return where.split(" AND ").zip(values).all { (column, value) ->
                columns.getValue(column.removeSuffix(" = ?")) == value
            }
        }

        override fun copies(text: IncomingSms) = stored.count { isFound(it, text) }
        override fun find(text: IncomingSms) = stored.indexOfLast { isFound(it, text) }.takeIf { it >= 0 }
        override fun store(text: IncomingSms): Int? {
            step()
            if (!takesTexts || refuseNext-- > 0) return null
            stored += text
            return stored.lastIndex
        }

        override fun onStored(text: IncomingSms, row: Int) = step()
        override fun onNotStored(text: IncomingSms) {
            unstored += text
        }

        private val intake = SmsIntake(this)

        /// False when Sennit was ended, after [steps] of them.
        private fun run(steps: Int?, work: () -> Unit): Boolean {
            left = steps
            ended = false
            return try {
                work()
                true
            } catch (e: Down) {
                false
            } finally {
                left = null
                ended = false
            }
        }

        fun deliver(text: IncomingSms, steps: Int? = null) = run(steps) { intake.receive(text) }
        fun startAgain(steps: Int? = null) = run(steps) { intake.retry() }
        val isTidy get() = waiting.isEmpty() && marks.isEmpty()
    }

    private val ok = IncomingSms("+15550100001", "ok", 1_700_000_000_000, 1)

    /// Every point one delivery can be cut off at.
    private fun cutOff(check: (Phone, Int) -> Unit) {
        var steps = 0
        while (true) {
            val phone = Phone()
            if (phone.deliver(ok, steps)) break
            check(phone, steps++)
        }
        assertTrue("only $steps steps", steps >= 5)
    }

    @Test
    fun `two texts with the same words in the same second are both kept`() {
        val phone = Phone()
        phone.deliver(ok)
        phone.deliver(ok)
        assertEquals(listOf(ok, ok), phone.stored)
        assertTrue(phone.isTidy)
    }

    @Test
    fun `a text is there once wherever Sennit was ended, without a repeat`() = cutOff { phone, steps ->
        // Before it was written down there is nothing to go on with; the phone
        // has not heard then that the text arrived.
        phone.startAgain()
        assertEquals("ended after $steps", if (steps < 2) 0 else 1, phone.stored.size)
        phone.startAgain()
        assertEquals("ended after $steps", if (steps < 2) 0 else 1, phone.stored.size)
    }

    @Test
    fun `a text is there once wherever Sennit was ended, with a repeat`() = cutOff { phone, steps ->
        phone.deliver(ok)
        assertEquals("ended after $steps", listOf(ok), phone.stored)
        assertTrue(phone.isTidy)

        // A second one that waited behind it is not taken for it.
        phone.deliver(ok)
        assertEquals("ended after $steps", listOf(ok, ok), phone.stored)
    }

    @Test
    fun `ended twice over the same text, it is still there once`() = cutOff { phone, steps ->
        for (again in 0..4) {
            val other = Phone().also {
                it.deliver(ok, steps)
                it.startAgain(again)
                it.deliver(ok)
            }
            assertEquals("ended after $steps and $again", listOf(ok), other.stored)
        }
        assertTrue(phone.stored.size <= 1)
    }

    @Test
    fun `the same alert on both SIM cards is kept twice`() {
        val other = ok.copy(subscriptionId = 2)
        cutOff { phone, steps ->
            phone.deliver(other)
            phone.deliver(ok)
            assertEquals("ended after $steps", setOf(ok, other), phone.stored.toSet())
            assertEquals("ended after $steps", 2, phone.stored.size)
        }
    }

    @Test
    fun `a text without a SIM card is there once wherever Sennit was ended`() {
        val bare = ok.copy(subscriptionId = null)
        for (ownChoice in listOf(-1, 1)) for (repeat in listOf(false, true)) {
            var steps = 0
            while (true) {
                val phone = Phone().also { it.ownChoice = ownChoice }
                if (phone.deliver(bare, steps)) break
                if (repeat) phone.deliver(bare) else phone.startAgain()
                val lost = !repeat && steps < 2
                assertEquals(
                    "ended after $steps, stored under $ownChoice",
                    if (lost) emptyList() else listOf(bare),
                    phone.stored,
                )
                steps++
            }
        }
    }

    @Test
    fun `texts with and without a SIM card do not count as each other while they wait`() {
        val bare = ok.copy(subscriptionId = null)
        for (ownChoice in listOf(-1, 1)) for (texts in listOf(listOf(bare, ok), listOf(ok, bare))) {
            val phone = Phone().also { it.ownChoice = ownChoice }
            phone.takesTexts = false
            texts.forEach { phone.deliver(it) }
            phone.takesTexts = true
            phone.startAgain()
            assertEquals("stored under $ownChoice", texts, phone.stored)
            assertTrue(phone.isTidy)
        }
    }

    @Test
    fun `a new text is safe wherever Sennit was ended over an older one`() {
        for (new in listOf(ok, ok.copy(body = "new"))) {
            var steps = 0
            while (true) {
                fun phone() = Phone().also {
                    it.takesTexts = false
                    it.deliver(ok)
                    it.takesTexts = true
                }
                val without = phone()
                if (without.deliver(new, steps)) break
                without.startAgain()
                // As with nothing waiting: only before it is written down.
                assertEquals("ended after $steps", if (steps < 2) listOf(ok) else listOf(ok, new), without.stored)

                val repeated = phone()
                repeated.deliver(new, steps)
                repeated.deliver(new)
                assertEquals("ended after $steps", listOf(ok, new), repeated.stored)
                assertTrue(repeated.isTidy)
                steps++
            }
            assertTrue("only $steps steps", steps >= 8)
        }
    }

    @Test
    fun `texts the store refuses wait, in order, and none is taken for another`() {
        val phone = Phone()
        phone.takesTexts = false
        val other = ok.copy(subscriptionId = 2)
        phone.deliver(ok)
        phone.deliver(ok)
        phone.deliver(other)
        assertEquals(emptyList<IncomingSms>(), phone.stored)
        assertEquals("each is shown", listOf(ok, ok, other), phone.unstored)

        phone.takesTexts = true
        phone.startAgain()
        assertEquals(listOf(ok, ok, other), phone.stored)
        assertTrue(phone.isTidy)
    }

    @Test
    fun `a text is not taken for the refused one like it in front`() {
        val phone = Phone()
        phone.takesTexts = false
        phone.deliver(ok)
        phone.deliver(ok)
        // The first is refused once more, the second would be taken.
        phone.refuseNext = 1
        phone.takesTexts = true
        phone.startAgain()
        phone.startAgain()
        assertEquals(listOf(ok, ok), phone.stored)
        assertTrue(phone.isTidy)
    }

    @Test
    fun `a text that could not be written down is tried once more`() {
        val phone = Phone()
        phone.takesTexts = false
        phone.failedWrites = 1
        phone.deliver(ok)
        assertEquals(listOf(ok), phone.unstored)
        assertEquals("on disk", listOf(ok), phone.onDisk.map { it.text })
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

    private var storedAs: Int? = null

    /// Sends one text, counting how often Android gets it.
    private fun deliver(
        row: String?,
        refused: Boolean = false,
        refusal: SmsSender.Refusal? = null,
        keep: Boolean = false,
        accepted: () -> Unit = {},
    ): Pair<SmsSender.Outcome, Int> {
        var handedOver = 0
        storedAs = null
        val outcome = SmsSender.deliver(
            refusal = refusal,
            keep = keep,
            store = { type -> row.also { storedAs = type } },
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
    fun `a refused reply is kept as failed, a refused text from the app is not`() {
        val why = SmsSender.Refusal.NEEDS_PHONE_STATE
        val (reply, sent) = deliver(row = "7", refusal = why, keep = true)
        assertEquals(0, sent)
        // Failed from the start, never on its way.
        assertEquals(5, storedAs)
        assertEquals(5, reply.row?.get("type"))
        assertEquals(why, reply.refusal)
        assertFalse(reply.isOnItsWay)

        // Its words go back into the text field.
        val (text, _) = deliver(row = "8", refusal = why)
        assertNull(storedAs)
        assertNull(text.row)
        assertEquals(why, text.refusal)

        deliver(row = "9")
        assertEquals(4, storedAs)
    }

    @Test
    fun `without the permission or a phone Android is not even asked to send`() {
        assertEquals(SmsSender.Refusal.NEEDS_PHONE_STATE, SmsSender.refusal(true, hasTelephony = true))
        assertEquals(SmsSender.Refusal.NO_TELEPHONY, SmsSender.refusal(false, hasTelephony = false))
        assertNull(SmsSender.refusal(false, hasTelephony = true))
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
    fun `an answer that comes while asking reaches the text that asked`() {
        val sent = mutableListOf<String>()
        var asked = 0
        lateinit var question: SmsQuestion
        question = SmsQuestion(isOpen = { true }, ask = { asked++; question.answered(); true })
        question.before { sent += "one" }
        assertEquals(listOf("one"), sent)
        // Nothing is left behind for the next one to wait with.
        question.before { sent += "two" }
        assertEquals(listOf("one", "two"), sent)
        assertEquals(2, asked)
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
    fun `every part of a text reports for itself`() {
        val reports = SmsReport.each(rowId = 7, writtenAtMs = 1000, parts = 3)
        assertEquals(listOf("7/1000/0/3", "7/1000/1/3", "7/1000/2/3"), reports.map { it.encode() })
    }

    @Test
    fun `a text is what its own reports say, once all are there`() {
        val notes = PartNotes()
        val row = mapOf("id" to "7", "timestamp" to 1000L)
        val (one, two) = SmsReport.each(rowId = 7, writtenAtMs = 1000, parts = 2)
        fun verdict(report: SmsReport, failed: Boolean = false, of: Map<String, Any?>? = row) =
            SmsParts.verdict(notes, "sent", report, of, failed)

        // Deleted, or another text that has its number now.
        assertNull(verdict(one, failed = true, of = null))
        assertNull(verdict(one, failed = true, of = row + ("timestamp" to 2000L)))
        assertNull(verdict(one, of = row + ("timestamp" to 2000L)))
        assertTrue(notes.kept.isEmpty())

        assertNull(verdict(one))
        assertEquals(SmsParts.Verdict.THROUGH, verdict(two))
        assertEquals(SmsParts.Verdict.FAILED, verdict(one, failed = true))
        assertEquals(2 to 0, SmsParts.Verdict.THROUGH.run { type to status })
        assertEquals(5 to 64, SmsParts.Verdict.FAILED.run { type to status })
    }

    @Test
    fun `a reply is reported either way, and shown when there is a row`() {
        fun said(outcome: SmsSender.Outcome) = mutableListOf<String>().also { said ->
            outcome.report({ said += "row" }, { said += "sent" }, { said += "not sent: $it" })
        }
        val why = SmsSender.Refusal.NEEDS_PHONE_STATE
        assertEquals(listOf("row", "sent"), said(SmsSender.Outcome(mapOf("type" to 4))))
        assertEquals(listOf("row", "not sent: null"), said(SmsSender.Outcome(mapOf("type" to 5))))
        assertEquals(listOf("row", "not sent: $why"), said(SmsSender.Outcome(mapOf("type" to 5), why)))
        assertEquals(listOf("not sent: $why"), said(SmsSender.Outcome(null, why)))
    }

    @Test
    fun `a short text needs no notes`() {
        val notes = PartNotes()
        val text = SmsReport(rowId = 7, writtenAtMs = 1000, part = 0, parts = 1)
        assertTrue(SmsParts.isWhole(notes, "sent", text))
        assertTrue(notes.kept.isEmpty())
    }

    @Test
    fun `a text sent again takes the place of the failed one`() {
        var dropped = 0
        val cards = mutableListOf<Int?>()
        fun again(outcome: SmsSender.Outcome, address: String? = "+15550100001") =
            SmsSender.replace(address, "hello", { _, _, card -> outcome.also { cards += card } }, { dropped++ })

        // Refused without a row: the failed one is all there is of it.
        again(SmsSender.Outcome(null, SmsSender.Refusal.NOT_STORED))
        assertEquals(0, dropped)
        again(SmsSender.Outcome(mapOf("type" to 4)))
        assertEquals(1, dropped)
        // Failed again: one bubble, not two.
        again(SmsSender.Outcome(mapOf("type" to 5)))
        assertEquals(2, dropped)

        assertEquals(SmsSender.Refusal.NOT_FAILED, again(SmsSender.Outcome(emptyMap()), null).refusal)
        assertEquals(2, dropped)
        // The card is chosen anew each time, as for any text.
        assertEquals(listOf(null, null, null), cards)
    }

    @Test
    fun `only a text that did not go out counts as failed`() {
        fun failed(type: Int, status: Int = -1) =
            SmsSender.hasFailed(mapOf("type" to type, "status" to status))
        assertTrue(failed(type = 5))
        assertTrue(failed(type = 2, status = 64))
        assertFalse(failed(type = 2, status = 0))
        assertFalse(failed(type = 4))
        assertFalse(failed(type = 1, status = 64))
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
