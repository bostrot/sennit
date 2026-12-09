import 'transcription_provider.dart';

/// Thrown when no provider at hand transcribes the language asked for.
///
/// Typed, so the app can say so in the reader's language and name the
/// language, rather than show an engine's English message.
class UnsupportedTranscriptionLanguage extends TranscriptionException {
  const UnsupportedTranscriptionLanguage(this.language)
    : super('No on-device model here transcribes "$language"');

  /// The ISO-639-1 code that was asked for.
  final String language;
}

/// Sends each clip to [primary] when it speaks the clip's language, and to
/// [fallback] when it does not.
///
/// For a model trained on a fixed set of languages, such as Cohere
/// Transcribe: asked for a language outside [primaryLanguages] it would not
/// refuse, it would write confident nonsense in one of its own. A clip with
/// no language hint goes to [primary], which detects the language itself.
/// Without a [fallback] such a clip fails with
/// [UnsupportedTranscriptionLanguage].
class LanguageRoutingProvider implements TranscriptionProvider {
  LanguageRoutingProvider({
    required this.primary,
    required this.primaryLanguages,
    this.fallback,
    this.defaultLanguage,
  });

  final TranscriptionProvider primary;
  final Set<String> primaryLanguages;
  final TranscriptionProvider? fallback;

  /// The language set in Settings, used when a request carries none.
  final String? defaultLanguage;

  @override
  String get id => primary.id;

  @override
  String get displayName => primary.displayName;

  /// Who transcribes a clip in [language] (null: detect it), or null when
  /// nobody here can.
  TranscriptionProvider? providerFor(String? language) {
    final code = _baseLanguage(language ?? defaultLanguage);
    if (code == null || primaryLanguages.contains(code)) return primary;
    return fallback;
  }

  @override
  Future<Transcript> transcribe(TranscriptionRequest request) async {
    final language = request.languageHint ?? defaultLanguage;
    final provider = providerFor(language);
    if (provider == null) {
      throw UnsupportedTranscriptionLanguage(_baseLanguage(language)!);
    }
    return provider.transcribe(
      language == request.languageHint
          ? request
          : TranscriptionRequest(
              audio: request.audio,
              filename: request.filename,
              mimeType: request.mimeType,
              languageHint: language,
              prompt: request.prompt,
            ),
    );
  }

  @override
  void dispose() {
    primary.dispose();
    fallback?.dispose();
  }
}

/// `de` from `de`, `de-AT` or `de_AT`; null for nothing or "auto".
String? _baseLanguage(String? language) {
  if (language == null) return null;
  final code = language.trim().toLowerCase().split(RegExp('[-_]')).first;
  return code.isEmpty || code == 'auto' ? null : code;
}
