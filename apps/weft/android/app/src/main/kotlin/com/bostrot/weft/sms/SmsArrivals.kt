package com.bostrot.weft.sms

import android.content.Context
import java.security.MessageDigest

/// Tells a text the phone hands over a second time from a second text with the
/// same words.
///
/// The phone repeats a text when it went down before the first delivery was
/// acknowledged. Sender, words, SIM card and the network's time are then the
/// same, but so they are for two quick "ok" within one second, and Android
/// gives an app nothing else to go by. So a note is made before a text is taken
/// in and removed after: only a text whose note is still there can be a repeat.
///
/// Where the two cannot be told apart, the text is stored. One shown twice is
/// better than one lost.
object SmsArrivals {
    /// Where the notes are kept: for each text the number of copies there were
    /// before it was taken in.
    interface Notes {
        operator fun get(key: String): Int?
        operator fun set(key: String, copies: Int)
        fun remove(key: String)
    }

    /// Runs [store] for one delivery of [message], telling it whether the text
    /// is already there from a delivery that was cut off, and how many like it
    /// there are.
    fun take(
        notes: Notes,
        message: IncomingSms,
        copies: () -> Int,
        store: (repeated: Boolean, copies: Int) -> Unit,
    ) {
        val key = keyOf(message)
        val before = notes[key]
        val now = copies()
        // A note without a new copy: cut off before the text was stored.
        val repeated = before != null && now > before
        if (!repeated) notes[key] = now
        try {
            store(repeated, now)
        } finally {
            notes.remove(key)
        }
    }

    /// A digest: the note must not be another copy of what was written.
    private fun keyOf(message: IncomingSms): String = MessageDigest.getInstance("SHA-256")
        .digest(
            listOf(message.subscriptionId, message.sentAtMs, message.address, message.body)
                .joinToString("\n").toByteArray(),
        )
        .joinToString("") { "%02x".format(it) }

    fun notes(context: Context): Notes {
        val prefs = context.getSharedPreferences("weft_sms_arrivals", Context.MODE_PRIVATE)
        return object : Notes {
            override fun get(key: String) = prefs.getInt(key, -1).takeIf { it >= 0 }

            // `commit`: the note is for the case that the phone goes down now.
            override fun set(key: String, copies: Int) {
                prefs.edit().putInt(key, copies).commit()
            }

            override fun remove(key: String) {
                prefs.edit().remove(key).commit()
            }
        }
    }
}
