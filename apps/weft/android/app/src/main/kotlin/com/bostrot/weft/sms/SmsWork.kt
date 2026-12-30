package com.bostrot.weft.sms

import android.content.BroadcastReceiver
import android.util.Log
import java.util.concurrent.Executors

/// The one thread SMS work runs on, so two texts arriving together are stored,
/// shown and reported one after the other.
object SmsWork {
    private val executor = Executors.newSingleThreadExecutor { Thread(it, "weft-sms") }

    fun run(work: () -> Unit) {
        executor.execute {
            try {
                work()
            } catch (e: Exception) {
                Log.w("WeftSms", "sms work failed: ${e.javaClass.simpleName}")
            }
        }
    }

    /// Runs [work] and holds [receiver]'s broadcast open until it is done:
    /// without that the process may be frozen as soon as `onReceive` returns.
    fun run(receiver: BroadcastReceiver, work: () -> Unit) {
        // Null when the broadcast is delivered without one, as in a test.
        val pending: BroadcastReceiver.PendingResult? = receiver.goAsync()
        run {
            try {
                work()
            } finally {
                pending?.finish()
            }
        }
    }
}
