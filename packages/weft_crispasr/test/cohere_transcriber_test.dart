import 'dart:io';

import 'package:test/test.dart';
import 'package:weft_crispasr/weft_crispasr.dart';

/// Runs against the library the build hook just compiled for this machine.
///
/// With `WEFT_COHERE_MODEL` set to a Cohere Transcribe 2 GGUF and
/// `WEFT_COHERE_AUDIO` to a voice message, it also transcribes that message.
void main() {
  test('the build hook bundled the pinned runtime', () {
    expect(CohereTranscriber.isAvailable, isTrue);
    expect(CohereTranscriber.version, '0.8.57');
  });

  test('a file that is not a model is refused, not crashed on', () async {
    final dir = await Directory.systemTemp.createTemp('weft_crispasr');
    addTearDown(() => dir.delete(recursive: true));
    final bogus = File('${dir.path}/not-a-model.gguf')
      ..writeAsStringSync('nothing');

    await expectLater(
      CohereTranscriber.load(bogus.path),
      throwsA(isA<CohereTranscriberException>()),
    );
  });

  final model = Platform.environment['WEFT_COHERE_MODEL'];
  final audio = Platform.environment['WEFT_COHERE_AUDIO'];
  test(
    'transcribes a voice message',
    () async {
      final transcriber = await CohereTranscriber.load(model!);
      addTearDown(transcriber.close);
      final text = await transcriber.transcribeFile(audio!);
      expect(text.trim(), isNotEmpty);
    },
    skip: model == null || audio == null
        ? 'set WEFT_COHERE_MODEL and WEFT_COHERE_AUDIO'
        : false,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
