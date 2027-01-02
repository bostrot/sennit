package com.bostrot.weft.work

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TaskOwnersTest {
    private val owners = TaskOwners<String, String>()

    @Test
    fun `a second window neither silences the first nor takes its task along`() {
        owners.add("first", window = true)
        owners.show("first", "sending 10 %")
        owners.add("second", window = true)

        assertTrue(owners.knows("first"))
        owners.show("first", "sending 20 %")
        assertEquals("sending 20 %", owners.shown)

        // The second has nothing to do, says so, and is closed.
        owners.stop("second")
        assertEquals("sending 20 %", owners.shown)
        assertTrue(owners.remove("second"))
        assertTrue(owners.windowOpen)
        assertEquals("sending 20 %", owners.shown)

        owners.stop("first")
        assertNull(owners.shown)
    }

    @Test
    fun `the notification stays with the first window that has a task`() {
        owners.add("first", window = true)
        owners.add("second", window = true)
        owners.show("second", "backup")
        assertEquals("second", owners.shownBy)
        owners.show("first", "download")
        assertEquals("first", owners.shownBy)
        assertEquals(listOf("download", "backup"), owners.statuses)
        owners.remove("first")
        assertEquals("backup", owners.shown)
    }

    @Test
    fun `an engine that hands over can still end what it showed`() {
        owners.add("engine", window = false)
        assertTrue(owners.decides("engine"))
        owners.show("engine", "downloading 99 %")
        owners.add("window", window = true)

        // The window has nothing to show. The engine's stop counts.
        assertEquals("downloading 99 %", owners.shown)
        assertTrue(owners.knows("engine"))
        owners.stop("engine")
        assertNull(owners.shown)
    }

    @Test
    fun `an engine that does not answer takes what it showed along`() {
        owners.add("engine", window = false)
        owners.show("engine", "downloading 99 %")
        owners.add("window", window = true)
        assertTrue(owners.remove("engine"))
        assertFalse(owners.remove("engine"))
        assertNull(owners.shown)
    }

    @Test
    fun `with a window open the engine plans and says nothing`() {
        owners.add("engine", window = false)
        owners.show("engine", "downloading 40 %")
        owners.add("window", window = true)
        assertFalse(owners.decides("engine"))
        assertTrue(owners.decides("window"))
        owners.show("window", "downloading 41 %")
        assertEquals("downloading 41 %", owners.shown)
        assertFalse(owners.decides("nobody"))
    }
}
