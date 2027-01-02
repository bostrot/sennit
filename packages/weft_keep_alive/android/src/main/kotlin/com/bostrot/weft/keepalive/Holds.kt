package com.bostrot.weft.keepalive

/// Who holds the process up, and whether Android lets them.
///
/// Knows nothing of Android, so its rules can be tested without a device.
/// Main thread only, as Flutter's channels are.
internal class Holds<N : Any> {
    /// The service, as far as this is concerned.
    interface Host<N> {
        /// Puts it into the foreground. False when Android refused.
        fun toForeground(notice: N): Boolean

        fun end()
    }

    /// The one in the foreground, or null.
    private var host: Host<N>? = null
    private val notices = LinkedHashMap<String, N>()
    private val asking = mutableListOf<(Boolean) -> Unit>()

    /// [answered] gets whether the process is kept running. [launch] asks
    /// Android for the service, false when that was refused already.
    fun start(token: String, notice: N, answered: (Boolean) -> Unit, launch: () -> Boolean) {
        notices[token] = notice
        asking += answered
        if (!launch()) answer(host != null)
    }

    /// The last one to stop ends the service.
    fun stop(token: String) {
        if (notices.remove(token) == null || notices.isNotEmpty()) return
        host?.let(::end)
    }

    /// [service] is up, or was asked for again.
    fun started(service: Host<N>) {
        val notice = notices.values.lastOrNull()
        if (notice == null) {
            // Over before the service was up.
            answer(false)
            end(service)
            return
        }
        // Refused now, what an earlier hold started goes on.
        val running = host === service
        val kept = service.toForeground(notice) || running
        if (kept) host = service
        answer(kept)
        if (!kept) end(service)
    }

    /// Android ends the time of [service]. Staying would end the app.
    fun timeOver(service: Host<N>) {
        notices.clear()
        end(service)
    }

    fun destroyed(service: Host<N>) {
        if (host === service) host = null
    }

    private fun end(service: Host<N>) {
        destroyed(service)
        service.end()
    }

    private fun answer(kept: Boolean) {
        val asked = asking.toList()
        asking.clear()
        asked.forEach { it(kept) }
    }
}
