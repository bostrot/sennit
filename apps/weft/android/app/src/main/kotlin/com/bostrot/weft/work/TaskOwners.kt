package com.bostrot.weft.work

/// Who has long tasks, and what each of them wants shown.
///
/// Mostly one window of the app. There can be two, because sharing something
/// to Sennit from another app may open a second one, and there can be the
/// engine without a window ([LongTaskEngine]) that hands over to a window just
/// opened. Each speaks only for itself: what one ends or takes with it leaves
/// the others' tasks alone.
internal class TaskOwners<O : Any, S : Any> {
    private class Entry<S>(val window: Boolean, var status: S? = null)

    private val entries = LinkedHashMap<O, Entry<S>>()

    fun add(owner: O, window: Boolean) {
        entries[owner] = Entry(window)
    }

    /// False when it was gone already.
    fun remove(owner: O): Boolean = entries.remove(owner) != null

    fun knows(owner: O): Boolean = owner in entries

    /// Whether [owner] decides what is said and planned. The engine does not
    /// once a window is open, which looks after the downloads itself.
    fun decides(owner: O): Boolean =
        entries[owner]?.let { it.window || !windowOpen } ?: false

    fun show(owner: O, status: S) {
        entries[owner]?.status = status
    }

    fun stop(owner: O) {
        entries[owner]?.status = null
    }

    fun stopAll() = entries.values.forEach { it.status = null }

    fun statusOf(owner: O): S? = entries[owner]?.status

    val all: List<O> get() = entries.keys.toList()

    val statuses: List<S> get() = entries.values.mapNotNull { it.status }

    val windowOpen: Boolean get() = entries.values.any { it.window }

    /// Whose tasks the one notification is about: the window opened first
    /// that has any, else the engine.
    val shownBy: O?
        get() = entries.entries
            .filter { it.value.status != null }
            .let { busy -> busy.firstOrNull { it.value.window } ?: busy.firstOrNull() }
            ?.key

    val shown: S? get() = shownBy?.let(::statusOf)
}
