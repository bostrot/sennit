package com.bostrot.weft

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.provider.ContactsContract
import android.provider.ContactsContract.CommonDataKinds.Email
import android.provider.ContactsContract.CommonDataKinds.Im
import android.provider.ContactsContract.CommonDataKinds.Phone
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// `com.bostrot.weft/save_contact`: a person's details into the address book.
///
/// Both ways are the contacts app's own screens, opened by intent, so Sennit
/// needs no WRITE_CONTACTS: `createNew` opens its editor for a new contact,
/// `addToExisting` its picker, which then opens the picked contact's editor
/// with the new rows added. Nothing is saved until the person taps Save there.
object ContactSaveChannel {
    private const val NAME = "com.bostrot.weft/save_contact"

    fun register(activity: Activity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            val intent = when (call.method) {
                "createNew" -> Intent(ContactsContract.Intents.Insert.ACTION).apply {
                    type = ContactsContract.RawContacts.CONTENT_TYPE
                }
                "addToExisting" -> Intent(Intent.ACTION_INSERT_OR_EDIT).apply {
                    type = ContactsContract.Contacts.CONTENT_ITEM_TYPE
                }
                else -> {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
            }
            fill(intent, call.arguments as? Map<*, *> ?: emptyMap<String, Any>())
            try {
                activity.startActivity(intent)
                result.success(true)
            } catch (e: ActivityNotFoundException) {
                result.success(false)
            }
        }
    }

    private fun fill(intent: Intent, draft: Map<*, *>) {
        (draft["name"] as? String)?.takeIf { it.isNotBlank() }?.let {
            intent.putExtra(ContactsContract.Intents.Insert.NAME, it)
        }
        val rows = ArrayList<ContentValues>()
        for (number in (draft["phones"] as? List<*>).orEmpty().filterIsInstance<String>()) {
            rows += ContentValues().apply {
                put(ContactsContract.Data.MIMETYPE, Phone.CONTENT_ITEM_TYPE)
                put(Phone.NUMBER, number)
                put(Phone.TYPE, Phone.TYPE_MOBILE)
            }
        }
        for (address in (draft["emails"] as? List<*>).orEmpty().filterIsInstance<String>()) {
            rows += ContentValues().apply {
                put(ContactsContract.Data.MIMETYPE, Email.CONTENT_ITEM_TYPE)
                put(Email.ADDRESS, address)
                put(Email.TYPE, Email.TYPE_OTHER)
            }
        }
        // A username goes in as an IM address under the network's name, the
        // one place the contacts app keeps an account on a named service.
        for (map in (draft["profiles"] as? List<*>).orEmpty().filterIsInstance<Map<*, *>>()) {
            val username = map["username"] as? String ?: continue
            rows += ContentValues().apply {
                put(ContactsContract.Data.MIMETYPE, Im.CONTENT_ITEM_TYPE)
                put(Im.DATA, username)
                put(Im.TYPE, Im.TYPE_OTHER)
                @Suppress("DEPRECATION")
                put(Im.PROTOCOL, Im.PROTOCOL_CUSTOM)
                @Suppress("DEPRECATION")
                put(Im.CUSTOM_PROTOCOL, map["service"] as? String ?: "")
            }
        }
        intent.putParcelableArrayListExtra(ContactsContract.Intents.Insert.DATA, rows)
        // Back to Sennit after Save, instead of into the contacts app.
        intent.putExtra("finishActivityOnSaveCompleted", true)
    }
}
