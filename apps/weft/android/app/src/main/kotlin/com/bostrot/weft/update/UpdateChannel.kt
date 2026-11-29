package com.bostrot.weft.update

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

/// The Android end of `android_updates.dart`: who installed Sennit, which
/// APK fits this phone, the background check, and handing a verified APK to
/// the system installer.
///
/// Installing needs REQUEST_INSTALL_PACKAGES, which only the release-page
/// build declares: the Play build's manifest removes it (`src/play/`), so
/// there this refuses before it starts, whatever Dart asks.
object UpdateChannel {
    private const val NAME = "com.bostrot.weft/update"

    fun register(activity: Activity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "installer" -> result.success(installer(activity))
                "abis" -> result.success(Build.SUPPORTED_ABIS.toList())
                "schedule" -> {
                    UpdateCheckWorker.schedule(
                        activity,
                        enabled = call.argument<Boolean>("enabled") ?: true,
                        beta = call.argument<Boolean>("beta") ?: false,
                    )
                    result.success(null)
                }
                "notify" -> {
                    val version = call.argument<String>("version")
                    if (version == null) {
                        result.error("bad_args", "version is required", null)
                    } else {
                        UpdateNotifier.notifyOnce(activity, version, call.argument<String>("notes") ?: "")
                        result.success(null)
                    }
                }
                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("bad_args", "path is required", null)
                    } else {
                        result.success(install(activity, File(path)))
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun installer(activity: Activity): String? = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            activity.packageManager.getInstallSourceInfo(activity.packageName).installingPackageName
        } else {
            @Suppress("DEPRECATION")
            activity.packageManager.getInstallerPackageName(activity.packageName)
        }
    } catch (e: Exception) {
        null
    }

    /// `started`, `needs_permission`, `rejected` (not Sennit, or another
    /// signing key), or why it could not.
    private fun install(activity: Activity, apk: File): String {
        val pm = activity.packageManager
        if (!declares(activity, Manifest.permission.REQUEST_INSTALL_PACKAGES)) return "unsupported"
        if (!apk.canonicalPath.startsWith(activity.cacheDir.canonicalPath)) return "outside_cache"
        val archive = archiveInfo(pm, apk.path) ?: return "rejected"
        val installed = installedInfo(pm, activity.packageName)
        if (archive.packageName != activity.packageName) return "rejected"
        if (signers(archive).isEmpty() || signers(archive) != signers(installed)) return "rejected"
        if (versionCode(archive) <= versionCode(installed)) return "older"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !pm.canRequestPackageInstalls()) {
            activity.startActivity(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${activity.packageName}"),
                ),
            )
            return "needs_permission"
        }
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", apk)
        activity.startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK),
        )
        return "started"
    }

    private fun declares(activity: Activity, permission: String): Boolean {
        val info = activity.packageManager.getPackageInfo(activity.packageName, PackageManager.GET_PERMISSIONS)
        return info.requestedPermissions?.contains(permission) == true
    }

    private val signatureFlag =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            @Suppress("DEPRECATION")
            PackageManager.GET_SIGNATURES
        }

    private fun archiveInfo(pm: PackageManager, path: String): PackageInfo? =
        pm.getPackageArchiveInfo(path, signatureFlag)

    private fun installedInfo(pm: PackageManager, name: String): PackageInfo =
        pm.getPackageInfo(name, signatureFlag)

    /// SHA-256 of each signing certificate.
    private fun signers(info: PackageInfo): Set<String> {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.let {
                if (it.hasMultipleSigners()) it.apkContentsSigners else it.signingCertificateHistory
            }
        } else {
            @Suppress("DEPRECATION")
            info.signatures
        } ?: return emptySet()
        val sha = MessageDigest.getInstance("SHA-256")
        return signatures.map { sig -> sha.digest(sig.toByteArray()).joinToString("") { "%02x".format(it) } }.toSet()
    }

    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
}

/// Its own subclass, so the manifest entry never collides with a plugin's
/// `FileProvider`: it serves only the downloaded APK to the installer.
class UpdateFileProvider : FileProvider()
