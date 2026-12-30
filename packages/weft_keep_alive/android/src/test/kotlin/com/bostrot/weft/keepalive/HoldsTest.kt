package com.bostrot.weft.keepalive

import android.content.pm.ServiceInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class HoldsTest {
    private val holds = Holds<String>()
    private val answers = mutableListOf<Boolean>()

    private class Service(var allowed: Boolean = true) : Holds.Host<String> {
        val shown = mutableListOf<String>()
        var ended = 0

        override fun toForeground(notice: String): Boolean {
            shown += notice
            return allowed
        }

        override fun end() {
            ended++
        }
    }

    private fun start(token: String, launched: Boolean = true) =
        holds.start(token, "notice $token", { answers += it }, { launched })

    @Test
    fun `several replies share a service, and the last one ends it`() {
        val service = Service()
        start("one")
        holds.started(service)
        start("two")
        holds.started(service)
        assertEquals(listOf(true, true), answers)
        holds.stop("one")
        assertEquals(0, service.ended)
        holds.stop("two")
        assertEquals(1, service.ended)
    }

    @Test
    fun `a refusal is told, and ends the service`() {
        val service = Service(allowed = false)
        start("one")
        holds.started(service)
        assertEquals(listOf(false), answers)
        assertEquals(1, service.ended)
        start("two", launched = false)
        assertEquals(listOf(false, false), answers)
    }

    @Test
    fun `what is running goes on when the next one is refused`() {
        val service = Service()
        start("one")
        holds.started(service)
        service.allowed = false
        start("two")
        holds.started(service)
        start("three", launched = false)
        assertEquals(listOf(true, true, true), answers)
        assertEquals(0, service.ended)
    }

    @Test
    fun `a reply that is out before the service is up starts nothing`() {
        val service = Service()
        start("one")
        holds.stop("one")
        holds.started(service)
        assertEquals(listOf(false), answers)
        assertTrue(service.shown.isEmpty())
        assertEquals(1, service.ended)
    }

    @Test
    fun `the end of the time ends it at once, whoever still holds it`() {
        val service = Service()
        start("one")
        holds.started(service)
        holds.timeOver(service)
        assertEquals(1, service.ended)
        // The next reply needs a service of its own.
        start("two", launched = false)
        assertEquals(listOf(true, false), answers)
    }

    @Test
    fun `an old service that ends late does not take the new one along`() {
        val old = Service()
        start("one")
        holds.started(old)
        holds.stop("one")
        val new = Service()
        start("two")
        holds.started(new)
        holds.destroyed(old)
        start("three", launched = false)
        assertEquals(listOf(true, true, true), answers)
    }

    @Test
    fun `the kind has no daily limit from Android 14 on`() {
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE, KeepAliveService.typeFor(35))
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE, KeepAliveService.typeFor(34))
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC, KeepAliveService.typeFor(33))
        assertNull(KeepAliveService.typeFor(28))
    }

    @Test
    fun `a service of no kind is not in the foreground, which Android does not say`() {
        assertFalse(KeepAliveService.isForeground(ServiceInfo.FOREGROUND_SERVICE_TYPE_NONE))
        assertTrue(KeepAliveService.isForeground(ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE))
    }
}
