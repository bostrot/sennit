package com.bostrot.weft.update

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import com.bostrot.weft.MainActivity
import com.bostrot.weft.R
import org.json.JSONArray
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.TimeUnit

/// The 12-hourly update check of the release-page APK, run by WorkManager
/// while Sennit is closed. Plain Kotlin and no Flutter engine: reading one
/// JSON list is not worth starting Dart for. The foreground check in
/// `update_providers.dart` reads the same list and announces through the
/// same [UpdateNotifier], so a version is announced once whichever finds it.
class UpdateCheckWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result {
        val prefs = UpdateNotifier.prefs(applicationContext)
        val beta = prefs.getBoolean(KEY_BETA, false)
        val current = applicationContext.packageManager
            .getPackageInfo(applicationContext.packageName, 0).versionName ?: return Result.success()
        return try {
            val connection = URL(RELEASES).openConnection() as HttpURLConnection
            connection.setRequestProperty("Accept", "application/vnd.github+json")
            connection.connectTimeout = 20_000
            connection.readTimeout = 20_000
            if (connection.responseCode != 200) return Result.retry()
            val body = connection.inputStream.bufferedReader().use { it.readText() }
            val newest = newest(JSONArray(body), beta)
            if (newest != null && Version.compare(newest.first, current) > 0) {
                UpdateNotifier.notifyOnce(applicationContext, newest.first, newest.second)
            }
            Result.success()
        } catch (e: Exception) {
            Result.retry()
        }
    }

    /// The newest release's version and topic lines, skipping drafts, tags
    /// that are not versions and — unless [beta] — pre-releases.
    private fun newest(releases: JSONArray, beta: Boolean): Pair<String, String>? {
        var best: Pair<String, String>? = null
        for (i in 0 until releases.length()) {
            val release = releases.getJSONObject(i)
            if (release.optBoolean("draft")) continue
            val version = release.optString("tag_name").removePrefix("v")
            if (!Version.valid(version)) continue
            if (!beta && (release.optBoolean("prerelease") || version.contains('-'))) continue
            if (best == null || Version.compare(version, best.first) > 0) {
                val notes = release.optString("body").lines()
                    .map { it.trim() }
                    .filter { it.startsWith("- ") || it.startsWith("* ") }
                    .map { it.substring(2).replace(Regex("[*_`]"), "").trim() }
                    .take(5)
                    .joinToString(" · ")
                best = version to notes
            }
        }
        return best
    }

    companion object {
        private const val WORK = "sennit-update-check"
        private const val RELEASES = "https://api.github.com/repos/bostrot/sennit/releases?per_page=20"
        const val KEY_BETA = "beta"

        fun schedule(context: Context, enabled: Boolean, beta: Boolean) {
            UpdateNotifier.prefs(context).edit().putBoolean(KEY_BETA, beta).apply()
            val work = WorkManager.getInstance(context)
            if (!enabled) {
                work.cancelUniqueWork(WORK)
                return
            }
            val request = PeriodicWorkRequestBuilder<UpdateCheckWorker>(12, TimeUnit.HOURS)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setInitialDelay(12, TimeUnit.HOURS)
                .build()
            work.enqueueUniquePeriodicWork(WORK, ExistingPeriodicWorkPolicy.KEEP, request)
        }
    }
}

/// Semver order for tags: numbers, then a pre-release before its release.
object Version {
    private val shape = Regex("""^\d+(\.\d+)*(-[0-9A-Za-z.-]+)?(\+\d+)?$""")

    fun valid(version: String) = shape.matches(version)

    fun compare(a: String, b: String): Int {
        val (an, ap) = split(a)
        val (bn, bp) = split(b)
        for (i in 0 until maxOf(an.size, bn.size)) {
            val c = an.getOrElse(i) { 0 }.compareTo(bn.getOrElse(i) { 0 })
            if (c != 0) return c
        }
        return when {
            ap == bp -> 0
            ap.isEmpty() -> 1
            bp.isEmpty() -> -1
            else -> ap.compareTo(bp)
        }
    }

    private fun split(version: String): Pair<List<Int>, String> {
        val core = version.substringBefore('+')
        val numbers = core.substringBefore('-').split('.').map { it.toIntOrNull() ?: 0 }
        return numbers to (if (core.contains('-')) core.substringAfter('-') else "")
    }
}

/// Posts "Sennit x is available", once per version.
object UpdateNotifier {
    private const val CHANNEL = "weft.updates"
    private const val KEY_NOTIFIED = "notified_version"
    private const val ID = 0x5e1717

    fun prefs(context: Context) = context.getSharedPreferences("sennit_update", Context.MODE_PRIVATE)

    fun notifyOnce(context: Context, version: String, notes: String) {
        val prefs = prefs(context)
        if (prefs.getString(KEY_NOTIFIED, null) == version) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            context.getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(
                    CHANNEL,
                    context.getString(R.string.update_channel_name),
                    NotificationManager.IMPORTANCE_DEFAULT,
                ).apply { description = context.getString(R.string.update_channel_description) },
            )
        }
        val open = PendingIntent.getActivity(
            context,
            ID,
            Intent(Intent.ACTION_VIEW, Uri.parse("weft://updates"), context, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val body = notes.ifEmpty { context.getString(R.string.update_available_body) }
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(context.applicationInfo.icon)
            .setContentTitle(context.getString(R.string.update_available_title, version))
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        NotificationManagerCompat.from(context).notify(ID, notification)
        prefs.edit().putString(KEY_NOTIFIED, version).apply()
    }
}
