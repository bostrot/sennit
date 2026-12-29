package com.bostrot.weft

import android.app.Activity
import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import androidx.annotation.RequiresApi
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/// What "Send debug log" asks Android for: the device, the build, and how
/// the app's last processes ended. Read only when the user opens the debug
/// log; nothing here runs in the background or leaves the phone on its own.
object DiagnosticsChannel {
    private const val NAME = "com.bostrot.weft/diagnostics"
    private const val MAX_EXITS = 8
    private const val MAX_TRACE_LINES = 40

    fun register(activity: Activity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "facts" -> result.success(
                    try {
                        facts(activity)
                    } catch (error: Throwable) {
                        mapOf("exits" to listOf("exit reasons unavailable: ${error.javaClass.simpleName}"))
                    },
                )
                else -> result.notImplemented()
            }
        }
    }

    private fun facts(context: Context): Map<String, Any> {
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        val build = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode.toString()
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toString()
        }
        return mapOf(
            "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
            "os" to "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
            "build" to build,
            "exits" to exits(context),
        )
    }

    /// Android 11 and later keep why each of the app's processes ended:
    /// crashes, ANRs, native crashes, low memory, the user swiping it away.
    /// An ANR carries the main thread's stack; only that is kept.
    private fun exits(context: Context): List<String> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return emptyList()
        val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val format = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.ROOT)
        return manager.getHistoricalProcessExitReasons(context.packageName, 0, MAX_EXITS).map { exit ->
            val line = buildString {
                append(format.format(Date(exit.timestamp)))
                append(' ')
                append(reasonName(exit.reason))
                append(" · process ")
                append(exit.processName.substringAfter(context.packageName, "").ifEmpty { "main" })
                append(" · importance ")
                append(exit.importance)
                append(" · status ")
                append(exit.status)
                exit.description?.takeIf { it.isNotBlank() }?.let {
                    append(" · ")
                    append(it.take(300))
                }
            }
            val trace = when (exit.reason) {
                ApplicationExitInfo.REASON_ANR -> mainThreadTrace(exit)
                ApplicationExitInfo.REASON_CRASH_NATIVE -> nativeTrace(exit)
                else -> ""
            }
            if (trace.isEmpty()) line else line + "\n" + trace
        } + listOfNotNull(
            JavaCrashRecorder.last(context)?.let { "last Java crash: " + it.trimEnd() },
        )
    }

    /// A native crash's tombstone, from Android 12. See [Tombstone].
    private fun nativeTrace(exit: ApplicationExitInfo): String = try {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            ""
        } else {
            exit.traceInputStream?.use { Tombstone.summarize(it.readBytes()) } ?: ""
        }
    } catch (_: Throwable) {
        ""
    }

    @RequiresApi(Build.VERSION_CODES.R)
    private fun mainThreadTrace(exit: ApplicationExitInfo): String = try {
        exit.traceInputStream?.bufferedReader()?.use { reader ->
            val lines = mutableListOf<String>()
            var inMain = false
            for (raw in reader.lineSequence()) {
                if (raw.startsWith("\"main\"")) inMain = true
                if (inMain) {
                    if (raw.isBlank() || lines.size >= MAX_TRACE_LINES) break
                    lines.add("  $raw")
                }
            }
            lines.joinToString("\n")
        } ?: ""
    } catch (_: Throwable) {
        ""
    }

    private fun reasonName(reason: Int): String = when (reason) {
        ApplicationExitInfo.REASON_ANR -> "ANR"
        ApplicationExitInfo.REASON_CRASH -> "CRASH"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "CRASH_NATIVE"
        ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "DEPENDENCY_DIED"
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "EXCESSIVE_RESOURCE_USAGE"
        ApplicationExitInfo.REASON_EXIT_SELF -> "EXIT_SELF"
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "INITIALIZATION_FAILURE"
        ApplicationExitInfo.REASON_LOW_MEMORY -> "LOW_MEMORY"
        ApplicationExitInfo.REASON_OTHER -> "OTHER"
        ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "PERMISSION_CHANGE"
        ApplicationExitInfo.REASON_SIGNALED -> "SIGNALED"
        ApplicationExitInfo.REASON_USER_REQUESTED -> "USER_REQUESTED"
        ApplicationExitInfo.REASON_USER_STOPPED -> "USER_STOPPED"
        else -> "REASON_$reason"
    }
}
