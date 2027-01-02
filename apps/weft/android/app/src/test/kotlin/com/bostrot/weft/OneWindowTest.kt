package com.bostrot.weft

import com.bostrot.weft.OneWindow.Place
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class OneWindowTest {
    private val windows = OneWindow<String>()

    private fun place(
        isRoot: Boolean = true,
        other: Boolean = false,
        sameTask: Boolean = false,
        plain: Boolean = false,
    ) = windows.placeFor(isRoot, other, sameTask, plain)

    @Test
    fun `the only window in its own task stays`() {
        assertEquals(Place.STAY, place())
        assertEquals(Place.STAY, place(plain = true))
    }

    @Test
    fun `a share in the other app's task is handed on, also as the first window`() {
        assertEquals(Place.HAND_ON, place(isRoot = false))
        assertEquals(Place.HAND_ON, place(isRoot = false, other = true))
    }

    @Test
    fun `a second task of Sennit's own closes`() {
        assertEquals(Place.HAND_ON, place(other = true))
        assertEquals(Place.HAND_ON, place(other = true, plain = true))
    }

    @Test
    fun `just opening Sennit leaves the page over it alone, a link does not`() {
        assertEquals(Place.CLOSE, place(isRoot = false, other = true, sameTask = true, plain = true))
        assertEquals(Place.HAND_ON, place(isRoot = false, other = true, sameTask = true))
    }

    @Test
    fun `one in a task that was cleared for it stays, and the old one goes`() {
        for (plain in listOf(true, false)) {
            assertEquals(Place.STAY, place(other = true, sameTask = true, plain = plain))
        }
    }

    /// Android's part in it: what is started in a task goes to the window on
    /// top of it, and what an app without a window in front starts to nobody.
    private class Task(vararg windows: String) : OneWindow.Way {
        val stack = windows.toMutableList()
        var inFront = { true }
        val arrived = mutableListOf<Pair<String, String>>()
        var there = true

        override fun leave() {
            stack.remove("leaving")
        }

        override fun toOther(): Boolean {
            if (there && inFront()) arrived += stack.last() to "share"
            return there
        }

        override fun anew() {
            if (inFront()) arrived += "new" to "share"
        }
    }

    @Test
    fun `what a window over a file picker was opened with arrives at the one that stays`() {
        val task = Task("open", "leaving")
        OneWindow.handOn(task, sameTask = true)
        assertEquals(listOf("open" to "share"), task.arrived)
        assertEquals(listOf("open"), task.stack)
    }

    /// A leaving window in the task of another app, with [there] a window of
    /// Sennit in one of its own.
    private fun fromAnotherApp(there: Boolean): List<Pair<String, String>> {
        var left = false
        val task = object : OneWindow.Way {
            val sennit = Task("open").also {
                it.there = there
                it.inFront = { !left }
            }

            override fun leave() {
                left = true
            }

            override fun toOther() = sennit.toOther()

            override fun anew() = sennit.anew()
        }
        OneWindow.handOn(task, sameTask = false)
        assertTrue(left)
        return task.sennit.arrived
    }

    @Test
    fun `a window in another app's task hands on before it leaves`() {
        assertEquals(listOf("open" to "share"), fromAnotherApp(there = true))
        assertEquals(listOf("new" to "share"), fromAnotherApp(there = false))
    }

    @Test
    fun `it opens a new window when the other is gone meanwhile`() {
        val task = Task("open", "leaving").apply { there = false }
        OneWindow.handOn(task, sameTask = true)
        assertEquals(listOf("new" to "share"), task.arrived)
    }

    @Test
    fun `a window waits until the last one is gone, and no longer`() {
        val opened = mutableListOf<String>()
        windows.opened("old")
        windows.opened("older")
        windows.opened("new")
        windows.whenAlone("new") { opened += "new" }
        windows.closed("older")
        assertTrue(opened.isEmpty())
        windows.closed("old")
        assertEquals(listOf("new"), opened)
        windows.whenAlone("new") { opened += "again" }
        assertEquals(listOf("new", "again"), opened)
    }

    @Test
    fun `one that closes while it waits never opens`() {
        val opened = mutableListOf<String>()
        windows.opened("old")
        windows.opened("new")
        windows.whenAlone("new") { opened += "new" }
        windows.closed("new")
        windows.closed("old")
        assertTrue(opened.isEmpty())
        windows.opened("next")
        windows.whenAlone("next") { opened += "next" }
        assertEquals(listOf("next"), opened)
    }
}
