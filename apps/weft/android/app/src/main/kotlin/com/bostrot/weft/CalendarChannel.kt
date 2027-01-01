package com.bostrot.weft

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.os.Bundle
import android.os.Parcelable
import android.provider.CalendarContract
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Calendar
import java.util.TimeZone

/// Opens the system calendar's event editor, prefilled.
///
/// Exists because the plugin route gates on `resolveActivity`, and package
/// visibility makes that return null for calendar apps the `<queries>`
/// declaration happens to miss — Samsung's among them, on some builds. But
/// visibility only restricts *querying*: `startActivity` on an implicit
/// intent works regardless, and `ActivityNotFoundException` is the one
/// honest answer for a device with no calendar at all. So this just starts
/// it and reports which of the two happened.
object CalendarChannel {
    private const val NAME = "com.bostrot.weft/calendar"

    /// The MIME type of a collection of events.
    ///
    /// Used instead of `setData(Events.CONTENT_URI)`, which is the other
    /// documented spelling of the same request and the one that went wrong:
    /// pointed at the events *collection*, some calendar apps — Google's
    /// among them — treat the intent as "open the event this URI names",
    /// find no event id in it, and answer with a toast ("Der Termin kann
    /// nicht gestartet werden") instead of the editor. Declaring the type
    /// says the same thing without naming a URI there is nothing to open at.
    private const val EVENT_DIR_TYPE = "vnd.android.cursor.dir/event"

    /// The MIME type of one event: the other type editors register for.
    /// Some take only this one, Proton Calendar among them, so the chooser
    /// asks with it first.
    private const val EVENT_ITEM_TYPE = "vnd.android.cursor.item/event"

    private const val ICS_TYPE = "text/calendar"

    fun register(activity: Activity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "scheduleMirror" -> {
                    CalendarMirrorWorker.schedule(
                        activity,
                        enabled = call.argument<Boolean>("enabled") ?: false,
                    )
                    result.success(null)
                }
                "insertEvent" -> {
                    val intent = insertIntent(call, EVENT_DIR_TYPE)
                    if (intent == null) {
                        result.error("bad_args", "title, startMs and endMs are required", null)
                        return@setMethodCallHandler
                    }
                    start(activity, intent, result)
                }
                "chooseApp" -> {
                    val insert = insertIntent(call, EVENT_ITEM_TYPE)
                    val path = call.argument<String>("icsPath")
                    if (insert == null || path == null) {
                        result.error("bad_args", "the event and icsPath are required", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val chooser = chooser(
                            activity,
                            insert,
                            File(path),
                            call.argument<String>("chooserTitle"),
                            allDay = call.argument<Boolean>("allDay") ?: false,
                        )
                        if (chooser == null) {
                            result.success(false)
                        } else {
                            start(activity, chooser, result)
                        }
                    } catch (e: Exception) {
                        // The class only: the message can hold the file's path.
                        result.error("calendar_choose", e.javaClass.simpleName, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun start(activity: Activity, intent: Intent, result: MethodChannel.Result) {
        try {
            activity.startActivity(intent)
            result.success(true)
        } catch (e: ActivityNotFoundException) {
            result.success(false)
        } catch (e: Exception) {
            result.error("calendar_insert", e.javaClass.simpleName, null)
        }
    }

    /// The event editor's intent, prefilled; null when the call lacks a
    /// title or a time.
    private fun insertIntent(call: MethodCall, type: String): Intent? {
        val title = call.argument<String>("title") ?: return null
        val start = call.argument<Number>("startMs")?.toLong() ?: return null
        val rawEnd = call.argument<Number>("endMs")?.toLong() ?: return null
        val allDay = call.argument<Boolean>("allDay") ?: false

        // An end at or before the start is not a duration a calendar can
        // draw, and a detector working from prose ("Thursday", "at 5") can
        // produce one. An hour is the same default the editor itself would
        // offer.
        val end = if (rawEnd > start) rawEnd else start + 60 * 60 * 1000

        val intent = Intent(Intent.ACTION_INSERT)
            .setType(type)
            .putExtra(CalendarContract.Events.TITLE, title)
            .putExtra(CalendarContract.EXTRA_EVENT_ALL_DAY, allDay)
        call.argument<String>("location")?.let {
            intent.putExtra(CalendarContract.Events.EVENT_LOCATION, it)
        }
        call.argument<String>("description")?.let {
            intent.putExtra(CalendarContract.Events.DESCRIPTION, it)
        }

        // An all-day event is a *date*, and the calendar reads its bounds as
        // UTC midnights. Handing it a local wall-clock time lands the event
        // on the day before or after for anyone far enough from UTC.
        return intent
            .putExtra(
                CalendarContract.EXTRA_EVENT_BEGIN_TIME,
                if (allDay) utcMidnight(start) else start,
            )
            .putExtra(
                CalendarContract.EXTRA_EVENT_END_TIME,
                if (allDay) utcMidnight(end) else end,
            )
            .putExtra(
                CalendarContract.Events.EVENT_TIMEZONE,
                if (allDay) "UTC" else TimeZone.getDefault().id,
            )
    }

    /// The system's app chooser over every calendar app that can take the
    /// event, or null when there is none.
    ///
    /// Apps with an editor get [insert]. The others, which only open files,
    /// are added next to them with the `.ics` at [file], and only the app
    /// picked may read it. Android shows two such additions at most.
    private fun chooser(
        activity: Activity,
        insert: Intent,
        file: File,
        title: String?,
        allDay: Boolean,
    ): Intent? {
        val pm = activity.packageManager
        val insertDir = Intent(insert).setType(EVENT_DIR_TYPE)
        val uri = FileProvider.getUriForFile(
            activity,
            "${activity.packageName}.calendarfiles",
            file,
        )
        val open = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, ICS_TYPE)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)

        // Each app once, by the first way it understands.
        val seen = mutableSetOf(activity.packageName)
        val ways = listOf(insert, insertDir, open).map { intent ->
            intent to pm.queryIntentActivities(intent, PackageManager.GET_RESOLVED_FILTER)
                // File managers and editors open files of any type; only apps
                // that name calendar files belong in this list.
                .filter { intent !== open || it.namesType(ICS_TYPE) }
                .filter { seen.add(it.activityInfo.packageName) }
        }
        val main = ways.firstOrNull { it.second.isNotEmpty() } ?: return null
        val chooser = if (main.first === open && main.second.size == 1) {
            // Nothing to choose from but one app that reads the file: a
            // chooser over the bare intent would list the file managers.
            return main.second.single().target(open)
        } else {
            Intent.createChooser(main.first, title)
        }
        val others = ways.filter { it !== main }
            .flatMap { (intent, apps) -> apps.map { it.target(intent) } }
        if (others.isNotEmpty()) {
            chooser.putExtra(Intent.EXTRA_INITIAL_INTENTS, others.toTypedArray<Parcelable>())
        }
        if (allDay) {
            // Proton Calendar reads "all day" as a number, where Android's
            // own contract, and every other calendar app, has a boolean.
            chooser.putExtra(
                Intent.EXTRA_REPLACEMENT_EXTRAS,
                Bundle().apply {
                    putBundle(
                        "me.proton.android.calendar",
                        Bundle().apply { putInt(CalendarContract.Events.ALL_DAY, 1) },
                    )
                },
            )
        }
        return chooser
    }

    private fun ResolveInfo.namesType(type: String): Boolean =
        filter?.typesIterator()?.asSequence()?.any { it.equals(type, ignoreCase = true) } ?: false

    private fun ResolveInfo.target(intent: Intent): Intent =
        Intent(intent).setClassName(activityInfo.packageName, activityInfo.name)

    /// The UTC midnight of the local day [millis] falls in.
    private fun utcMidnight(millis: Long): Long {
        val local = Calendar.getInstance()
        local.timeInMillis = millis
        val utc = Calendar.getInstance(TimeZone.getTimeZone("UTC"))
        utc.clear()
        utc.set(
            local.get(Calendar.YEAR),
            local.get(Calendar.MONTH),
            local.get(Calendar.DAY_OF_MONTH),
        )
        return utc.timeInMillis
    }
}

/// Serves an event's `.ics` file to the calendar app the user picked. Its own
/// subclass, so the manifest entry never collides with a plugin's
/// `FileProvider`; the one folder it serves is in
/// `res/xml/calendar_file_paths.xml`.
class CalendarFileProvider : FileProvider()
