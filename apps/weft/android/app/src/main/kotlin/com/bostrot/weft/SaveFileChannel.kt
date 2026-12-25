package com.bostrot.weft

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.system.ErrnoException
import android.system.OsConstants
import android.webkit.MimeTypeMap
import androidx.annotation.RequiresApi
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

/// `com.bostrot.weft/save_file`: a received attachment into Downloads.
///
/// Through MediaStore's Downloads collection, which from Android 10 on takes
/// a new file from any app without a storage permission and shows it in Files
/// and the Downloads app at once. Below Android 10 there is no such
/// collection without a permission, so `unsupported` sends Dart to the share
/// sheet instead.
///
/// Answers where the file went (`Download/notes.txt`, with the name MediaStore
/// settled on when one was taken), or an error code Dart turns into the
/// reason it shows: `no_space`, `write_failed`.
object SaveFileChannel {
    private const val NAME = "com.bostrot.weft/save_file"

    fun register(context: Context, engine: FlutterEngine) {
        val app = context.applicationContext
        val main = Handler(Looper.getMainLooper())
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            if (call.method != "saveToDownloads") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                result.error("unsupported", null, null)
                return@setMethodCallHandler
            }
            val path = call.argument<String>("path")
            val name = call.argument<String>("name")
            if (path == null || name.isNullOrBlank()) {
                result.error("bad_arguments", null, null)
                return@setMethodCallHandler
            }
            val mimeType = call.argument<String>("mimeType")
            // A file may be hundreds of megabytes: copied off the main thread.
            Thread {
                val outcome = try {
                    Result.success(saveToDownloads(app, File(path), name, mimeType))
                } catch (e: Exception) {
                    Result.failure(e)
                }
                main.post {
                    outcome.fold(
                        onSuccess = { result.success(it) },
                        // The message would name the file; only the code goes back.
                        onFailure = { result.error(codeFor(it), null, null) },
                    )
                }
            }.start()
        }
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun saveToDownloads(context: Context, source: File, name: String, mimeType: String?): String {
        val stored = insert(
            context,
            source,
            name,
            mimeTypeFor(name, mimeType),
            MediaStore.Downloads.EXTERNAL_CONTENT_URI,
            Environment.DIRECTORY_DOWNLOADS,
        )
        return "${Environment.DIRECTORY_DOWNLOADS}/$stored"
    }

    /// Copies [source] into [collection] under [folder], and answers the name
    /// it ended up with.
    @RequiresApi(Build.VERSION_CODES.Q)
    internal fun insert(
        context: Context,
        source: File,
        name: String,
        mimeType: String,
        collection: Uri,
        folder: String,
    ): String {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
            put(MediaStore.MediaColumns.RELATIVE_PATH, folder)
            // Hidden from other apps until every byte is written.
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = resolver.insert(collection, values)
            ?: throw IOException("MediaStore refused the new file")
        try {
            val out = resolver.openOutputStream(uri) ?: throw IOException("no output stream")
            out.use { sink -> source.inputStream().use { it.copyTo(sink) } }
            resolver.update(
                uri,
                ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) },
                null,
                null,
            )
        } catch (e: Exception) {
            // No half file left behind.
            resolver.delete(uri, null, null)
            throw e
        }
        // A second `notes.txt` is stored as `notes (1).txt`; say the real one.
        val stored = resolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)
            ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
        return stored ?: name
    }

    /// The type the name's own extension stands for, ahead of the sniffed one:
    /// MediaStore appends the extension of the type it is given when the two
    /// disagree, and `server.log` sniffed as text would become `server.log.txt`.
    internal fun mimeTypeFor(name: String, sniffed: String?): String {
        val extension = name.substringAfterLast('.', "").lowercase()
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
            ?: sniffed
            ?: "application/octet-stream"
    }

    internal fun codeFor(error: Throwable): String {
        var cause: Throwable? = error
        while (cause != null) {
            if (cause is ErrnoException && cause.errno == OsConstants.ENOSPC) return "no_space"
            if (cause.message?.contains("ENOSPC") == true ||
                cause.message?.contains("No space left", ignoreCase = true) == true
            ) {
                return "no_space"
            }
            cause = cause.cause
        }
        return "write_failed"
    }
}
