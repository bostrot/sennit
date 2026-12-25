package com.bostrot.weft.sms

import com.bostrot.weft.sms.SmsNotificationRules.Delivery
import java.io.File
import java.time.Instant
import java.util.TimeZone
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SmsNotificationRulesTest {
    private val utc = TimeZone.getTimeZone("UTC")
    private val noon = Instant.parse("2026-12-23T12:00:00Z").toEpochMilli()

    private fun rules(json: String) = SmsNotificationRules.parse(json)

    private fun SmsNotificationRules.at(ms: Long = noon, body: String = "hello") =
        delivery("7", body, ms, utc)

    @Test
    fun `with nothing written every text notifies, under its number`() {
        for (json in listOf(null, "", "not json", "{}")) {
            val rules = SmsNotificationRules.parse(json)
            assertEquals(Delivery.ALERT, rules.at())
            assertTrue(rules.showPreviews)
            assertFalse(rules.contactNames)
            assertNull(rules.title("7"))
            assertEquals("sms:thread:7", rules.chatId("7"))
        }
    }

    /// The cases the iPhone's extension and `evaluateNotification` are held to.
    @Test
    fun `quiet hours and the main switch follow the shared cases`() {
        val cases = JSONArray(
            generateSequence(File("").absoluteFile) { it.parentFile }
                .map { File(it, "ios/NotificationService/Tests/NotificationCoreTests/quiet_cases.json") }
                .first { it.exists() }
                .readText(),
        )
        assertTrue(cases.length() > 5)
        for (i in 0 until cases.length()) {
            val case = cases.getJSONObject(i)
            val root = JSONObject()
            if (case.optBoolean("off")) root.put("off", true)
            case.optJSONObject("quiet")?.let { root.put("quiet", it) }
            val thread = JSONObject().put("chat", "c").put("title", "t")
            if (case.optBoolean("bypassQuiet")) thread.put("bypassQuiet", true)
            if (case.optBoolean("muted")) {
                thread.put("mute", JSONObject().put("muted", true).put("mentions", true))
            }
            root.put("threads", JSONObject().put("7", thread))
            val expected = when (case.getString("result")) {
                "alert" -> Delivery.ALERT
                "silent" -> Delivery.SILENT
                else -> Delivery.NOTHING
            }
            assertEquals(
                case.getString("name"),
                expected,
                rules(root.toString()).delivery(
                    "7",
                    case.optBoolean("mentioned"),
                    Instant.parse(case.getString("at")).toEpochMilli(),
                    TimeZone.getTimeZone(case.getString("zone")),
                ),
            )
        }
    }

    @Test
    fun `a listed thread has its own mute, any other the network's`() {
        val rules = rules("""{"mute":{"off":true},"threads":{"7":{"chat":"m1","title":"Anna"}}}""")
        assertEquals(Delivery.ALERT, rules.at())
        assertEquals(Delivery.NOTHING, rules.delivery("8", "hello", noon, utc))
        assertEquals("m1", rules.chatId("7"))
        assertEquals("Anna", rules.title("7"))
    }

    @Test
    fun `a timed mute ends by itself`() {
        val rules = rules("""{"threads":{"7":{"mute":{"until":${noon + 1000},"mentions":true}}}}""")
        assertEquals(Delivery.NOTHING, rules.at(noon))
        assertEquals(Delivery.ALERT, rules.at(noon + 1000))
    }

    @Test
    fun `the user's name gets through a mute, inside another word it does not`() {
        val rules = rules("""{"names":["Alex"],"threads":{"7":{"mute":{"muted":true,"mentions":true}}}}""")
        assertEquals(Delivery.ALERT, rules.at(body = "is ALEX there?"))
        assertEquals(Delivery.NOTHING, rules.at(body = "Alexandria"))
    }

    @Test
    fun `label hours mute outside of them, over midnight too`() {
        // Wednesdays (3) from 22:00 to 02:00.
        val rules = rules(
            """{"threads":{"7":{"mute":{"mentions":false,"hours":[{"days":[3],"start":1320,"end":120,"offset":0}]}}}}""",
        )
        fun at(time: String) = rules.at(Instant.parse(time).toEpochMilli())
        assertEquals(Delivery.NOTHING, at("2026-12-23T21:59:00Z"))
        assertEquals(Delivery.ALERT, at("2026-12-23T22:00:00Z"))
        assertEquals(Delivery.ALERT, at("2026-12-24T01:59:00Z"))
        assertEquals(Delivery.NOTHING, at("2026-12-24T02:00:00Z"))
        assertEquals(Delivery.NOTHING, at("2026-12-24T22:00:00Z"))
    }

    @Test
    fun `silent chats and archived ones that stay archived`() {
        assertEquals(Delivery.SILENT, rules("""{"threads":{"7":{"silent":true}}}""").at())
        assertEquals(Delivery.NOTHING, rules("""{"threads":{"7":{"quiet":true}}}""").at())
    }

    @Test
    fun `a sound of the chat, else the one for all`() {
        val rules = rules(
            """{"sound":{"channel":"a"},"threads":{"7":{"sound":{"channel":"b"}},"8":{}}}""",
        )
        assertEquals("b", rules.sound("7")?.channelId)
        assertNull(rules.sound("8"))
        assertEquals("a", rules.sound("9")?.channelId)
    }
}
