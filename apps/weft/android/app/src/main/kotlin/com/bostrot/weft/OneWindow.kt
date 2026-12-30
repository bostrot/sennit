package com.bostrot.weft

/// The windows of Sennit that are open, of which only one may stay.
///
/// Every window has an engine and a Matrix client of its own, and two clients
/// must never have the same database open. Android opens a second window all
/// the same: something shared from another app goes into that app's task, and a
/// tap on a notification goes on top of a file picker or a sign-in page. So a
/// window that finds another one hands on what it was opened with and closes
/// before its engine runs, and one that finds the last one still closing waits
/// for it ([whenAlone]).
///
/// Main thread only.
class OneWindow<W : Any> {
    enum class Place {
        STAY,

        /// Close, and hand on what this window was opened with.
        HAND_ON,

        /// Close; what was in front before is what the user wants back.
        CLOSE,
    }

    private val open = LinkedHashSet<W>()
    private val waiting = LinkedHashMap<W, MutableList<() -> Unit>>()

    val all: List<W> get() = open.toList()

    /// What becomes of a window that is just being made.
    ///
    /// [isRoot] is false in another app's task and on top of something in
    /// Sennit's own. [other] is a window that is open and not closing,
    /// [sameTask] whether it is further down in the same task, and [plain]
    /// whether this one was opened with nothing but "show Sennit".
    ///
    /// At the bottom of a task with another window in it, this one takes that
    /// one's place: the task was cleared for it, and the other is about to go.
    fun placeFor(isRoot: Boolean, other: Boolean, sameTask: Boolean, plain: Boolean): Place =
        when {
            isRoot && sameTask -> Place.STAY
            other && sameTask && plain -> Place.CLOSE
            other || !isRoot -> Place.HAND_ON
            else -> Place.STAY
        }

    fun opened(window: W) {
        open.add(window)
    }

    /// Called once the engine of [window] is gone.
    fun closed(window: W) {
        open.remove(window)
        waiting.remove(window)
        val left = open.singleOrNull() ?: return
        waiting.remove(left)?.forEach { it() }
    }

    /// Runs [then] once no window but [window] is open, now if that is so.
    fun whenAlone(window: W, then: () -> Unit) {
        if (open.all { it == window }) then() else waiting.getOrPut(window) { mutableListOf() }.add(then)
    }

    /// What a window that leaves can do with what it was opened with.
    interface Way {
        /// Ends the leaving window.
        fun leave()

        /// Hands it to the window that stays, or only shows that one. False
        /// when that window cannot be reached.
        fun toOther(): Boolean

        /// Opens Sennit with it, in a task of its own.
        fun anew()
    }

    companion object {
        /// In what order. While the leaving window is on top of the task it
        /// hands over to ([sameTask]), Android gives the call, link or share
        /// back to it, so it leaves first. In any other task it leaves last:
        /// without a window in front Android takes Sennit for an app in the
        /// background and drops what it starts, without an error.
        fun handOn(way: Way, sameTask: Boolean) {
            if (sameTask) way.leave()
            if (!way.toOther()) way.anew()
            if (!sameTask) way.leave()
        }
    }
}
