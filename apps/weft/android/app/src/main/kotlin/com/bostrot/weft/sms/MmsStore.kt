package com.bostrot.weft.sms

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.provider.Telephony
import android.util.Log
import com.bostrot.weft.sms.SmsProvider.intOrNull
import com.bostrot.weft.sms.SmsProvider.longOrNull
import com.bostrot.weft.sms.SmsProvider.query
import com.bostrot.weft.sms.SmsProvider.stringOrNull

/// Picture and group messages in Android's message store, `content://mms`.
///
/// Beside [SmsProvider], and by the same rule: nothing is kept only in
/// Sennit. That includes the notice of a message that is not loaded yet. It is
/// stored as Android's own code stores it, a row of the type "notification"
/// with the address to fetch the message from, so it survives a restart and
/// is there for the next SMS app too.
object MmsStore {
    private const val TAG = "WeftSms"

    // `com.google.android.mms.pdu.PduHeaders`, which is closed to apps.
    private const val TYPE_SENT = 128
    const val TYPE_NOTICE = 130
    private const val TYPE_RECEIVED = 132
    private const val ADDRESS_FROM = 137

    /// The SMIL layout part every MMS carries, which is not an attachment.
    private const val SMIL = "application/smil"

    /// Rows that are messages. Delivery and read reports are rows as well.
    private const val MESSAGES = "(${Telephony.Mms.MESSAGE_TYPE} IS NULL OR " +
        "${Telephony.Mms.MESSAGE_TYPE} IN ($TYPE_SENT, $TYPE_NOTICE, $TYPE_RECEIVED))"

    private const val UNREAD = "${Telephony.Mms.MESSAGE_BOX} = ${Telephony.Mms.MESSAGE_BOX_INBOX} " +
        "AND ${Telephony.Mms.READ} = 0 AND $MESSAGES"

    /// Who a message with a withheld number is from, in the words Android's
    /// own SMS app stores: a conversation cannot be without an address.
    const val WITHHELD = "\u02BCUNKNOWN_SENDER!\u02BC"

    /// A notice is the same one when the carrier's number and address for it
    /// are. The number alone starts over on some carriers, so not for ever.
    private const val SAME_NOTICE_SECONDS = 30L * 24 * 60 * 60

    /// The end of the year 9999. The row may be another app's.
    private const val LAST_TIME = 253_402_300_799L

    // --- Reads -------------------------------------------------------------

    /// The newest [limit] messages of [threadId], newest first.
    fun rows(context: Context, threadId: String, limit: Int): List<Map<String, Any?>> =
        read(context, "${Telephony.Mms.THREAD_ID} = ? AND $MESSAGES", arrayOf(threadId), limit)

    /// The received messages of [threadId] nobody has read or put away, newest
    /// first.
    fun unseen(context: Context, threadId: String, limit: Int): List<Map<String, Any?>> = read(
        context,
        "${Telephony.Mms.THREAD_ID} = ? AND ${Telephony.Mms.SEEN} = 0 AND $UNREAD",
        arrayOf(threadId),
        limit,
    )

    /// The one message [id], or null when it is gone.
    fun row(context: Context, id: Long): Map<String, Any?>? =
        read(context, "${Telephony.Mms._ID} = ?", arrayOf(id.toString()), 1).firstOrNull()

    /// How many unread messages each thread has; only [threadId]'s when given.
    fun unread(context: Context, threadId: String? = null): Map<String, Int> {
        val out = mutableMapOf<String, Int>()
        query(
            context,
            Telephony.Mms.CONTENT_URI,
            arrayOf(Telephony.Mms.THREAD_ID),
            if (threadId == null) UNREAD else "$UNREAD AND ${Telephony.Mms.THREAD_ID} = ?",
            threadId?.let { arrayOf(it) },
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                val id = cursor.longOrNull(Telephony.Mms.THREAD_ID)?.toString() ?: continue
                out[id] = (out[id] ?: 0) + 1
            }
        }
        return out
    }

    private fun read(
        context: Context,
        selection: String,
        arguments: Array<String>,
        limit: Int,
    ): List<Map<String, Any?>> {
        val rows = mutableListOf<Map<String, Any?>>()
        query(
            context,
            Telephony.Mms.CONTENT_URI,
            null,
            selection,
            arguments,
            "${Telephony.Mms.DATE} DESC LIMIT $limit",
        )?.use { cursor ->
            while (cursor.moveToNext()) SmsProvider.eachRow { message(context, cursor) }?.let { rows += it }
        }
        return rows
    }

    /// One row with its text folded in and its first real part named.
    ///
    /// An MMS carries its text as a *part*, not a column, so a body read from
    /// the row alone is always empty.
    private fun message(context: Context, cursor: Cursor): Map<String, Any?>? {
        val id = cursor.longOrNull(Telephony.Mms._ID) ?: return null
        val threadId = cursor.longOrNull(Telephony.Mms.THREAD_ID)?.toString() ?: return null
        val box = cursor.intOrNull(Telephony.Mms.MESSAGE_BOX) ?: Telephony.Mms.MESSAGE_BOX_INBOX
        val notice = cursor.intOrNull(Telephony.Mms.MESSAGE_TYPE) == TYPE_NOTICE
        val parts = if (notice) Parts() else parts(context, id)
        val subject = cursor.stringOrNull(Telephony.Mms.SUBJECT)
            ?.let { MmsText.fromStore(it, cursor.intOrNull(Telephony.Mms.SUBJECT_CHARSET)) }
        val expiresAt = cursor.longOrNull(Telephony.Mms.EXPIRY)?.takeIf { notice && it in 1..LAST_TIME }
        return mapOf(
            "id" to "mms-$id",
            "threadId" to threadId,
            "address" to (sender(context, id) ?: ""),
            "body" to parts.text,
            "subject" to subject,
            // The one unit mismatch in the provider: `sms.date` is
            // milliseconds and `mms.date` is seconds. Interleaving the two
            // without this multiply sorts every MMS to 1970.
            "timestamp" to ((cursor.longOrNull(Telephony.Mms.DATE) ?: 0L) * 1000L),
            "type" to if (box == Telephony.Mms.MESSAGE_BOX_INBOX) {
                Telephony.Sms.MESSAGE_TYPE_INBOX
            } else {
                Telephony.Sms.MESSAGE_TYPE_SENT
            },
            "status" to Telephony.Sms.STATUS_NONE,
            "read" to ((cursor.intOrNull(Telephony.Mms.READ) ?: 0) != 0),
            "subscriptionId" to cursor.intOrNull(Telephony.Mms.SUBSCRIPTION_ID),
            "attachmentUri" to parts.attachmentUri,
            "attachmentMimeType" to parts.attachmentMimeType,
            "attachmentSizeBytes" to parts.attachmentSizeBytes,
            // Why there is nothing to show, so that no bubble is ever empty.
            "mms" to when {
                notice && isOver(expiresAt) -> "expired"
                notice -> "waiting"
                parts.isEmpty && subject.isNullOrBlank() -> "empty"
                else -> null
            },
            "mmsSizeBytes" to cursor.longOrNull(Telephony.Mms.MESSAGE_SIZE)?.takeIf { notice },
            "mmsExpiresAt" to expiresAt?.let { it * 1000L },
        )
    }

    private fun isOver(expiresAt: Long?) = expiresAt != null && expiresAt < now()

    private fun now() = System.currentTimeMillis() / 1000

    private class Parts(
        val text: String = "",
        val attachmentUri: String? = null,
        val attachmentMimeType: String? = null,
        val attachmentSizeBytes: Int? = null,
    ) {
        val isEmpty get() = text.isBlank() && attachmentUri == null
    }

    private fun parts(context: Context, messageId: Long): Parts {
        val text = StringBuilder()
        var attachmentUri: String? = null
        var attachmentMimeType: String? = null
        var attachmentSize: Int? = null

        query(
            context,
            Uri.parse("content://mms/part"),
            null,
            "mid = ?",
            arrayOf(messageId.toString()),
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                val partId = cursor.longOrNull("_id") ?: continue
                val type = cursor.stringOrNull("ct") ?: continue
                when {
                    type == "text/plain" -> {
                        val body = cursor.stringOrNull("text")
                        if (!body.isNullOrEmpty()) {
                            if (text.isNotEmpty()) text.append('\n')
                            text.append(body)
                        }
                    }
                    // SMIL is the layout, not content — a slideshow's timing,
                    // which no one wants rendered as an attachment.
                    type == SMIL -> Unit
                    attachmentUri == null -> {
                        attachmentUri = "content://mms/part/$partId"
                        attachmentMimeType = type
                        attachmentSize = partSize(context, partId)
                    }
                }
            }
        }
        return Parts(text.toString(), attachmentUri, attachmentMimeType, attachmentSize)
    }

    /// Bytes behind an MMS part, or null when the provider will not say.
    ///
    /// There is no size column: the length is the file descriptor's. Null is a
    /// normal answer and means "unknown", which is a different decision from
    /// "empty" everywhere it is read.
    private fun partSize(context: Context, partId: Long): Int? = try {
        context.contentResolver
            .openFileDescriptor(Uri.parse("content://mms/part/$partId"), "r")
            ?.use { it.statSize.coerceAtMost(Int.MAX_VALUE.toLong()).toInt() }
    } catch (e: Exception) {
        null
    }

    /// The number an MMS came from.
    ///
    /// The `addr` sub-table holds every party including this device; the type
    /// "from" is the one that is not us.
    private fun sender(context: Context, messageId: Long): String? = query(
        context,
        addresses(messageId),
        null,
        "type = ?",
        arrayOf(ADDRESS_FROM.toString()),
        null,
    )?.use { cursor ->
        if (!cursor.moveToFirst()) return@use null
        cursor.stringOrNull("address")
            ?.let { MmsText.fromStore(it, cursor.intOrNull("charset")) }
            ?.takeIf { it != WITHHELD }
    }

    private fun addresses(messageId: Long): Uri =
        ContentUris.withAppendedId(Telephony.Mms.CONTENT_URI, messageId)
            .buildUpon()
            .appendPath("addr")
            .build()

    // --- Writes ------------------------------------------------------------

    /// Stores [notice], returning its id; null when the store would not take
    /// it, and [MmsUnstored] keeps it then.
    ///
    /// One already there is not stored again: the phone and the carrier both
    /// hand a notice over a second time when the first was not acknowledged.
    fun writeNotice(context: Context, notice: MmsNotice, subscriptionId: Int?, receivedAt: Long): Long? {
        stored(context, notice, receivedAt)?.let { return it }
        val thread = threadOf(context, notice.sender) ?: return null
        val needed = ContentValues().apply {
            put(Telephony.Mms.THREAD_ID, thread)
            put(Telephony.Mms.DATE, receivedAt)
            put(Telephony.Mms.MESSAGE_BOX, Telephony.Mms.MESSAGE_BOX_INBOX)
            put(Telephony.Mms.READ, 0)
            put(Telephony.Mms.SEEN, 0)
            put(Telephony.Mms.MESSAGE_TYPE, TYPE_NOTICE)
            put(Telephony.Mms.MMS_VERSION, notice.version)
            put(Telephony.Mms.CONTENT_LOCATION, notice.location)
            put(Telephony.Mms.TRANSACTION_ID, notice.transactionId)
        }
        val all = ContentValues(needed).apply {
            subscriptionId?.let { put(Telephony.Mms.SUBSCRIPTION_ID, it) }
            notice.sizeBytes?.let { put(Telephony.Mms.MESSAGE_SIZE, it) }
            notice.expiresAt?.let { put(Telephony.Mms.EXPIRY, it) }
            notice.messageClass?.let { put(Telephony.Mms.MESSAGE_CLASS, it) }
            notice.subject?.let {
                put(Telephony.Mms.SUBJECT, String(it.bytes, Charsets.ISO_8859_1))
                put(Telephony.Mms.SUBJECT_CHARSET, it.charset)
            }
        }
        // A phone maker's store without one of the other columns must not
        // cost the message.
        val uri = insert(context, Telephony.Mms.CONTENT_URI, all)
            ?: insert(context, Telephony.Mms.CONTENT_URI, needed)
            ?: return null
        val id = ContentUris.parseId(uri)
        insert(
            context,
            addresses(id),
            ContentValues().apply {
                put("address", String((notice.sender ?: WITHHELD).toByteArray(), Charsets.ISO_8859_1))
                put("charset", MmsText.UTF_8)
                put("type", ADDRESS_FROM)
            },
        )
        return stored(context, notice, receivedAt)
    }

    private fun stored(context: Context, notice: MmsNotice, now: Long): Long? = query(
        context,
        Telephony.Mms.CONTENT_URI,
        null,
        "${Telephony.Mms.CONTENT_LOCATION} = ? AND ${Telephony.Mms.DATE} > ?",
        arrayOf(notice.location, (now - SAME_NOTICE_SECONDS).toString()),
        null,
    )?.use {
        while (it.moveToNext()) {
            val waits = it.intOrNull(Telephony.Mms.MESSAGE_TYPE) == TYPE_NOTICE
            val until = it.longOrNull(Telephony.Mms.EXPIRY)?.takeIf { time -> time > 0 }
            val transaction = it.stringOrNull(Telephony.Mms.TRANSACTION_ID)
            if (notice.repeats(transaction, waits && (until == null || until > now))) {
                return@use it.longOrNull(Telephony.Mms._ID)
            }
        }
        null
    }

    /// The conversation with [address], made when there is none.
    private fun threadOf(context: Context, address: String?): Long? = try {
        Telephony.Threads.getOrCreateThreadId(context, address ?: WITHHELD)
    } catch (e: Exception) {
        Log.w(TAG, "no conversation for an MMS: ${e.javaClass.simpleName}")
        null
    }

    /// Notes for every message of [threadId] what [SmsProvider] notes for its
    /// texts, returning how many changed.
    fun mark(context: Context, threadId: String, values: ContentValues, where: String): Int = try {
        context.contentResolver.update(
            Telephony.Mms.CONTENT_URI,
            values,
            "${Telephony.Mms.THREAD_ID} = ? AND $where",
            arrayOf(threadId),
        )
    } catch (e: Exception) {
        Log.w(TAG, "could not mark the MMS of a thread: ${e.javaClass.simpleName}")
        0
    }

    private fun insert(context: Context, target: Uri, values: ContentValues): Uri? = try {
        context.contentResolver.insert(target, values)
    } catch (e: Exception) {
        // The class only: the message can quote what was to be written.
        Log.w(TAG, "could not store an MMS: ${e.javaClass.simpleName}")
        null
    }
}
