package com.bostrot.weft

import android.app.Activity
import android.os.Build
import android.view.View
import android.view.WindowManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// What the app lock and the screen shield need from Android that no plugin
/// covers: keeping the chats out of the recent-apps preview, out of capture
/// and out of the assistants that read the screen, and saying whether the
/// system biometric prompt can be shown at all.
object PrivacyChannel {
    private const val NAME = "com.bostrot.weft/privacy"

    /// The two reasons to hide, kept apart: before Android 13 both end in
    /// FLAG_SECURE, and turning one off must not lift the other.
    private var hideInRecents = false
    private var shield = false

    fun register(activity: Activity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "setHideInRecents" -> {
                    hideInRecents = call.argument<Boolean>("hide") ?: false
                    apply(activity)
                    result.success(null)
                }
                "setScreenShield" -> {
                    shield = call.argument<Boolean>("on") ?: false
                    apply(activity)
                    // Only iOS can tell a recording is running; here
                    // FLAG_SECURE has already blacked it out.
                    result.success(false)
                }
                // Before Android 9 the biometric library draws its own
                // fingerprint dialog, which needs an AppCompat theme this app
                // does not use; there the lock is PIN only.
                "canUseBiometrics" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
                else -> result.notImplemented()
            }
        }
    }

    private fun apply(activity: Activity) {
        val window = activity.window
        // Android 13 can leave the preview out and still allow screenshots.
        // Before that the only way is FLAG_SECURE, which blocks both.
        val modern = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
        if (modern) activity.setRecentsScreenshotEnabled(!(hideInRecents || shield))
        // FLAG_SECURE is what screenshots, screen recording, casting, the
        // recents thumbnail and an assistant's screenshot (Circle to Search,
        // Gemini's "ask about this screen") all honour.
        if (shield || (hideInRecents && !modern)) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }

        val root = window.decorView
        // Content capture is how on-device intelligence reads an app's text
        // without a screenshot.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            root.importantForContentCapture =
                if (shield) View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
                else View.IMPORTANT_FOR_CONTENT_CAPTURE_AUTO
        }
        // Accessibility services that are not accessibility tools — agents
        // driving the phone through the accessibility API — lose the text;
        // TalkBack, Switch Access and Voice Access keep it.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            root.setAccessibilityDataSensitive(
                if (shield) View.ACCESSIBILITY_DATA_SENSITIVE_YES
                else View.ACCESSIBILITY_DATA_SENSITIVE_AUTO,
            )
        }
        // Android 15 also asks the view itself, for its own screen-share
        // protection.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            root.setContentSensitivity(
                if (shield) View.CONTENT_SENSITIVITY_SENSITIVE
                else View.CONTENT_SENSITIVITY_AUTO,
            )
        }
    }
}
