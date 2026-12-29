package com.bostrot.weft.sms

import java.util.Random
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private const val NOW = 1_700_000_000L
private const val URL = "http://mms.example/abc?id=1"

class MmsNoticeTest {
    private fun bytes(vararg octets: Int) = octets.map { it.toByte() }.toByteArray()

    private fun text(value: String) = value.toByteArray() + 0

    /// Type, transaction number and version, as a carrier starts one.
    private val start = bytes(0x8C, 0x82, 0x98) + text("T1") + bytes(0x8D, 0x92)

    private val location = bytes(0x83) + text(URL)

    private fun value(content: ByteArray) =
        (if (content.size < 31) bytes(content.size) else bytes(31, content.size)) + content

    private fun from(address: ByteArray) = bytes(0x89) + value(bytes(0x80) + address)

    private fun parse(vararg headers: ByteArray) =
        MmsNotice.parse(headers.fold(start) { all, header -> all + header }, NOW)

    @Test
    fun `a notice is read whole`() {
        val notice = parse(
            from(text("+15550100001/TYPE=PLMN")),
            bytes(0x96) + value(bytes(0xEA) + text("Grüße")),
            bytes(0x8A, 0x80),
            bytes(0x8E, 2, 0x4E, 0x20),
            bytes(0x88) + value(bytes(0x81, 3, 0x03, 0xF4, 0x80)),
            location,
        )!!
        assertEquals(URL, notice.location)
        assertEquals("T1", notice.transactionId)
        assertEquals("+15550100001", notice.sender)
        assertEquals("Grüße", notice.subject.toString())
        assertEquals("personal", notice.messageClass)
        assertEquals(20_000L, notice.sizeBytes)
        assertEquals(NOW + 3 * 86_400, notice.expiresAt)
        assertEquals(0x12, notice.version)
    }

    @Test
    fun `the date it waits until can be absolute`() {
        val until = bytes(0x65, 0x53, 0xF1, 0x00)
        assertEquals(
            1_700_000_000L,
            parse(bytes(0x88) + value(bytes(0x80, 4) + until), location)!!.expiresAt,
        )
    }

    @Test
    fun `the sender can come with a character set and a long length`() {
        val number = text("+15550100001/TYPE=PLMN")
        assertEquals("+15550100001", parse(from(value(bytes(0xEA) + number)), location)!!.sender)
    }

    @Test
    fun `an address is all it takes`() {
        assertEquals(MmsNotice(URL), MmsNotice.parse(bytes(0x8C, 0x82) + location, NOW))
        // Withheld, cut off, and a header nobody knows: still to be fetched.
        assertNull(parse(bytes(0x89, 1, 0x81), location)!!.sender)
        assertEquals(URL, parse(location, bytes(0x89, 20, 0x80, 0x2B))!!.location)
        assertEquals(URL, parse(text("X-Any") + text("thing"), bytes(0xB7, 0x81), location)!!.location)
    }

    @Test
    fun `a broken field costs itself and nothing else`() {
        // Lengths that lead past the end of the field, and none at all.
        for (broken in listOf(bytes(0x96, 1, 5), bytes(0x96, 1, 31), bytes(0x96, 0), bytes(0x89, 2, 0x80, 9), bytes(0x88, 1, 0x81))) {
            val notice = parse(from(text("+15550100001")), broken, bytes(0x8E, 1, 9), location)!!
            assertEquals(URL, notice.location)
            assertEquals(9L, notice.sizeBytes)
            assertNull(notice.expiresAt)
        }
        // A text without its closing 0 still has an end.
        assertEquals("+15550100001", parse(location, from("+15550100001".toByteArray()))!!.sender)
        // One that leads past the address does not hide it.
        assertEquals(URL, parse(bytes(0x96, 30, 5), location)!!.location)
        assertEquals(URL, parse(bytes(0x96, 90, 5), location)!!.location)
    }

    @Test
    fun `an impossible time is no time`() {
        fun until(kind: Int, vararg octets: Int) =
            parse(bytes(0x88) + value(bytes(kind, octets.size, *octets)), location)!!.expiresAt
        // 8,640,000,000,001 seconds: Dart cannot count that far.
        for (kind in listOf(0x80, 0x81)) {
            assertNull(until(kind, 0x07, 0xDB, 0xA8, 0x21, 0x80, 0x01))
            assertNull(until(kind, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF))
        }
        assertNull(until(0x80, 0))
        assertEquals(NOW + 60, until(0x81, 60))
        assertNull(parse(bytes(0x8E, 5, 1, 0, 0, 0, 0), location)!!.sizeBytes)
    }

    @Test
    fun `what a stranger writes has a limit`() {
        val endless = "9".repeat(5000)
        assertNull(parse(from(text(endless)), location)!!.sender)
        val subject = parse(bytes(0x96) + text("ü".repeat(5000)), location)!!.subject!!
        assertEquals("ü".repeat(250), subject.toString())
    }

    @Test
    fun `without an address there is nothing to fetch`() {
        assertNull(parse())
        assertNull(parse(bytes(0x83) + "http://cut.example".toByteArray()))
        assertNull(MmsNotice.parse(ByteArray(0), NOW))
        assertNull(MmsNotice.parse(null, NOW))
    }

    @Test
    fun `a delivery report is no notice`() {
        assertFalse(MmsNotice.isNotice(bytes(0x8C, 0x86)))
        assertNull(MmsNotice.parse(bytes(0x8C, 0x86) + location, NOW))
        assertTrue(MmsNotice.isNotice(start))
        assertTrue(MmsNotice.isNotice(null))
    }

    @Test(timeout = 20_000)
    fun `random and damaged notices never crash or hang`() {
        val random = Random(48)
        val whole = start + from(text("+15550100001")) + bytes(0x8E, 2, 1, 1) + location
        repeat(100_000) {
            MmsNotice.parse(ByteArray(random.nextInt(60)).also(random::nextBytes), NOW)
            val damaged = whole.copyOf(1 + random.nextInt(whole.size))
            damaged[random.nextInt(damaged.size)] = random.nextInt().toByte()
            MmsNotice.parse(damaged, NOW)
        }
        // A length that says "go back" or "go on for ever".
        MmsNotice.parse(start + bytes(0xB7, 31, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F) + location, NOW)
    }

    @Test
    fun `the same notice under a new number is still the same`() {
        val notice = MmsNotice(URL, transactionId = "T2")
        assertTrue(notice.repeats("T2", waits = false))
        assertTrue(notice.repeats("T1", waits = true))
        assertTrue(notice.repeats(null, waits = true))
        // Loaded already: the address may have been given to another message.
        assertFalse(notice.repeats("T1", waits = false))
        assertFalse(notice.copy(location = "http://mms.example/?m=").repeats("T1", waits = true))
    }

    @Test(timeout = 60_000)
    fun `one or two wrong bytes never cost the address`() {
        val random = Random(49)
        val head = start + from(text("+15550100001/TYPE=PLMN")) +
            bytes(0x96) + value(bytes(0xEA) + text("Look")) + bytes(0x8A, 0x80, 0x8E, 2, 1, 1) +
            bytes(0x88) + value(bytes(0x81, 2, 1, 1))
        repeat(500_000) {
            val damaged = head + location
            repeat(1 + random.nextInt(2)) {
                damaged[2 + random.nextInt(head.size - 2)] = random.nextInt().toByte()
            }
            assertEquals(URL, MmsNotice.parse(damaged, NOW)?.location)
        }
    }

    @Test
    fun `a notice that names no message is kept, up to a limit`() {
        fun nameless(n: Int) = RawNotice(start + bytes(0x8E, 1, n), 1, NOW + n)
        val good = List(30) { RawNotice(start + location + bytes(0x8E, 1, it), 1, NOW) }
        val kept = MmsUnstored.limited(good + List(50, ::nameless))
        assertEquals(good + List(20) { nameless(30 + it) }, kept)
    }

    @Test
    fun `text from the store is read in its own character set`() {
        fun stored(text: String) = String(text.toByteArray(), Charsets.ISO_8859_1)
        assertEquals("Grüße 👋", MmsText.fromStore(stored("Grüße 👋"), MmsText.UTF_8))
        // Written by an app that did not follow the rule.
        assertEquals("Grüße", MmsText.fromStore("Grüße", MmsText.UTF_8))
        assertEquals("你好", MmsText.fromStore("你好", MmsText.UTF_8))
        assertEquals("plain", MmsText.fromStore("plain", null))
    }

    @Test
    fun `notices kept aside survive a restart as they were`() {
        val notices = listOf(RawNotice(start + location, 2, NOW), RawNotice(ByteArray(0), null, 1))
        val read = MmsUnstored.decode(MmsUnstored.encode(notices))
        assertEquals(notices, read)
        assertEquals(listOf(NOW, 1L), read.map { it.receivedAt })
        assertEquals(emptyList<RawNotice>(), MmsUnstored.decode("{broken"))
        assertEquals(emptyList<RawNotice>(), MmsUnstored.decode(null))
    }
}
