package com.bostrot.weft.sms

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.provider.Telephony
import android.telephony.PhoneNumberUtils
import android.telephony.TelephonyManager
import android.util.Log
import com.bostrot.weft.R
import java.util.Locale

/// The system SMS/MMS provider, read and written. The MMS half of it is
/// [MmsStore].
///
/// Weft keeps no SMS database of its own, and that is not a shortcut. The
/// default SMS app is the *only* app on the device that writes to
/// `content://sms` — every other messaging app, every backup tool and whatever
/// the user switches to next reads what this object wrote. A default app that
/// kept its messages privately would make the user's SMS history vanish for the
/// rest of the phone, and the loss would only surface the day they switched
/// away.
///
/// Everything here is a `ContentResolver` call and a cursor turned into a map.
/// No decisions: whether an address is a person, what a body costs to send and
/// how a row's type and status become a delivery state all live in
/// `packages/weft_sms`, in pure Dart, tested without a device. The map keys
/// below are that package's field names and are the whole contract between the
/// two sides — `sms_platform.dart` decodes them into `SmsMessage`/`SmsThread`.
object SmsProvider {
    private const val TAG = "WeftSms"

    /// How many rows a read returns unless the caller says otherwise.
    ///
    /// A thread with ten years of messages exists, and the whole of it does not
    /// need to cross a method channel to draw a screenful.
    const val DEFAULT_LIMIT = 200

    /// `content://mms-sms/canonical-addresses` — the numbers a thread's
    /// `recipient_ids` point into. Not exposed as a constant by `Telephony`.
    private val CANONICAL_ADDRESSES: Uri = Uri.parse("content://mms-sms/canonical-addresses")

    // --- Reads -------------------------------------------------------------

    /// Conversations, most recently active first.
    ///
    /// Read from the `simple=true` view of `content://mms-sms/conversations`,
    /// which unifies SMS and MMS into one row per thread — the alternative is
    /// two queries and a merge that gets the ordering wrong whenever a thread's
    /// last message is an MMS.
    fun threads(context: Context, limit: Int = DEFAULT_LIMIT): List<Map<String, Any?>> {
        val uri = Telephony.Threads.CONTENT_URI.buildUpon()
            .appendQueryParameter("simple", "true")
            .build()
        val addresses = canonicalAddresses(context)
        val unread = unreadCounts(context)
        val region = deviceRegion(context)
        val threads = mutableListOf<Map<String, Any?>>()

        query(
            context,
            uri,
            null,
            null,
            null,
            "${Telephony.Threads.DATE} DESC",
        )?.use { cursor ->
            while (cursor.moveToNext() && threads.size < limit) {
                val id = cursor.longOrNull(Telephony.Threads._ID) ?: continue
                val recipients = cursor.stringOrNull(Telephony.Threads.RECIPIENT_IDS)
                    ?.trim()
                    ?.split(" ")
                    ?.mapNotNull { addresses[it] }
                    ?.map { if (it == MmsStore.WITHHELD) context.getString(R.string.sms_unknown_sender) else it }
                    ?: emptyList()
                val snippet = cursor.stringOrNull(Telephony.Threads.SNIPPET)
                threads += mapOf(
                    "id" to id.toString(),
                    "addresses" to recipients,
                    "e164" to e164Of(recipients, region),
                    "snippet" to snippet?.let {
                        MmsText.fromStore(it, cursor.intOrNull(Telephony.Threads.SNIPPET_CHARSET))
                    },
                    // The provider has no words for a picture. The message
                    // itself then, so the inbox can say what it is.
                    "last" to if (snippet.isNullOrBlank()) {
                        eachRow { messages(context, id.toString(), 1).lastOrNull() }
                    } else {
                        null
                    },
                    "unreadCount" to (unread[id.toString()] ?: 0),
                    "lastMessageAt" to cursor.longOrNull(Telephony.Threads.DATE),
                    // The provider has no archive column in the simple view;
                    // archiving is Weft's own state, kept where the rest of a
                    // chat's local state is.
                    "archived" to false,
                )
            }
        }
        return threads
    }

    /// [read]'s row, or null when it cannot be read: one broken row must not
    /// cost the list it is in.
    internal inline fun <T> eachRow(read: () -> T?): T? = try {
        read()
    } catch (e: RuntimeException) {
        Log.w(TAG, "a message could not be read: ${e.javaClass.simpleName}")
        null
    }

    /// Every message in [threadId], oldest first, SMS and MMS interleaved.
    fun messages(
        context: Context,
        threadId: String,
        limit: Int = DEFAULT_LIMIT,
    ): List<Map<String, Any?>> {
        val rows = mutableListOf<Map<String, Any?>>()
        rows += smsRows(context, threadId, limit)
        rows += MmsStore.rows(context, threadId, limit)
        rows.sortBy { it["timestamp"] as? Long ?: 0L }
        // Trimmed from the *front*: when a thread has more messages than the
        // limit, the wanted end is the recent one.
        return if (rows.size > limit) rows.subList(rows.size - limit, rows.size) else rows
    }

    /// The one message at [uri], or null if it has been deleted since.
    ///
    /// What a send hands back, so the row Dart shows is the row the provider
    /// actually stored rather than a hopeful reconstruction of it.
    fun messageAt(context: Context, uri: Uri): Map<String, Any?>? {
        return query(context, uri, null, null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) smsRow(cursor) else null
        }
    }

    // --- Writes ------------------------------------------------------------

    /// Stores a received message, returning its row.
    ///
    /// The obligation the role carries. Called from [SmsReceiver] before
    /// anything else happens, because Flutter may not be running and a message
    /// that reached the device must survive that.
    ///
    /// Always a new row. Looking like one that is there is no reason not to:
    /// what is a repeat is [SmsArrivals]' to say.
    ///
    /// Null when the provider would not take it; [SmsUnstored] keeps it then.
    fun writeInbox(context: Context, message: IncomingSms): Map<String, Any?>? {
        val uri = insert(
            context,
            Telephony.Sms.Inbox.CONTENT_URI,
            message.address,
            message.body,
            message.sentAtMs,
            Telephony.Sms.MESSAGE_TYPE_INBOX,
            read = false,
            subscriptionId = message.subscriptionId,
        ) ?: return null
        return messageAt(context, uri)
    }

    /// How many texts like [message] are stored; see [inboxSearch].
    fun inboxCopies(context: Context, message: IncomingSms): Int =
        inboxCopies(context, message) { it.count } ?: 0

    /// The newest of them.
    fun inboxCopy(context: Context, message: IncomingSms): Map<String, Any?>? =
        inboxCopies(context, message) { if (it.moveToFirst()) smsRow(it) else null }

    private fun <T> inboxCopies(
        context: Context,
        message: IncomingSms,
        read: (Cursor) -> T?,
    ): T? {
        val (where, values) = inboxSearch(message)
        return query(
            context,
            Telephony.Sms.Inbox.CONTENT_URI,
            null,
            where,
            values.toTypedArray(),
            "${Telephony.Sms._ID} DESC",
        )?.use(read)
    }

    /// The received messages of [threadId] nobody has read or put away, oldest
    /// first: what its notification shows. At most the newest [limit].
    fun unseen(context: Context, threadId: String, limit: Int): List<Map<String, Any?>> {
        val rows = mutableListOf<Map<String, Any?>>()
        query(
            context,
            Telephony.Sms.Inbox.CONTENT_URI,
            null,
            "${Telephony.Sms.THREAD_ID} = ? AND ${Telephony.Sms.READ} = 0 AND ${Telephony.Sms.SEEN} = 0",
            arrayOf(threadId),
            "${Telephony.Sms.DATE} DESC LIMIT $limit",
        )?.use { cursor ->
            while (cursor.moveToNext()) rows += smsRow(cursor)
        }
        rows += MmsStore.unseen(context, threadId, limit)
        rows.sortBy { it["timestamp"] as? Long ?: 0L }
        return rows.takeLast(limit)
    }

    /// The thread texts from [address] are in, or null when there is none yet.
    fun threadOf(context: Context, address: String): String? = query(
        context,
        Telephony.Sms.CONTENT_URI,
        arrayOf(Telephony.Sms.THREAD_ID),
        "${Telephony.Sms.ADDRESS} = ?",
        arrayOf(address),
        "${Telephony.Sms.DATE} DESC LIMIT 1",
    )?.use { if (it.moveToFirst()) it.longOrNull(Telephony.Sms.THREAD_ID)?.toString() else null }

    /// The thread texts to [address] belong in, made when there is none.
    fun threadFor(context: Context, address: String): String? = try {
        Telephony.Threads.getOrCreateThreadId(context, address).toString()
    } catch (e: Exception) {
        null
    }

    /// The SIM card (subscription id) the last text from [address] came in on,
    /// or null when there is none or the phone did not note it.
    ///
    /// By thread, not by [address]: the store knows "0170 …" and "+49 170 …" as
    /// one conversation.
    fun lastReceivedOn(context: Context, address: String): Int? = try {
        val thread = Telephony.Threads.getOrCreateThreadId(context, address)
        query(
            context,
            Telephony.Sms.Inbox.CONTENT_URI,
            arrayOf(Telephony.Sms.SUBSCRIPTION_ID),
            "${Telephony.Sms.THREAD_ID} = ?",
            arrayOf(thread.toString()),
            "${Telephony.Sms.DATE} DESC LIMIT 1",
        )?.use { if (it.moveToFirst()) it.intOrNull(Telephony.Sms.SUBSCRIPTION_ID) else null }
    } catch (e: Exception) {
        null
    }

    /// How many received messages of [threadId] are unread.
    fun unreadIn(context: Context, threadId: String): Int = (query(
        context,
        Telephony.Sms.Inbox.CONTENT_URI,
        arrayOf(Telephony.Sms._ID),
        "${Telephony.Sms.THREAD_ID} = ? AND ${Telephony.Sms.READ} = 0",
        arrayOf(threadId),
        null,
    )?.use { it.count } ?: 0) + (MmsStore.unread(context, threadId)[threadId] ?: 0)

    /// Notes that the notification for [threadId] was put away: still unread,
    /// but the next message does not bring these back into the shade.
    fun markThreadSeen(context: Context, threadId: String) {
        val values = ContentValues().apply { put(Telephony.Sms.SEEN, 1) }
        try {
            context.contentResolver.update(
                Telephony.Sms.CONTENT_URI,
                values,
                "${Telephony.Sms.THREAD_ID} = ? AND ${Telephony.Sms.SEEN} = 0",
                arrayOf(threadId),
            )
        } catch (e: Exception) {
            Log.w(TAG, "could not mark a thread seen: ${e.javaClass.simpleName}")
        }
        MmsStore.mark(context, threadId, values, "${Telephony.Mms.SEEN} = 0")
    }

    /// Stores a message of the user's, returning the row's URI. [type] is the
    /// outbox, or failed for one that is not sent at all.
    ///
    /// The outbox, not the sent folder, and the difference is visible to the
    /// user: `MESSAGE_TYPE_OUTBOX` is what `smsDeliveryState` reads as
    /// [DeliveryState.sending]. The row is moved to `MESSAGE_TYPE_SENT` by
    /// [SmsStatusReceiver] when the radio confirms it left, and to
    /// `MESSAGE_TYPE_FAILED` when it did not — so a message that never made it
    /// off the device cannot sit in the thread wearing a tick.
    ///
    /// A URI rather than a row because the caller's next move is to update it.
    fun writeOwn(
        context: Context,
        address: String,
        body: String,
        timestampMs: Long,
        type: Int,
        subscriptionId: Int? = null,
    ): Uri? = insert(
        context,
        Telephony.Sms.CONTENT_URI,
        address,
        body,
        timestampMs,
        type,
        read = true,
        subscriptionId = subscriptionId,
    )

    /// Moves the message at [uri] into another box — sent, or failed.
    fun updateType(context: Context, uri: Uri, type: Int): Boolean {
        val values = ContentValues().apply { put(Telephony.Sms.TYPE, type) }
        return try {
            context.contentResolver.update(uri, values, null, null) > 0
        } catch (e: Exception) {
            Log.w(TAG, "could not move $uri to type $type", e)
            false
        }
    }

    /// Records what a delivery report said about the message at [uri].
    ///
    /// [status] is a `Telephony.Sms.STATUS_*` value; `smsDeliveryState` in
    /// `weft_sms` is what turns it into ticks.
    fun updateStatus(context: Context, uri: Uri, status: Int, failed: Boolean = false): Boolean {
        val values = ContentValues().apply {
            put(Telephony.Sms.STATUS, status)
            if (failed) put(Telephony.Sms.TYPE, Telephony.Sms.MESSAGE_TYPE_FAILED)
        }
        return try {
            context.contentResolver.update(uri, values, null, null) > 0
        } catch (e: Exception) {
            Log.w(TAG, "could not update status for $uri", e)
            false
        }
    }

    /// The failed text with the number [id], or null: it went out after all,
    /// or was deleted since.
    fun failedMessage(context: Context, id: Long): Map<String, Any?>? =
        messageAt(context, messageUri(id))?.takeIf(SmsSender::hasFailed)

    fun messageUri(id: Long): Uri = ContentUris.withAppendedId(Telephony.Sms.CONTENT_URI, id)

    /// Deletes the text with the number [id] for good.
    fun delete(context: Context, id: Long): Boolean = try {
        context.contentResolver.delete(messageUri(id), null, null) > 0
    } catch (e: Exception) {
        Log.w(TAG, "could not delete a message: ${e.javaClass.simpleName}")
        false
    }

    /// Marks every message in [threadId] read, returning how many changed.
    ///
    /// Provider state, not Weft's: the unread badge in the *system* — and in
    /// whatever SMS app the user opens next — is this column.
    fun markThreadRead(context: Context, threadId: String): Int {
        val values = ContentValues().apply {
            put(Telephony.Sms.READ, 1)
            put(Telephony.Sms.SEEN, 1)
        }
        val pictures = MmsStore.mark(context, threadId, values, "${Telephony.Mms.READ} = 0")
        return pictures + try {
            context.contentResolver.update(
                Telephony.Sms.CONTENT_URI,
                values,
                "${Telephony.Sms.THREAD_ID} = ? AND ${Telephony.Sms.READ} = 0",
                arrayOf(threadId),
            )
        } catch (e: Exception) {
            Log.w(TAG, "could not mark thread $threadId read", e)
            0
        }
    }

    // --- Internals ---------------------------------------------------------

    private fun insert(
        context: Context,
        target: Uri,
        address: String,
        body: String,
        timestampMs: Long,
        type: Int,
        read: Boolean,
        subscriptionId: Int?,
    ): Uri? {
        val values = ContentValues().apply {
            put(Telephony.Sms.ADDRESS, address)
            put(Telephony.Sms.BODY, body)
            put(Telephony.Sms.DATE, timestampMs)
            put(Telephony.Sms.DATE_SENT, timestampMs)
            put(Telephony.Sms.TYPE, type)
            put(Telephony.Sms.READ, if (read) 1 else 0)
            put(Telephony.Sms.SEEN, if (read) 1 else 0)
            subscriptionId?.let { put(Telephony.Sms.SUBSCRIPTION_ID, it) }
        }
        return try {
            context.contentResolver.insert(target, values)
        } catch (e: Exception) {
            // Not fatal and not silent: this is what happens when Weft has lost
            // the role between the broadcast and the write, and the message is
            // still worth showing even if it could not be stored.
            Log.w(TAG, "could not write to $target", e)
            null
        }
    }

    /// The country national-format numbers on this phone were dialled in.
    ///
    /// The SIM's first, because that is the network the number was typed for;
    /// then the network the phone is on; then the locale, which is a guess
    /// but only ever used to *format* a number, never to merge one.
    private fun deviceRegion(context: Context): String? {
        val telephony = context.getSystemService(TelephonyManager::class.java)
        return listOfNotNull(
            telephony?.simCountryIso,
            telephony?.networkCountryIso,
            Locale.getDefault().country,
        ).firstOrNull { it.isNotBlank() }?.uppercase(Locale.ROOT)
    }

    /// Each address Android's libphonenumber can read as a full number, in
    /// E.164. Alphanumeric senders and short codes are left out.
    private fun e164Of(addresses: List<String>, region: String?): Map<String, String> {
        if (region == null) return emptyMap()
        val out = mutableMapOf<String, String>()
        for (address in addresses) {
            val digits = address.count { it.isDigit() }
            if (digits < 7) continue
            val e164 = try {
                PhoneNumberUtils.formatNumberToE164(address, region)
            } catch (error: RuntimeException) {
                null
            }
            if (e164 != null) out[address] = e164
        }
        return out
    }

    /// `canonical_address._id` → the number it holds.
    ///
    /// A thread stores `recipient_ids`, not addresses — space-separated keys
    /// into this table. One query builds the whole map because the alternative
    /// is a query per participant per thread.
    private fun canonicalAddresses(context: Context): Map<String, String> {
        val out = mutableMapOf<String, String>()
        query(context, CANONICAL_ADDRESSES, null, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                val id = cursor.stringOrNull("_id") ?: continue
                val address = cursor.stringOrNull("address") ?: continue
                if (address.isNotBlank()) out[id] = address
            }
        }
        return out
    }

    /// thread id → how many received messages in it are unread.
    ///
    /// One query over the unread rows, counted here. The simple conversations
    /// view carries a `read` *flag*, which cannot say "four unread" — and a
    /// per-thread count query would be one round trip per row on screen.
    private fun unreadCounts(context: Context): Map<String, Int> {
        val out = MmsStore.unread(context).toMutableMap()
        query(
            context,
            Telephony.Sms.CONTENT_URI,
            arrayOf(Telephony.Sms.THREAD_ID),
            "${Telephony.Sms.READ} = 0 AND ${Telephony.Sms.TYPE} = ?",
            arrayOf(Telephony.Sms.MESSAGE_TYPE_INBOX.toString()),
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                val id = cursor.longOrNull(Telephony.Sms.THREAD_ID)?.toString() ?: continue
                out[id] = (out[id] ?: 0) + 1
            }
        }
        return out
    }

    private fun smsRows(context: Context, threadId: String, limit: Int): List<Map<String, Any?>> {
        val rows = mutableListOf<Map<String, Any?>>()
        query(
            context,
            Telephony.Sms.CONTENT_URI,
            null,
            "${Telephony.Sms.THREAD_ID} = ?",
            arrayOf(threadId),
            "${Telephony.Sms.DATE} DESC LIMIT $limit",
        )?.use { cursor ->
            while (cursor.moveToNext()) rows += smsRow(cursor)
        }
        return rows
    }

    private fun smsRow(cursor: Cursor): Map<String, Any?> = mapOf(
        "id" to (cursor.longOrNull(Telephony.Sms._ID)?.toString() ?: ""),
        "threadId" to (cursor.longOrNull(Telephony.Sms.THREAD_ID)?.toString() ?: ""),
        "address" to (cursor.stringOrNull(Telephony.Sms.ADDRESS) ?: ""),
        "body" to (cursor.stringOrNull(Telephony.Sms.BODY) ?: ""),
        "subject" to cursor.stringOrNull(Telephony.Sms.SUBJECT),
        "timestamp" to (cursor.longOrNull(Telephony.Sms.DATE) ?: 0L),
        "type" to (cursor.intOrNull(Telephony.Sms.TYPE) ?: Telephony.Sms.MESSAGE_TYPE_INBOX),
        // -1, not 0: `STATUS_NONE` is "no delivery report was asked for", and
        // 0 is `STATUS_COMPLETE`, i.e. "it was delivered". A missing column
        // must not become a tick nobody earned.
        "status" to (cursor.intOrNull(Telephony.Sms.STATUS) ?: Telephony.Sms.STATUS_NONE),
        "read" to ((cursor.intOrNull(Telephony.Sms.READ) ?: 0) != 0),
        "subscriptionId" to cursor.intOrNull(Telephony.Sms.SUBSCRIPTION_ID),
    )

    /// Every read goes through here so that one missing permission is an empty
    /// list rather than a crash.
    ///
    /// Weft is expected to run without the role — the SMS network is then
    /// simply absent — and the transition into and out of it is not atomic from
    /// this side: a read can be in flight when the user hands the role to
    /// another app, and the `SecurityException` that follows is a normal event,
    /// not a bug.
    internal fun query(
        context: Context,
        uri: Uri,
        projection: Array<String>?,
        selection: String?,
        selectionArgs: Array<String>?,
        sortOrder: String?,
    ): Cursor? = try {
        context.contentResolver.query(uri, projection, selection, selectionArgs, sortOrder)
    } catch (e: SecurityException) {
        Log.i(TAG, "no permission to read $uri")
        null
    } catch (e: Exception) {
        Log.w(TAG, "could not read $uri", e)
        null
    }

    internal fun Cursor.stringOrNull(column: String): String? {
        val index = getColumnIndex(column)
        return if (index < 0 || isNull(index)) null else getString(index)
    }

    internal fun Cursor.longOrNull(column: String): Long? {
        val index = getColumnIndex(column)
        return if (index < 0 || isNull(index)) null else getLong(index)
    }

    internal fun Cursor.intOrNull(column: String): Int? {
        val index = getColumnIndex(column)
        return if (index < 0 || isNull(index)) null else getInt(index)
    }
}
