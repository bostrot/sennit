package com.bostrot.weft.sms

import org.junit.Assert.assertEquals
import org.junit.Test

class HeadlessSmsSendServiceTest {
    private val steps = mutableListOf<String>()

    private fun serve(promise: () -> Unit = {}, work: () -> Unit = {}) = HeadlessSmsSendService.serve(
        promise = { steps += "promise"; promise() },
        work = { steps += "work"; work() },
        end = { steps += "end" },
        failed = { step, _ -> steps += "$step failed" },
    )

    @Test
    fun `the promise to Android is kept before the intent is looked at`() {
        serve()
        assertEquals(listOf("promise", "work", "end"), steps)
    }

    @Test
    fun `a failed send still ends the service`() {
        serve(work = { throw IllegalStateException() })
        assertEquals(listOf("promise", "work", "sending failed", "end"), steps)
    }

    @Test
    fun `the text goes out where Android wants no promise`() {
        serve(promise = { throw IllegalStateException() })
        assertEquals(listOf("promise", "startForeground failed", "work", "end"), steps)
    }

    @Test
    fun `one number that fails does not keep the text from the others`() {
        HeadlessSmsSendService.each(
            listOf("one", "two", "three"),
            failed = { step, _ -> steps += "$step failed" },
        ) {
            steps += it
            if (it == "two") throw IllegalStateException()
        }
        assertEquals(listOf("one", "two", "sending failed", "three"), steps)
    }
}
