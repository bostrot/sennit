package com.bostrot.weft

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.Process
import androidx.annotation.OptIn
import androidx.annotation.RequiresApi
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.container.Mp4OrientationData
import androidx.media3.effect.FrameDropEffect
import androidx.media3.effect.Presentation
import androidx.media3.transformer.AudioEncoderSettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.InAppMp4Muxer
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

/// Photos and videos made smaller before they are sent, with the phone's own
/// decoders and encoders: `com.bostrot.weft/media_shrink`.
///
/// What to do is decided in Dart (`weft_attachments`); this only does it, off
/// the main thread and at a lower priority, and never writes metadata: no
/// location, no camera, no titles. The upload queue's foreground service is
/// what keeps the process alive meanwhile.
object MediaShrinkChannel {
    private const val NAME = "com.bostrot.weft/media_shrink"

    private val main = Handler(Looper.getMainLooper())

    /// One photo at a time. A phone decoding four 48-megapixel pictures at
    /// once is a phone out of memory.
    private val photos = Executors.newSingleThreadExecutor { work ->
        Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
            work.run()
        }, "shrink-photo")
    }

    /// The transformer's own thread; its codecs bring theirs.
    private val videos by lazy {
        HandlerThread("shrink-video", Process.THREAD_PRIORITY_BACKGROUND).apply { start() }
    }

    fun register(context: Context, engine: FlutterEngine) {
        val app = context.applicationContext
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, NAME)
        val shrinker = VideoShrinker(app, videos.looper, main, channel)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "photo" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val edge = call.argument<Int>("edge")
                    val quality = call.argument<Int>("quality") ?: 85
                    val maxBytes = call.argument<Int>("maxBytes")
                    photos.execute {
                        val shrunk = try {
                            bytes?.let { shrinkPhoto(it, edge, quality, maxBytes) }
                        } catch (e: Exception) {
                            null
                        } catch (e: OutOfMemoryError) {
                            // An old phone and a very large picture: it goes as it is.
                            null
                        }
                        main.post { result.success(shrunk) }
                    }
                }
                "videoInfo" -> {
                    val path = call.argument<String>("path")
                    photos.execute {
                        val info = path?.let(::videoInfo)
                        main.post { result.success(info) }
                    }
                }
                "video" -> shrinker.start(call, result)
                "cancel" -> {
                    call.argument<String>("id")?.let(shrinker::cancel)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /// [bytes] as an upright sRGB JPEG, or null when they will not decode or
    /// cannot be brought under [maxBytes].
    private fun shrinkPhoto(bytes: ByteArray, edge: Int?, quality: Int, maxBytes: Int?): ByteArray? {
        var bitmap =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                decode(bytes, edge)
            } else {
                decodeLegacy(bytes, edge)
            } ?: return null
        var compression = quality
        // The same rounds as the Dart encoder: quality first, size after.
        repeat(8) {
            while (true) {
                val out = ByteArrayOutputStream()
                if (!bitmap.compress(Bitmap.CompressFormat.JPEG, compression, out)) return null
                if (maxBytes == null || out.size() <= maxBytes) return out.toByteArray()
                if (compression <= 60) break
                compression = max(60, compression - 10)
            }
            bitmap = Bitmap.createScaledBitmap(
                bitmap,
                max(1, bitmap.width * 3 / 4),
                max(1, bitmap.height * 3 / 4),
                true,
            )
        }
        return null
    }

    /// Turns the picture upright by itself, and reads HEIC and AVIF where the
    /// phone does.
    @RequiresApi(Build.VERSION_CODES.P)
    private fun decode(bytes: ByteArray, edge: Int?): Bitmap? {
        val source = ImageDecoder.createSource(ByteBuffer.wrap(bytes))
        val bitmap = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            // The ordinary colour range: a messenger that drops the colour
            // profile would show a wide or HDR one pale.
            decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
            val longest = max(info.size.width, info.size.height)
            if (edge != null && longest > edge) {
                val scale = edge.toFloat() / longest
                decoder.setTargetSize(
                    max(1, (info.size.width * scale).roundToInt()),
                    max(1, (info.size.height * scale).roundToInt()),
                )
            }
        }
        // The second, brighter picture an HDR photo carries: extra bytes that
        // the other messengers drop.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) bitmap.gainmap = null
        return opaque(bitmap)
    }

    /// Before Android 9.
    private fun decodeLegacy(bytes: ByteArray, edge: Int?): Bitmap? {
        val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, size)
        val longest = max(size.outWidth, size.outHeight)
        if (longest <= 0) return null
        val options = BitmapFactory.Options()
        if (edge != null) {
            var sample = 1
            while (longest / (sample * 2) >= edge) sample *= 2
            options.inSampleSize = sample
        }
        val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options) ?: return null
        val orientation = ExifInterface(ByteArrayInputStream(bytes))
            .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
        }
        val now = max(decoded.width, decoded.height)
        if (edge != null && now > edge) {
            val scale = edge.toFloat() / now
            matrix.postScale(scale, scale)
        }
        val upright =
            if (matrix.isIdentity) {
                decoded
            } else {
                Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
            }
        return opaque(upright)
    }

    /// JPEG has no transparency and would fill it black; white is what a page
    /// behind the picture would be.
    private fun opaque(bitmap: Bitmap): Bitmap {
        if (!bitmap.hasAlpha()) return bitmap
        val out = Bitmap.createBitmap(bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888)
        Canvas(out).apply {
            drawColor(Color.WHITE)
            drawBitmap(bitmap, 0f, 0f, null)
        }
        return out
    }

    /// The size as shown, the length and whether there is sound; null for a
    /// file this phone cannot read.
    private fun videoInfo(path: String): Map<String, Any>? {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            fun number(key: Int) = retriever.extractMetadata(key)?.toIntOrNull()
            val width = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH) ?: return null
            val height = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT) ?: return null
            val duration = number(MediaMetadataRetriever.METADATA_KEY_DURATION) ?: return null
            val rotation = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION) ?: 0
            val turned = rotation % 180 != 0
            mapOf(
                "width" to if (turned) height else width,
                "height" to if (turned) width else height,
                "durationMs" to duration,
                "hasAudio" to
                    (retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes"),
            )
        } catch (e: Exception) {
            null
        } finally {
            retriever.release()
        }
    }
}

/// Videos re-encoded as H.264 and AAC in an MP4, one after the other.
@OptIn(UnstableApi::class)
private class VideoShrinker(
    private val context: Context,
    looper: Looper,
    private val main: Handler,
    private val channel: MethodChannel,
) {
    private class Job(val id: String, val call: MethodCall, val result: MethodChannel.Result) {
        var transformer: Transformer? = null
    }

    /// Everything below is touched on this thread only.
    private val worker = Handler(looper)
    private val waiting = ArrayDeque<Job>()
    private var current: Job? = null

    fun start(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")
        if (id == null || call.argument<String>("path") == null || call.argument<String>("out") == null) {
            result.error("bad_args", null, null)
            return
        }
        worker.post {
            waiting.addLast(Job(id, call, result))
            next()
        }
    }

    fun cancel(id: String) {
        worker.post {
            val job = current
            if (job?.id == id) {
                job.transformer?.cancel()
                finish(job, "cancelled", null)
            } else {
                val queued = waiting.firstOrNull { it.id == id } ?: return@post
                waiting.remove(queued)
                main.post { queued.result.error("cancelled", null, null) }
            }
        }
    }

    private fun next() {
        if (current != null) return
        val job = waiting.removeFirstOrNull() ?: return
        current = job
        try {
            export(job)
        } catch (e: Exception) {
            finish(job, "failed", e.javaClass.simpleName)
        }
    }

    private fun export(job: Job) {
        val call = job.call
        val out = call.argument<String>("out")!!
        val width = call.argument<Int>("width")!!
        val height = call.argument<Int>("height")!!
        val videoBitrate = call.argument<Int>("videoBitrate")!!
        val audioBitrate = call.argument<Int>("audioBitrate") ?: 0
        val frameRate = call.argument<Int>("frameRate") ?: 30

        val encoders = DefaultEncoderFactory.Builder(context)
            .setRequestedVideoEncoderSettings(
                VideoEncoderSettings.Builder().setBitrate(videoBitrate).build(),
            )
        if (audioBitrate > 0) {
            encoders.setRequestedAudioEncoderSettings(
                AudioEncoderSettings.Builder().setBitrate(audioBitrate).build(),
            )
        }
        val transformer = Transformer.Builder(context)
            .setLooper(worker.looper)
            .setVideoMimeType(MimeTypes.VIDEO_H264)
            .setAudioMimeType(MimeTypes.AUDIO_AAC)
            .setEncoderFactory(encoders.build())
            // The muxer copies what the camera wrote about the video, where it
            // was filmed among it. Only which way up it goes may stay.
            .setMuxerFactory(
                InAppMp4Muxer.Factory { entries -> entries.retainAll { it is Mp4OrientationData } },
            )
            .addListener(
                object : Transformer.Listener {
                    override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                        finish(job, null, null)
                    }

                    override fun onError(
                        composition: Composition,
                        exportResult: ExportResult,
                        exportException: ExportException,
                    ) {
                        // The code's name, never the message: that may name the file.
                        finish(job, "failed", exportException.errorCodeName)
                    }
                },
            )
            .build()
        job.transformer = transformer

        val video = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(File(call.argument<String>("path")!!))))
            .setEffects(
                Effects(
                    emptyList(),
                    listOf(
                        FrameDropEffect.createDefaultFrameDropEffect(frameRate.toFloat()),
                        Presentation.createForWidthAndHeight(
                            width,
                            height,
                            Presentation.LAYOUT_SCALE_TO_FIT_WITH_CROP,
                        ),
                    ),
                ),
            )
            .build()
        val composition = Composition.Builder(EditedMediaItemSequence.Builder(video).build())
            // HDR brought down to the ordinary range: played as if it were,
            // it looks washed out.
            .setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
            .build()
        transformer.start(composition, out)
        reportProgress(job, transformer)
    }

    private fun reportProgress(job: Job, transformer: Transformer) {
        if (current !== job) return
        val holder = ProgressHolder()
        if (transformer.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) {
            val fraction = holder.progress / 100.0
            main.post { channel.invokeMethod("progress", mapOf("id" to job.id, "fraction" to fraction)) }
        }
        worker.postDelayed({ reportProgress(job, transformer) }, 300)
    }

    private fun finish(job: Job, error: String?, message: String?) {
        if (current !== job) return
        current = null
        if (error != null) File(job.call.argument<String>("out")!!).delete()
        main.post {
            if (error == null) job.result.success(null) else job.result.error(error, message, null)
        }
        next()
    }
}
