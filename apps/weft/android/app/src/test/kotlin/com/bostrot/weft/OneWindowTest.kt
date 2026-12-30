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
