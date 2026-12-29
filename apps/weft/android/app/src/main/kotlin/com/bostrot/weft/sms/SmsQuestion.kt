package com.bostrot.weft.sms

/// Holds texts back while Android asks the user a question that decides whether
/// they can go out, so that none is refused behind the open question.
///
/// Main thread only, like the channel the texts come from.
class SmsQuestion(
    private val isOpen: () -> Boolean,
    /// Puts the question; false when there is no screen to put it on.
    private val ask: () -> Boolean,
) {
    private val waiting = mutableListOf<() -> Unit>()

    /// Runs [send] now, or after the answer. After it means after a "no" too:
    /// saying why a text cannot go out is up to [send].
    fun before(send: () -> Unit) {
        if (waiting.isEmpty() && (!isOpen() || !ask())) return send()
        waiting += send
    }

    fun answered() {
        val sends = waiting.toList()
        waiting.clear()
        sends.forEach { it() }
    }
}
