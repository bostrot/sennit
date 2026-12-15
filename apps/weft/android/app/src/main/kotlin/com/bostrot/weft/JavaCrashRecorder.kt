package com.bostrot.weft

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.net.Uri
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/// Keeps the stack of the last uncaught Java/Kotlin exception for the debug log.
///
/// `ApplicationExitInfo` gives a trace for an ANR and a native crash, but a
/// Java crash arrives as "CRASH · status 0" and nothing else — a plugin's
/// exception on the main thread, a refused foreground service. So the process
/// writes its own last words, and [DiagnosticsChannel] reads them back.
///
/// Installed by a provider rather than from `MainActivity`: a push or the
/// background connection starts the process without an activity, and a crash
/// there is exactly the one nobody saw.
class JavaCrashRecorder : ContentProvider() {

    override fun onCreate(): Boolean {
        context?.let { install(it.applicationContext) }
        return true
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? = null

    override fun getType(uri: Uri): String? = null

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0

    companion object {
        private const val FILE = "last-java-crash.txt"
        private const val MAX_FRAMES = 30

        fun install(context: Context) {
            val previous = Thread.getDefaultUncaughtExceptionHandler()
            Thread.setDefaultUncaughtExceptionHandler { thread, error ->
                try {
                    record(context, thread, error)
                } catch (_: Throwable) {
                    // The process is going down either way.
                }
                previous?.uncaughtException(thread, error)
            }
        }

        private fun record(context: Context, thread: Thread, error: Throwable) {
            val format = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.ROOT)
            val text = buildString {
                append(format.format(Date()))
                append(" thread \"")
                append(thread.name)
                append("\"\n")
                var cause: Throwable? = error
                var depth = 0
                while (cause != null && depth < 4) {
                    if (depth > 0) append("caused by: ")
                    // The class, not the message: a message can quote data.
                    append(cause.javaClass.name)
                    append('\n')
                    cause.stackTrace.take(MAX_FRAMES).forEach {
                        append("  at ")
                        append(it.className)
                        append('.')
                        append(it.methodName)
                        append(':')
                        append(it.lineNumber)
                        append('\n')
                    }
                    cause = cause.cause
                    depth++
                }
            }
            File(context.noBackupFilesDir, FILE).writeText(text)
        }

        /// The last recorded crash, or null when there is none.
        fun last(context: Context): String? = try {
            File(context.noBackupFilesDir, FILE).takeIf { it.exists() }?.readText()
        } catch (_: Throwable) {
            null
        }
    }
}
