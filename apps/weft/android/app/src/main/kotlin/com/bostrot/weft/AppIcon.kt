package com.bostrot.weft

import android.app.Activity
import android.content.ComponentName
import android.content.pm.PackageManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// `com.bostrot.weft/app_icon`: the Android end of the app icon picker.
///
/// Android has no API for changing an app's icon. What it has is
/// `activity-alias`: each icon is a launcher entry of its own in
/// AndroidManifest.xml, all opening MainActivity, and switching icons is
/// enabling one alias and disabling the rest. Android keeps that state itself,
/// so it is also the only record of which icon is chosen — nothing is stored
/// on the Dart side that could disagree with the launcher.
object AppIcon {
    private const val NAME = "com.bostrot.weft/app_icon"

    /// Wire names, as `AppIconVariant` in Dart spells them, to the alias each
    /// one enables. The first is the manifest's enabled one.
    private val aliases = linkedMapOf(
        "default" to ".LauncherDefault",
        "dark" to ".LauncherDark",
        "light" to ".LauncherLight",
        "mono" to ".LauncherMono",
        "sunset" to ".LauncherSunset",
        "forest" to ".LauncherForest",
        "grape" to ".LauncherGrape",
    )

    fun register(activity: Activity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "current" -> result.success(current(activity))
                "set" -> {
                    val name = call.argument<String>("name")
                    if (name == null || name !in aliases) {
                        result.error("bad_args", "unknown icon $name", null)
                    } else {
                        try {
                            set(activity, name)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("failed", e.message, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /// The aliases' class names are relative to the manifest's namespace,
    /// which is MainActivity's package whatever the application id is.
    private fun component(activity: Activity, alias: String) =
        ComponentName(activity.packageName, MainActivity::class.java.name.substringBeforeLast('.') + alias)

    private fun isEnabled(activity: Activity, name: String): Boolean {
        val state = activity.packageManager.getComponentEnabledSetting(
            component(activity, aliases.getValue(name)),
        )
        return when (state) {
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED -> true
            // Never touched: what the manifest says, which is only the first.
            PackageManager.COMPONENT_ENABLED_STATE_DEFAULT -> name == aliases.keys.first()
            else -> false
        }
    }

    private fun current(activity: Activity): String =
        aliases.keys.firstOrNull { isEnabled(activity, it) } ?: aliases.keys.first()

    private fun set(activity: Activity, name: String) {
        val pm = activity.packageManager
        // The new entry first, so there is never a moment with none — a
        // launcher that looked then would drop the app from the home screen.
        // DONT_KILL_APP: without it Android stops the process that asked.
        pm.setComponentEnabledSetting(
            component(activity, aliases.getValue(name)),
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
            PackageManager.DONT_KILL_APP,
        )
        for ((other, alias) in aliases) {
            if (other == name) continue
            pm.setComponentEnabledSetting(
                component(activity, alias),
                PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                PackageManager.DONT_KILL_APP,
            )
        }
    }
}
