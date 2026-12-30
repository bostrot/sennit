package com.bostrot.weft

import android.content.Context
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/// `com.bostrot.weft/photo_library`: photos taken in Sennit into the gallery,
/// as an album of their own under Pictures.
///
/// From Android 10 on MediaStore takes a new picture from any app without a
/// permission. Before that it needs one for the whole shared storage, which
/// Sennit does not ask for, so there `isSupported` is false and the switch is
/// not shown.
object PhotoLibraryChannel {
    private const val NAME = "com.bostrot.weft/photo_library"
    private val FOLDER = "${Environment.DIRECTORY_PICTURES}/Sennit"

    fun register(context: Context, engine: FlutterEngine) {
        val app = context.applicationContext
        val main = Handler(Looper.getMainLooper())
        val supported = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "isSupported", "requestAccess" -> result.success(supported)
                "addPhoto" -> {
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
                    Thread {
                        val error = try {
                            SaveFileChannel.insert(
                                app,
                                File(path),
                                name,
                                SaveFileChannel.mimeTypeFor(name, "image/jpeg"),
                                MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY),
                                FOLDER,
                            )
                            null
                        } catch (e: Exception) {
                            // The message would name the file; only the code goes back.
                            SaveFileChannel.codeFor(e)
                        }
                        main.post {
                            if (error == null) result.success(null) else result.error(error, null, null)
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }
}
