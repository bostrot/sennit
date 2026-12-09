import 'package:weft_transcribe/weft_transcribe.dart';

/// The browser build's stand-in for the Cohere provider. See
/// `local_cohere.dart`.
class LocalCohereProvider implements TranscriptionProvider {
  LocalCohereProvider({required this.modelPath});

  /// Never: the browser cannot load the native runtime.
  static bool get runtimeAvailable => false;

  final String modelPath;

  @override
  String get id => 'local-cohere';

  @override
  String get displayName => 'On-device (Cohere Nano)';

  @override
  Future<Transcript> transcribe(TranscriptionRequest request) =>
      throw UnsupportedError('On-device transcription needs the app');

  @override
  void dispose() {}
}
