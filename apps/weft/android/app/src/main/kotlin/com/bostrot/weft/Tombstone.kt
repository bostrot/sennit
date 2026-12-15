package com.bostrot.weft

/// The useful part of a native crash's tombstone, for the debug log.
///
/// From Android 12 `ApplicationExitInfo.getTraceInputStream()` hands a native
/// crash over as the `Tombstone` protobuf of AOSP's
/// `system/core/debuggerd/proto/tombstone.proto`. Without it a native abort is
/// one line — "CRASH_NATIVE · status 6" — and says nothing about whether it
/// came from WebRTC, the crypto library or the engine. A protobuf library is a
/// dependency for a dozen fields, so this reads the wire format directly and
/// keeps only what names the place: the signal, the abort message, the crashing
/// thread and its frames (library and function, never memory or registers).
object Tombstone {
    private const val MAX_FRAMES = 24

    // Field numbers from tombstone.proto.
    private const val TOMBSTONE_TID = 6
    private const val TOMBSTONE_SIGNAL = 10
    private const val TOMBSTONE_ABORT_MESSAGE = 14
    private const val TOMBSTONE_CAUSES = 15
    private const val TOMBSTONE_THREADS = 16
    private const val SIGNAL_NAME = 2
    private const val SIGNAL_CODE_NAME = 4
    private const val CAUSE_HUMAN_READABLE = 1
    private const val THREAD_ID = 1
    private const val THREAD_NAME = 2
    private const val THREAD_BACKTRACE = 4
    private const val FRAME_REL_PC = 1
    private const val FRAME_FUNCTION_NAME = 4
    private const val FRAME_FUNCTION_OFFSET = 5
    private const val FRAME_FILE_NAME = 6

    /// The summary as indented lines, or empty when [bytes] is not a
    /// tombstone this can read.
    fun summarize(bytes: ByteArray): String = try {
        describe(bytes)
    } catch (_: Throwable) {
        ""
    }

    private fun describe(bytes: ByteArray): String {
        var tid = -1L
        var signal = ""
        var abort = ""
        val causes = mutableListOf<String>()
        val threads = mutableListOf<ByteArray>()
        Reader(bytes).forEachField { field, reader ->
            when (field) {
                TOMBSTONE_TID -> tid = reader.varint()
                TOMBSTONE_SIGNAL -> signal = signalName(reader.bytes())
                TOMBSTONE_ABORT_MESSAGE -> abort = reader.string()
                TOMBSTONE_CAUSES -> Reader(reader.bytes()).forEachField { f, r ->
                    if (f == CAUSE_HUMAN_READABLE) causes.add(r.string()) else r.skip()
                }
                // A map<uint32, Thread>: entries of key = 1, value = 2.
                TOMBSTONE_THREADS -> Reader(reader.bytes()).forEachField { f, r ->
                    if (f == 2) threads.add(r.bytes()) else r.skip()
                }
                else -> reader.skip()
            }
        }

        val lines = mutableListOf<String>()
        if (signal.isNotEmpty()) lines.add("signal $signal")
        if (abort.isNotEmpty()) lines.add("abort: ${abort.take(400)}")
        causes.take(2).forEach { lines.add("cause: ${it.take(200)}") }
        val crashing = threads.firstOrNull { threadId(it) == tid } ?: threads.firstOrNull()
        if (crashing != null) lines.addAll(thread(crashing))
        return lines.joinToString("\n") { "  $it" }
    }

    private fun signalName(bytes: ByteArray): String {
        var name = ""
        var code = ""
        Reader(bytes).forEachField { field, reader ->
            when (field) {
                SIGNAL_NAME -> name = reader.string()
                SIGNAL_CODE_NAME -> code = reader.string()
                else -> reader.skip()
            }
        }
        return if (code.isEmpty()) name else "$name ($code)"
    }

    private fun threadId(bytes: ByteArray): Long {
        var id = -2L
        Reader(bytes).forEachField { field, reader ->
            if (field == THREAD_ID) id = reader.varint() else reader.skip()
        }
        return id
    }

    private fun thread(bytes: ByteArray): List<String> {
        var name = ""
        val frames = mutableListOf<String>()
        Reader(bytes).forEachField { field, reader ->
            when (field) {
                THREAD_NAME -> name = reader.string()
                THREAD_BACKTRACE -> {
                    val frame = frame(reader.bytes())
                    if (frames.size < MAX_FRAMES) frames.add(frame)
                }
                else -> reader.skip()
            }
        }
        return listOf("thread \"$name\"") +
            frames.mapIndexed { i, frame -> "#${i.toString().padStart(2, '0')} $frame" }
    }

    private fun frame(bytes: ByteArray): String {
        var pc = 0L
        var function = ""
        var offset = 0L
        var file = ""
        Reader(bytes).forEachField { field, reader ->
            when (field) {
                FRAME_REL_PC -> pc = reader.varint()
                FRAME_FUNCTION_NAME -> function = reader.string()
                FRAME_FUNCTION_OFFSET -> offset = reader.varint()
                FRAME_FILE_NAME -> file = reader.string()
                else -> reader.skip()
            }
        }
        // The library's name, not its install path: the path carries a random
        // directory and says nothing the name does not.
        val library = file.substringAfterLast('/').ifEmpty { "?" }
        val where = if (function.isEmpty()) {
            "pc 0x${java.lang.Long.toHexString(pc)}"
        } else {
            "$function+$offset"
        }
        return "$library $where"
    }

    /// Protobuf's wire format, as far as a tombstone needs it.
    private class Reader(private val data: ByteArray) {
        private var pos = 0
        private var wireType = 0

        fun forEachField(block: (Int, Reader) -> Unit) {
            while (pos < data.size) {
                val key = varint()
                wireType = (key and 7).toInt()
                val before = pos
                block((key ushr 3).toInt(), this)
                // A handler that read nothing has skipped nothing either.
                if (pos == before) skip()
            }
        }

        fun varint(): Long {
            var result = 0L
            var shift = 0
            while (true) {
                val b = data[pos++].toInt()
                result = result or ((b and 0x7f).toLong() shl shift)
                if (b and 0x80 == 0) return result
                shift += 7
                if (shift > 63) throw IllegalStateException("varint")
            }
        }

        fun bytes(): ByteArray {
            val length = varint().toInt()
            if (length < 0 || pos + length > data.size) throw IllegalStateException("length")
            return data.copyOfRange(pos, pos + length).also { pos += length }
        }

        fun string(): String = String(bytes(), Charsets.UTF_8)

        fun skip() {
            when (wireType) {
                0 -> varint()
                1 -> pos += 8
                2 -> bytes()
                5 -> pos += 4
                else -> throw IllegalStateException("wire type $wireType")
            }
        }
    }
}
