import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:weft/services/transcription/local_cohere.dart';
import 'package:weft/services/transcription/local_whisper.dart';
import 'package:weft_transcribe/weft_transcribe.dart';

/// The on-device voice models in the real app, side by side: each clip in
/// [_clips] goes through Cohere Nano and through Whisper, and the speed (times
/// real time) and word error rate against the clip's reference are printed.
///
///   cd apps/weft
///   flutter test integration_test/perf/voice_transcription_test.dart -d DEVICE \
///     --dart-define=VOICE_CLIPS=/path/to/clips \
///     --dart-define=COHERE_MODEL=/path/to/cohere-transcribe-2-nano-q5_k.gguf \
///     --dart-define=WHISPER_MODEL=/path/to/ggml-small-q5_1.bin
///
/// The clips folder holds the audio and a `manifest.json` listing
/// `{file, language, seconds, reference}` for each. On a simulator the paths
/// can be ones on the Mac; on an Android device, put the files under
/// `/sdcard/Android/data/com.bostrot.weft/files/`. Skipped without them.
const String _clips = String.fromEnvironment('VOICE_CLIPS');
const String _cohere = String.fromEnvironment('COHERE_MODEL');
const String _whisper = String.fromEnvironment('WHISPER_MODEL');

/// `false` runs Cohere Nano on the CPU on a Mac too, the path phones take.
const bool _cohereGpu = bool.fromEnvironment('COHERE_GPU', defaultValue: true);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Cohere Nano and Whisper on the same voice messages',
    (tester) async {
      final manifest =
          (jsonDecode(File('$_clips/manifest.json').readAsStringSync()) as List)
              .cast<Map<String, dynamic>>();
      final engines = <String, TranscriptionProvider>{
        if (_cohere.isNotEmpty)
          'cohere-nano': LocalCohereProvider(
            modelPath: _cohere,
            useGpu: _cohereGpu,
          ),
        if (_whisper.isNotEmpty)
          'whisper': LocalWhisperProvider(modelPath: _whisper),
      };

      for (final MapEntry(key: name, value: engine) in engines.entries) {
        final errors = <String, (int, int)>{};
        final speed = <String, (double, double)>{};
        // The first clip once more, untimed: it pays for loading the model.
        final first = manifest.first;
        await tester.runAsync(
          () => engine.transcribe(_request(first, first['language'] as String)),
        );
        for (final clip in manifest) {
          final language = clip['language'] as String;
          final watch = Stopwatch()..start();
          final transcript = await tester.runAsync(
            () => engine.transcribe(_request(clip, language)),
          );
          watch.stop();
          final seconds = watch.elapsedMilliseconds / 1000;
          final (edits, words) = wordErrors(
            clip['reference'] as String,
            transcript!.text,
          );
          final (e, w) = errors[language] ?? (0, 0);
          errors[language] = (e + edits, w + words);
          final (audio, spent) = speed[language] ?? (0.0, 0.0);
          speed[language] = (
            audio + (clip['seconds'] as num).toDouble(),
            spent + seconds,
          );
          debugPrint(
            'voice-bench $name ${clip['file']} ${seconds.toStringAsFixed(2)}s '
            'wer=${(100 * edits / words).toStringAsFixed(1)}% '
            '"${transcript.text}"',
          );
        }
        for (final language in errors.keys) {
          final (edits, words) = errors[language]!;
          final (audio, spent) = speed[language]!;
          debugPrint(
            'voice-bench-summary $name $language '
            'wer=${(100 * edits / words).toStringAsFixed(1)}% '
            'speed=${(audio / spent).toStringAsFixed(1)}x '
            'audio=${audio.toStringAsFixed(0)}s '
            'time=${spent.toStringAsFixed(1)}s',
          );
        }
        engine.dispose();
      }
    },
    skip: _clips.isEmpty || (_cohere.isEmpty && _whisper.isEmpty),
    timeout: const Timeout(Duration(minutes: 30)),
  );
}

TranscriptionRequest _request(Map<String, dynamic> clip, String language) =>
    TranscriptionRequest(
      audio: Uint8List.fromList(
        File('$_clips/${clip['file']}').readAsBytesSync(),
      ),
      filename: clip['file'] as String,
      languageHint: language,
    );

/// Word-level edit distance between [reference] and [hypothesis], after
/// lower-casing and dropping punctuation, and the reference's word count.
(int, int) wordErrors(String reference, String hypothesis) {
  List<String> words(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r"[^\p{L}\p{N}' ]+", unicode: true), ' ')
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  final ref = words(reference);
  final hyp = words(hypothesis);
  var previous = List<int>.generate(hyp.length + 1, (i) => i);
  for (var i = 1; i <= ref.length; i++) {
    final current = List<int>.filled(hyp.length + 1, 0)..[0] = i;
    for (var j = 1; j <= hyp.length; j++) {
      final substitution = previous[j - 1] + (ref[i - 1] == hyp[j - 1] ? 0 : 1);
      current[j] = [
        previous[j] + 1,
        current[j - 1] + 1,
        substitution,
      ].reduce((a, b) => a < b ? a : b);
    }
    previous = current;
  }
  return (previous[hyp.length], ref.length);
}
