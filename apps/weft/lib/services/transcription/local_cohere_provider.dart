import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:weft_crispasr/weft_crispasr.dart';
import 'package:weft_transcribe/weft_transcribe.dart';

/// Transcribes on this device with Cohere Transcribe 2 Nano, on CrispASR.
///
/// The same promise as the Whisper provider — the audio never leaves the
/// phone — with a model that is more accurate in the 14 languages it was
/// trained on. It is always wrapped in a [LanguageRoutingProvider], which
/// keeps clips in other languages away from it.
///
/// CrispASR decodes the voice message itself (Ogg/Opus, and AAC through the
/// platform), so no conversion step runs first.
class LocalCohereProvider implements TranscriptionProvider {
  LocalCohereProvider({required this.modelPath, this.useGpu = true});

  /// Whether this build carries the native runtime (not on the web, not on
  /// 32-bit Android, not in a build made without CMake).
  static bool get runtimeAvailable => CohereTranscriber.isAvailable;

  /// Absolute path to the GGUF on disk.
  final String modelPath;

  /// Metal on Apple platforms; elsewhere the library has only the CPU.
  final bool useGpu;

  /// How long the model stays loaded after the last voice note: the rule the
  /// Whisper provider and the on-device LLM follow.
  static const Duration idleRelease = Duration(minutes: 2);

  Future<CohereTranscriber>? _model;
  Timer? _idle;

  /// Voice notes being transcribed right now.
  int _busy = 0;

  /// Disposed while a voice note was still being transcribed: the model is
  /// released when that one finishes, the rule the Whisper provider follows.
  bool _disposed = false;

  @override
  String get id => 'local-cohere';

  @override
  String get displayName => 'On-device (Cohere Nano)';

  @override
  Future<Transcript> transcribe(TranscriptionRequest request) async {
    if (!File(modelPath).existsSync()) {
      throw const TranscriptionException(
        'The on-device model is not installed. Download it in '
        'Settings → Endpoints → Local models.',
      );
    }
    if (!runtimeAvailable) {
      throw const TranscriptionException(
        'This build cannot run Cohere Nano on the device',
      );
    }

    // Only the extension survives into the temp name, as in the Whisper
    // provider: it is what the decoder picks a format by, and a bridged voice
    // note's name often has none ("Voice message"), so the MIME type's one
    // stands in.
    final tempDir = await getTemporaryDirectory();
    final extension = p
        .extension(audioFilenameFor(request.filename, request.mimeType))
        .toLowerCase();
    final safeExtension = RegExp(r'^\.[a-z0-9]{1,5}$').hasMatch(extension)
        ? extension
        : '.ogg';
    final audioFile = File(
      p.join(
        tempDir.path,
        'weft-stt-${DateTime.now().microsecondsSinceEpoch}$safeExtension',
      ),
    );

    _idle?.cancel();
    _idle = null;
    _busy++;
    try {
      await audioFile.writeAsBytes(request.audio);
      final model = await (_model ??= CohereTranscriber.load(
        modelPath,
        useGpu: useGpu,
      ));
      final language = request.languageHint;
      final text = (await model.transcribeFile(
        audioFile.path,
        language: language == null || language.isEmpty ? null : language,
      )).trim();
      if (text.isEmpty) {
        throw const TranscriptionException(
          'Nothing recognisable in that recording',
        );
      }
      return Transcript(text: text, provider: id, language: language);
    } on TranscriptionException {
      rethrow;
    } on Object catch (e) {
      // A model that failed to load is not kept: the next tap tries again.
      if (_model case final pending?) {
        _model = null;
        unawaited(pending.then((m) => m.close(), onError: (_) {}));
      }
      throw TranscriptionException('On-device transcription failed: $e');
    } finally {
      _busy--;
      if (_busy == 0) {
        _idle = _disposed ? null : Timer(idleRelease, _release);
        if (_disposed) _release();
      }
      // The audio is a copy of a private message; it does not linger.
      if (audioFile.existsSync()) {
        try {
          await audioFile.delete();
        } on FileSystemException {
          // Best effort; the OS clears temp anyway.
        }
      }
    }
  }

  void _release() {
    _idle = null;
    final model = _model;
    _model = null;
    if (model == null) return;
    unawaited(
      model
          .then((m) => m.close())
          .catchError(
            (Object error) => debugPrint('weft: cohere release failed: $error'),
          ),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    if (_busy > 0) return;
    _idle?.cancel();
    _release();
  }
}
