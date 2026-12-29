package com.bostrot.weft.sms

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.provider.Telephony
import android.widget.Toast
import com.bostrot.weft.R

/// Says that a text goes out through another SIM card than the one its
/// conversation came in on, because that one is not in the phone any more: the
/// other side may see another number.
///
/// A toast, because the answer may be written in the chat, in a notification
/// or on the call screen, and only a toast is seen in all three. Once per
/// conversation and card, not with every text.
object SmsOtherCard {
    private const val PREFS = "weft_sms_other_card"

    fun say(context: Context, address: String, gone: Int) {
        val said = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        // By thread, however the number is written.
        val chat = try {
            Telephony.Threads.getOrCreateThreadId(context, address).toString()
        } catch (e: Exception) {
            address
        }
        if (!isNews(said.getInt(chat, NONE), gone)) return
        said.edit().putInt(chat, gone).apply()
        val app = context.applicationContext
        Handler(Looper.getMainLooper()).post {
            Toast.makeText(app, R.string.sms_other_card, Toast.LENGTH_LONG).show()
        }
    }

    /// Whether [gone] was not said yet in a conversation that last heard [said].
    fun isNews(said: Int, gone: Int): Boolean = said != gone

    private const val NONE = -1
}
