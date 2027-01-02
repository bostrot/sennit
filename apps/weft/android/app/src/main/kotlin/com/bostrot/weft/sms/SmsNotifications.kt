package com.bostrot.weft.sms

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationChannelGroup
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.ContactsContract
import android.telephony.PhoneNumberUtils
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.Person
import androidx.core.app.RemoteInput
import com.bostrot.weft.MainActivity
import com.bostrot.weft.R

/// The notifications for texts, posted by the receiver itself.
///
/// The app's other notifications are decided and drawn in Dart, off the Matrix
/// sync or a push. A text comes from neither: the phone hands it to
/// [SmsReceiver], usually in a process born for it, and an engine start plus
/// the encrypted database would cost seconds a broadcast does not have. So
/// SMS is the one network whose notifications are Kotlin's alone, whether the
/// app is open or not. One poster is also what keeps a text from showing
/// twice.
///
/// Nothing is remembered here. A thread's notification is redrawn from the
/// provider's unread, unseen rows each time, so it is right after the process
/// died, after a restart, and for a message delivered twice.
object SmsNotifications {
    private const val TAG = "WeftSms"

    /// The channels `notification_channels.dart` creates; the two agree.
    private const val CHANNEL = "weft.messages.sms"
    private const val CHANNEL_GROUP = "weft.messages"

    private const val PREFS = "weft_sms_notifications"
    private const val KEY_RULES = "rules"

    /// As many lines as `kMaxNotificationsPerChat` draws.
    private const val MAX_LINES = 5

    private const val ID_THREAD = 7421
    private const val ID_FAILED = 7422
    private const val ID_UNSTORED = 7423
    private const val ID_MMS = 7424

    /// For the moment [HeadlessSmsSendService] sends; see [sending].
    const val ID_SENDING = 7425

    // --- What Dart says ------------------------------------------------------

    /// The chats on screen, as Dart last named them.
    @Volatile
    private var openChats: Set<String> = emptySet()

    fun setOpenChats(chats: Set<String>) {
        openChats = chats
    }

    fun setRules(context: Context, json: String?) {
        val edit = prefs(context).edit()
        if (json == null) edit.remove(KEY_RULES) else edit.putString(KEY_RULES, json)
        edit.apply()
    }

    private fun rules(context: Context): SmsNotificationRules =
        SmsNotificationRules.parse(prefs(context).getString(KEY_RULES, null))

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    // --- Posting -------------------------------------------------------------

    /// Shows what is unread and unseen in [threadId], or takes its
    /// notification down when nothing is.
    fun showThread(context: Context, threadId: String) {
        val rows = SmsProvider.unseen(context, threadId, MAX_LINES)
        val newest = rows.lastOrNull()
        if (newest == null) {
            clearThread(context, threadId)
            return
        }
        val rules = rules(context)
        val chatId = rules.chatId(threadId)
        if (isOnScreen(chatId)) {
            SmsProvider.markThreadSeen(context, threadId)
            return
        }
        val delivery = rules.delivery(threadId, newest.text("body"), System.currentTimeMillis())
        if (delivery == SmsNotificationRules.Delivery.NOTHING) {
            // Kept quiet, and not brought up by the next one that is not.
            SmsProvider.markThreadSeen(context, threadId)
            return
        }

        val address = newest.text("address")
        val name = rules.title(threadId) ?: contactName(context, rules, address)
            ?: address.ifEmpty { context.getString(R.string.sms_unknown_sender) }
        val style = NotificationCompat.MessagingStyle(self(context))
        if (rules.isGroup(threadId)) {
            style.setConversationTitle(name).isGroupConversation = true
        }
        val lines = if (rules.showPreviews) rows else listOf(newest)
        for (row in lines) {
            val from = row.text("address")
            style.addMessage(
                if (rules.showPreviews) words(context, row) else context.getString(R.string.sms_hidden_preview),
                row["timestamp"] as? Long ?: System.currentTimeMillis(),
                person(if (rules.isGroup(threadId)) contactName(context, rules, from) ?: from else name, from),
            )
        }

        val builder = base(context, channelFor(context, rules.sound(threadId)), chatId)
            .setStyle(style)
            .setSilent(delivery == SmsNotificationRules.Delivery.SILENT)
            .setWhen(newest["timestamp"] as? Long ?: System.currentTimeMillis())
            .setDeleteIntent(action(context, SmsNotificationReceiver.ACTION_SEEN, threadId))
        if (isRepliable(address)) {
            builder.addAction(replyAction(context, threadId, address, newest["subscriptionId"] as? Int))
        }
        builder.addAction(
            NotificationCompat.Action.Builder(
                0,
                context.getString(R.string.sms_mark_read),
                action(context, SmsNotificationReceiver.ACTION_READ, threadId),
            ).setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_MARK_AS_READ)
                .setShowsUserInterface(false)
                .build(),
        )
        post(context, threadTag(threadId), ID_THREAD, builder.build())
    }

    fun clearThread(context: Context, threadId: String) {
        val manager = NotificationManagerCompat.from(context)
        manager.cancel(threadTag(threadId), ID_THREAD)
        manager.cancel(threadTag(threadId), ID_FAILED)
    }

    /// Takes "not sent" down, once somebody has seen to that text.
    fun clearNotSent(context: Context, threadId: String) =
        NotificationManagerCompat.from(context).cancel(threadTag(threadId), ID_FAILED)

    /// Adds the user's own [reply] to the thread's notification, quietly: what
    /// ends the spinner Android shows until the answer is in.
    fun showReply(context: Context, threadId: String, reply: String) {
        val shown = active(context, threadTag(threadId), ID_THREAD) ?: return
        val style = NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(shown)
        if (style == null) {
            clearThread(context, threadId)
            return
        }
        style.addMessage(reply, System.currentTimeMillis(), null as Person?)
        post(
            context,
            threadTag(threadId),
            ID_THREAD,
            NotificationCompat.Builder(context, shown)
                .setStyle(style)
                .setSilent(true)
                .setOnlyAlertOnce(true)
                .build(),
        )
    }

    /// What Android shows while a service of ours sends a text from the call
    /// screen. Silent: the person has just done it.
    fun sending(context: Context): Notification =
        base(context, channelFor(context, null), null)
            .setContentTitle(context.getString(R.string.sms_sending))
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setSilent(true)
            .setAutoCancel(false)
            .build()

    /// Says that a text did not go out, when the chat is not there to show it.
    fun showNotSent(
        context: Context,
        threadId: String,
        address: String,
        refusal: SmsSender.Refusal? = null,
    ) {
        val rules = rules(context)
        val chatId = rules.chatId(threadId)
        if (isOnScreen(chatId)) return
        val name = rules.title(threadId) ?: contactName(context, rules, address) ?: address
        val text = context.getString(
            if (refusal == SmsSender.Refusal.NEEDS_PHONE_STATE) R.string.sms_open_to_send
            else R.string.sms_not_sent,
        )
        post(
            context,
            threadTag(threadId),
            ID_FAILED,
            base(context, channelFor(context, rules.sound("")), chatId)
                .setContentTitle(name)
                .setContentText(text)
                .setStyle(NotificationCompat.BigTextStyle().bigText(text))
                .setCategory(NotificationCompat.CATEGORY_ERROR)
                .build(),
        )
    }

    /// A text the provider has not taken yet; see [SmsUnstored].
    fun showUnstored(context: Context, message: IncomingSms) {
        val rules = rules(context)
        val delivery = rules.delivery("", message.body, System.currentTimeMillis())
        if (delivery == SmsNotificationRules.Delivery.NOTHING) return
        val name = contactName(context, rules, message.address) ?: message.address
        val text = if (rules.showPreviews) message.body else context.getString(R.string.sms_hidden_preview)
        post(
            context,
            unstoredTag(message),
            ID_UNSTORED,
            base(context, channelFor(context, rules.sound("")), null)
                .setSilent(delivery == SmsNotificationRules.Delivery.SILENT)
                .setStyle(
                    NotificationCompat.MessagingStyle(self(context))
                        .addMessage(text, message.sentAtMs, person(name, message.address)),
                )
                .build(),
        )
    }

    fun clearUnstored(context: Context, message: IncomingSms) =
        NotificationManagerCompat.from(context).cancel(unstoredTag(message), ID_UNSTORED)

    /// An MMS came in whose notice is not in the message store: it could not
    /// be read, or could not be written yet. Said, because nothing else on the
    /// phone will: the default app is the only one that is told.
    fun showMms(context: Context, address: String?) {
        val rules = rules(context)
        val threadId = address?.let { SmsProvider.threadOf(context, it) }
        val delivery = rules.delivery(threadId ?: "", "", System.currentTimeMillis())
        if (delivery == SmsNotificationRules.Delivery.NOTHING) return
        val name = threadId?.let(rules::title)
            ?: address?.let { contactName(context, rules, it) ?: it }
            ?: context.getString(R.string.sms_unknown_sender)
        val text = context.getString(R.string.sms_mms_not_loaded)
        post(
            context,
            "sms:mms:${address ?: ""}",
            ID_MMS,
            base(context, channelFor(context, rules.sound("")), threadId?.let(rules::chatId))
                .setSilent(delivery == SmsNotificationRules.Delivery.SILENT)
                .setContentTitle(name)
                .setContentText(text)
                .setStyle(NotificationCompat.BigTextStyle().bigText(text))
                .build(),
        )
    }

    // --- Internals -----------------------------------------------------------

    /// What a message says in one line. A picture has no words of its own.
    private fun words(context: Context, row: Map<String, Any?>): String {
        if (row["mms"] == "waiting" || row["mms"] == "expired") {
            return context.getString(R.string.sms_mms_not_loaded)
        }
        val text = listOf(row.text("subject"), row.text("body")).filter { it.isNotBlank() }
        val type = row["attachmentMimeType"] as? String
        val attachment = when {
            type == null -> null
            type.startsWith("image/") -> "📷 ${context.getString(R.string.sms_mms_photo)}"
            type.startsWith("video/") -> "🎥 ${context.getString(R.string.sms_mms_video)}"
            type.startsWith("audio/") -> "🎵 ${context.getString(R.string.sms_mms_audio)}"
            else -> "📎 ${context.getString(R.string.sms_mms_file)}"
        }
        return (listOfNotNull(attachment) + text).joinToString("\n")
    }

    private fun isOnScreen(chatId: String): Boolean = chatId in openChats && SmsBridge.isInFront

    private fun Map<String, Any?>.text(key: String): String = this[key] as? String ?: ""

    private fun threadTag(threadId: String) = "sms:thread:$threadId"

    private fun unstoredTag(message: IncomingSms) =
        "sms:unstored:${message.sentAtMs}:${message.hashCode()}"

    private fun self(context: Context): Person =
        Person.Builder().setName(context.getString(R.string.sms_you)).setKey("self").build()

    /// The `tel:` URI is what lets Do Not Disturb know a starred contact.
    private fun person(name: String, address: String): Person = Person.Builder()
        .setName(name.ifEmpty { "SMS" })
        .setKey("sms:$address")
        .setUri(Uri.fromParts("tel", address, null).toString())
        .build()

    /// Whether there is a number behind [address]; "BANK" cannot be answered.
    private fun isRepliable(address: String): Boolean =
        PhoneNumberUtils.isGlobalPhoneNumber(PhoneNumberUtils.stripSeparators(address))

    private fun contactName(context: Context, rules: SmsNotificationRules, address: String): String? {
        if (!rules.contactNames || address.isEmpty()) return null
        val uri = Uri.withAppendedPath(
            ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
            Uri.encode(address),
        )
        return try {
            context.contentResolver
                .query(uri, arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
        } catch (e: Exception) {
            // No permission, or no contacts app: the number is shown.
            null
        }
    }

    private fun base(context: Context, channel: String, chatId: String?): NotificationCompat.Builder {
        val open = if (chatId == null) {
            Intent(context, MainActivity::class.java).setAction(Intent.ACTION_MAIN)
        } else {
            Intent(Intent.ACTION_VIEW, Uri.parse("weft://chat/${Uri.encode(chatId)}"), context, MainActivity::class.java)
        }.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return NotificationCompat.Builder(context, channel)
            .setSmallIcon(context.applicationInfo.icon)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(
                PendingIntent.getActivity(
                    context,
                    0,
                    open,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
    }

    /// An intent for [SmsNotificationReceiver]. The thread is in the data, not
    /// only in the extras, which do not tell two PendingIntents apart.
    private fun intent(context: Context, action: String, threadId: String): Intent =
        Intent(context, SmsNotificationReceiver::class.java)
            .setAction(action)
            .setData(Uri.fromParts("sms-thread", threadId, null))

    private fun action(context: Context, action: String, threadId: String): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            0,
            intent(context, action, threadId),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    private fun replyAction(
        context: Context,
        threadId: String,
        address: String,
        subscriptionId: Int?,
    ): NotificationCompat.Action {
        val label = context.getString(R.string.sms_reply)
        val intent = intent(context, SmsNotificationReceiver.ACTION_REPLY, threadId)
            .putExtra(SmsNotificationReceiver.EXTRA_ADDRESS, address)
            .putExtra(SmsNotificationReceiver.EXTRA_SUBSCRIPTION, subscriptionId ?: -1)
        // Mutable, so the system can put what was typed into it.
        val mutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
        return NotificationCompat.Action.Builder(
            0,
            label,
            PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or mutable),
        )
            .addRemoteInput(RemoteInput.Builder(SmsNotificationReceiver.KEY_REPLY).setLabel(label).build())
            .setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_REPLY)
            .setShowsUserInterface(false)
            // As in Dart: the text is not read out to propose an answer to it.
            .setAllowGeneratedReplies(false)
            .build()
    }

    /// The channel to post on: the one for [sound], or the network's. Made
    /// here when the app has not, with what `notification_channels.dart` gives
    /// it; one that exists keeps what the user set.
    private fun channelFor(context: Context, sound: SmsNotificationRules.Sound?): String {
        val id = sound?.channelId ?: CHANNEL
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return id
        val manager = context.getSystemService(NotificationManager::class.java) ?: return id
        if (manager.getNotificationChannel(id) != null) return id
        manager.createNotificationChannelGroup(
            NotificationChannelGroup(CHANNEL_GROUP, context.getString(R.string.sms_channel_group)),
        )
        manager.createNotificationChannel(
            NotificationChannel(
                id,
                sound?.name ?: context.getString(R.string.sms_channel_name),
                NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                description = sound?.description ?: context.getString(R.string.sms_channel_description)
                group = CHANNEL_GROUP
                if (sound != null) {
                    setSound(Uri.parse(sound.uri), Notification.AUDIO_ATTRIBUTES_DEFAULT)
                }
            },
        )
        return id
    }

    private fun active(context: Context, tag: String, id: Int): Notification? = try {
        context.getSystemService(NotificationManager::class.java)
            ?.activeNotifications
            ?.firstOrNull { it.id == id && it.tag == tag }
            ?.notification
    } catch (e: Exception) {
        null
    }

    // The permission is what `areNotificationsEnabled` answers for; lint only
    // knows `checkSelfPermission`.
    @SuppressLint("MissingPermission")
    private fun post(context: Context, tag: String, id: Int, notification: Notification) {
        val manager = NotificationManagerCompat.from(context)
        if (!manager.areNotificationsEnabled()) {
            Log.i(TAG, "notifications are off for Sennit")
            return
        }
        try {
            manager.notify(tag, id, notification)
        } catch (e: Exception) {
            Log.w(TAG, "could not post a notification: ${e.javaClass.simpleName}")
        }
    }
}

/// Reply, mark as read and swipe on a text's notification. In Kotlin like the
/// notification itself, so none of them waits for Flutter or an unlocked
/// database. Not exported: the only sender is Sennit's own PendingIntent.
class SmsNotificationReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val threadId = intent.data?.schemeSpecificPart ?: return
        val app = context.applicationContext
        when (intent.action) {
            ACTION_SEEN -> SmsWork.run(this) { SmsProvider.markThreadSeen(app, threadId) }
            ACTION_READ -> SmsWork.run(this) {
                markRead(app, threadId)
                SmsNotifications.clearThread(app, threadId)
            }
            ACTION_REPLY -> {
                val reply = RemoteInput.getResultsFromIntent(intent)
                    ?.getCharSequence(KEY_REPLY)?.toString()?.trim()
                val address = intent.getStringExtra(EXTRA_ADDRESS)
                if (reply.isNullOrEmpty() || address == null) return
                val subscription = intent.getIntExtra(EXTRA_SUBSCRIPTION, -1).takeIf { it >= 0 }
                SmsWork.run(this) { reply(app, threadId, address, reply, subscription) }
            }
        }
    }

    private fun reply(context: Context, threadId: String, address: String, reply: String, subscription: Int?) {
        SmsSender.send(context, address, reply, subscription, keep = true).report(
            show = SmsBridge::deliverSent,
            sent = {
                markRead(context, threadId)
                SmsNotifications.showReply(context, threadId, reply)
            },
            notSent = { why ->
                // Drawn again as it was, unread, which also ends the spinner.
                SmsNotifications.showThread(context, threadId)
                SmsNotifications.showNotSent(context, threadId, address, why)
            },
        )
    }

    private fun markRead(context: Context, threadId: String) {
        SmsProvider.markThreadRead(context, threadId)
        SmsBridge.deliverRead(threadId)
    }

    companion object {
        const val ACTION_REPLY = "com.bostrot.weft.sms.REPLY"
        const val ACTION_READ = "com.bostrot.weft.sms.READ"
        const val ACTION_SEEN = "com.bostrot.weft.sms.SEEN"
        const val EXTRA_ADDRESS = "address"
        const val EXTRA_SUBSCRIPTION = "subscription"
        const val KEY_REPLY = "reply"
    }
}
