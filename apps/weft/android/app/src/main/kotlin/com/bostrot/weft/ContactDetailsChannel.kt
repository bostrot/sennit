package com.bostrot.weft

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.provider.ContactsContract.CommonDataKinds.Event
import android.provider.ContactsContract.Data
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

/// `com.bostrot.weft/contact_details`: the rows of the address book the
/// contacts plugin leaves out, by contact id.
///
/// `birthdays` are the dates as written: the plugin reads two forms of them
/// and drops the rest. `telegram` are the account ids Telegram files under
/// its contacts, which say whose chat one is without a number. Read here and
/// handed to Dart, nowhere else.
object ContactDetailsChannel {
    private const val NAME = "com.bostrot.weft/contact_details"
    private const val TELEGRAM = "vnd.android.cursor.item/vnd.org.telegram.messenger.android.profile"

    fun register(context: Context, engine: FlutterEngine) {
        val app = context.applicationContext
        val main = Handler(Looper.getMainLooper())
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            if (call.method != "read") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            thread(name = "contact-details") {
                val rows = try {
                    read(app)
                } catch (e: Exception) {
                    emptyMap()
                }
                main.post { result.success(rows) }
            }
        }
    }

    private fun read(context: Context): Map<String, Map<String, List<String>>> {
        if (context.checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
            return emptyMap()
        }
        val birthdays = HashMap<String, MutableList<String>>()
        val telegram = HashMap<String, MutableList<String>>()
        context.contentResolver.query(
            Data.CONTENT_URI,
            arrayOf(Data.CONTACT_ID, Data.MIMETYPE, Data.DATA1),
            "(${Data.MIMETYPE} = ? AND ${Event.TYPE} = ?) OR ${Data.MIMETYPE} = ?",
            arrayOf(Event.CONTENT_ITEM_TYPE, Event.TYPE_BIRTHDAY.toString(), TELEGRAM),
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                val contact = cursor.getString(0) ?: continue
                val value = cursor.getString(2)?.takeIf { it.isNotBlank() } ?: continue
                val rows = if (cursor.getString(1) == TELEGRAM) telegram else birthdays
                rows.getOrPut(contact) { ArrayList() } += value
            }
        }
        return mapOf("birthdays" to birthdays, "telegram" to telegram)
    }
}
