import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';

import 'bindings.dart';

/// Why the native runtime refused.
class CohereTranscriberException implements Exception {
  const CohereTranscriberException(this.message);

  final String message;

  @override
  String toString() => 'CohereTranscriberException: $message';
}

/// A loaded Cohere Transcribe 2 model.
///
/// Loading and transcribing block for seconds, so both run on a worker
/// isolate; the model itself lives in native memory, which every isolate of
/// the process shares, so only its address travels between them. Calls are
/// serialised: one transcription at a time, and [close] waits for the one
/// in flight.
class CohereTranscriber {
  CohereTranscriber._(this._address);

  int _address;
  Future<void> _queue = Future<void>.value();

  /// Whether this build carries the native library. False on the web, on
  /// 32-bit devices, and in a build made without CMake.
  static bool get isAvailable => version != null;

  /// The CrispASR release the library was built from, or null without one.
  static String? get version {
    if (_version case final known?) return known.isEmpty ? null : known;
    try {
      _version = weftAsrVersion().toDartString();
    } on Object {
      _version = '';
    }
    return _version!.isEmpty ? null : _version;
  }

  static String? _version;

  /// Threads for the CPU path: the big cores of a phone, and no more than
  /// four anywhere, past which the decoder stops getting faster.
  static int get defaultThreads =>
      math.max(1, math.min(4, Platform.numberOfProcessors));

  /// Loads [modelPath], a Cohere Transcribe 2 GGUF. [useGpu] uses Metal on
  /// Apple platforms; elsewhere the library is built for the CPU.
  static Future<CohereTranscriber> load(
    String modelPath, {
    int? threads,
    bool useGpu = true,
  }) async {
    if (!isAvailable) {
      throw const CohereTranscriberException(
        'This build has no on-device Cohere runtime',
      );
    }
    final address = await _open(modelPath, threads ?? defaultThreads, useGpu);
    if (address == 0) {
      throw CohereTranscriberException('Could not load $modelPath');
    }
    return CohereTranscriber._(address);
  }

  bool get isClosed => _address == 0;

  /// Transcribes the audio file at [audioPath]: Ogg/Opus, WAV, MP3 or FLAC,
  /// and AAC where the platform decodes it. [language] is an ISO-639-1 code,
  /// or null to let the model detect it. [clean] drops fillers and false
  /// starts, which is how a voice message reads best.
  Future<String> transcribeFile(
    String audioPath, {
    String? language,
    bool clean = true,
  }) {
    final job = _queue.then((_) async {
      final address = _address;
      if (address == 0) {
        throw const CohereTranscriberException('The model is closed');
      }
      final (text, error) = await _runTranscribe(
        address,
        audioPath,
        language,
        clean,
      );
      if (text == null) throw CohereTranscriberException(error);
      return text;
    });
    _queue = job.then((_) {}, onError: (_) {});
    return job;
  }

  /// Frees the model once the transcription in flight, if any, is done.
  Future<void> close() {
    final job = _queue.then((_) {
      final address = _address;
      _address = 0;
      if (address != 0) weftAsrClose(Pointer.fromAddress(address));
    });
    _queue = job.then((_) {}, onError: (_) {});
    return job;
  }
}

// The isolate entry points live outside the class on purpose: a closure made
// inside a method captures `this`, and a transcriber holds a Future, which
// cannot be sent to another isolate.

Future<int> _open(String modelPath, int threads, bool useGpu) =>
    Isolate.run(() {
      final path = modelPath.toNativeUtf8();
      try {
        return weftAsrOpen(path, threads, useGpu ? 1 : 0).address;
      } finally {
        malloc.free(path);
      }
    });

Future<(String?, String)> _runTranscribe(
  int address,
  String audioPath,
  String? language,
  bool clean,
) => Isolate.run(() => _transcribe(address, audioPath, language, clean));

(String?, String) _transcribe(
  int address,
  String audioPath,
  String? language,
  bool clean,
) {
  const capacity = 256;
  final path = audioPath.toNativeUtf8();
  final lang = language == null ? nullptr : language.toNativeUtf8();
  final error = calloc<Char>(capacity);
  try {
    final result = weftAsrTranscribeFile(
      Pointer.fromAddress(address),
      path,
      lang,
      clean ? 1 : 0,
      error,
      capacity,
    );
    if (result == nullptr) {
      return (null, error.cast<Utf8>().toDartString());
    }
    try {
      return (result.toDartString(), '');
    } finally {
      weftAsrFreeString(result);
    }
  } finally {
    malloc.free(path);
    if (lang != nullptr) malloc.free(lang);
    calloc.free(error);
  }
}
