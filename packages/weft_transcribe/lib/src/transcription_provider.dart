import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

/// Thrown when transcription fails in a way worth showing the user.
class TranscriptionException implements Exception {
  const TranscriptionException(
    this.message, {
    this.statusCode,
    this.retryable = false,
  });

  final String message;
  final int? statusCode;

  /// Whether retrying later could plausibly succeed. Rate limits and 5xx are
  /// retryable; a rejected API key is not, and retrying it just burns quota.
  final bool retryable;

  @override
  String toString() => 'TranscriptionException: $message';
}

/// Thrown when nothing can transcribe yet: the on-device model is not
/// downloaded, or no model or endpoint is set up at all.
///
/// Its own type so the app can say so in the reader's language and offer to
/// set it up, rather than show [message] and a retry that cannot help.
class TranscriptionNotSetUp extends TranscriptionException {
  const TranscriptionNotSetUp(super.message);
}

/// A voice message ready to transcribe.
@immutable
class TranscriptionRequest {
  const TranscriptionRequest({
    required this.audio,
    required this.filename,
    this.mimeType = 'audio/ogg',
    this.languageHint,
    this.prompt,
  });

  final Uint8List audio;

  /// Sent as the multipart filename. Whisper-style backends use the extension
  /// to pick a decoder, so it must reflect the real container.
  final String filename;

  final String mimeType;

  /// BCP-47 or ISO-639-1 hint. Null asks the backend to auto-detect, which is
  /// the default because most people's voice notes are in one language and
  /// detection handles the rest.
  final String? languageHint;

  /// Optional context to bias decoding — names and jargon the model would
  /// otherwise mangle.
  final String? prompt;
}

/// The result of a transcription.
@immutable
class Transcript {
  const Transcript({
    required this.text,
    required this.provider,
    this.language,
    this.durationMs,
    this.confidence,
  });

  final String text;

  /// Which provider produced this, so a re-transcription can be attributed.
  final String provider;

  /// Language the backend detected or was told to use.
  final String? language;

  final int? durationMs;
  final double? confidence;

  bool get isEmpty => text.trim().isEmpty;

  @override
  String toString() => 'Transcript(${language ?? "?"}, ${text.length} chars)';
}

/// Turns speech into text.
///
/// Weft hosts no transcription service. The user points this at whatever they
/// run or pay for, which is the whole reason it is an interface — and why the
/// adapters below cover the two request shapes that between them serve almost
/// every backend in use.
abstract class TranscriptionProvider {
  /// Stable identifier, recorded with each transcript.
  String get id;

  /// Human-facing name for settings.
  String get displayName;

  Future<Transcript> transcribe(TranscriptionRequest request);

  void dispose() {}
}

/// The message in an error answer, in the shapes servers use: OpenAI's and
/// LiteLLM's `{"error": {"message": …}}`, FastAPI's `{"detail": …}`, or a
/// short plain body. Clipped, and never more than a line.
String? serverErrorMessage(List<int> body) {
  final text = utf8.decode(body, allowMalformed: true).trim();
  if (text.isEmpty) return null;
  String? found;
  try {
    final decoded = jsonDecode(text);
    if (decoded is Map) {
      final error = decoded['error'];
      if (error is Map && error['message'] is String) {
        found = error['message'] as String;
      } else if (error is String) {
        found = error;
      } else if (decoded['detail'] is String) {
        found = decoded['detail'] as String;
      } else if (decoded['message'] is String) {
        found = decoded['message'] as String;
      }
    }
  } on FormatException {
    if (!text.startsWith('<')) found = text;
  }
  if (found == null) return null;
  final line = found.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (line.isEmpty) return null;
  return line.length > 200 ? '${line.substring(0, 199)}…' : line;
}

/// [filename] with the extension its audio really has.
///
/// The name a voice note arrives with is whatever the sender's client or the
/// bridge put in the event body: "Voice message", "audio", a name with no
/// extension at all, or an `.oga` a server does not know. Servers choose the
/// decoder by the extension, so the MIME type's one is used when the name
/// has none a server would recognise.
String audioFilenameFor(String filename, String mimeType) {
  final name = filename.trim().isEmpty ? 'voice' : filename.trim();
  final dot = name.lastIndexOf('.');
  final ext = dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
  if (_knownAudioExtensions.contains(ext)) return name;
  final type = mimeType.split(';').first.trim().toLowerCase();
  final fromType = _extensionForType[type] ?? 'ogg';
  final stem = dot > 0 && ext.length <= 5 && !ext.contains(' ')
      ? name.substring(0, dot)
      : name;
  return '$stem.$fromType';
}

const Set<String> _knownAudioExtensions = {
  'ogg', 'opus', 'mp3', 'mp4', 'm4a', 'mpeg', 'mpga', 'wav', 'webm', //
  'flac', 'aac', 'amr', '3gp',
};

const Map<String, String> _extensionForType = {
  'audio/ogg': 'ogg',
  'audio/opus': 'ogg',
  'audio/oga': 'ogg',
  'application/ogg': 'ogg',
  'audio/mpeg': 'mp3',
  'audio/mp3': 'mp3',
  'audio/mp4': 'm4a',
  'audio/m4a': 'm4a',
  'audio/x-m4a': 'm4a',
  'audio/aac': 'aac',
  'audio/x-aac': 'aac',
  'audio/wav': 'wav',
  'audio/x-wav': 'wav',
  'audio/wave': 'wav',
  'audio/webm': 'webm',
  'video/webm': 'webm',
  'audio/flac': 'flac',
  'audio/x-flac': 'flac',
  'audio/amr': 'amr',
  'audio/amr-wb': 'amr',
  'audio/3gpp': '3gp',
  'video/mp4': 'mp4',
};

/// OpenAI's model for recorded speech. It replaces `whisper-1` there, which
/// OpenAI switches off on 26 February 2027.
const String openAiTranscriptionModel = 'gpt-transcribe';

/// The name self-hosted servers answer to for OpenAI's transcription API,
/// whatever model they run.
const String selfHostedTranscriptionModel = 'whisper-1';

/// Whether [baseUrl] is OpenAI itself, its regional hosts included, and not a
/// server that speaks the same API.
bool isOpenAiHost(Uri? baseUrl) {
  final host = baseUrl?.host.toLowerCase() ?? '';
  return host == 'api.openai.com' || host.endsWith('.api.openai.com');
}

/// The model asked for when the user named none.
String defaultTranscriptionModel(Uri? baseUrl) => isOpenAiHost(baseUrl)
    ? openAiTranscriptionModel
    : selfHostedTranscriptionModel;

/// Talks to any endpoint implementing OpenAI's `/v1/audio/transcriptions`.
///
/// That covers OpenAI Whisper, faster-whisper's server, whisper.cpp's server,
/// Groq, LocalAI and vLLM — so one adapter serves both the fully local and the
/// hosted case without the user having to care which shape they picked.
class OpenAiCompatibleTranscriptionProvider implements TranscriptionProvider {
  OpenAiCompatibleTranscriptionProvider({
    required this.baseUrl,
    this.model = '',
    this.apiKey,
    this.timeout = const Duration(minutes: 3),
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client(),
       _ownsClient = httpClient == null;

  /// Endpoint root, e.g. `https://api.openai.com/v1` or `http://localhost:9000/v1`.
  final Uri baseUrl;

  /// The model's name; empty asks for [defaultTranscriptionModel].
  final String model;
  final String? apiKey;
  final Duration timeout;

  final http.Client _http;
  final bool _ownsClient;

  @override
  String get id => 'openai-compatible';

  @override
  String get displayName => 'OpenAI-compatible (Whisper)';

  /// Where the audio is posted: [baseUrl] with `/audio/transcriptions`
  /// added, whether it was typed with or without `/v1`, with a trailing
  /// slash, or as the whole transcription address pasted from a server's
  /// documentation.
  Uri get endpoint {
    var path = baseUrl.path.replaceAll(RegExp(r'/+$'), '');
    path = path.replaceAll(RegExp(r'/audio/transcriptions$'), '');
    return baseUrl.replace(path: '$path/audio/transcriptions');
  }

  @override
  Future<Transcript> transcribe(TranscriptionRequest request) async {
    var name = model.trim();
    if (name.isEmpty || _whisperIsGone) {
      name = defaultTranscriptionModel(baseUrl);
    }
    var response = await _ask(request, name);
    // A saved `whisper-1` is used for as long as OpenAI has it. Once it is
    // switched off, its successor takes the voice message.
    if (name == selfHostedTranscriptionModel &&
        isOpenAiHost(baseUrl) &&
        _saysModelIsGone(response)) {
      _whisperIsGone = true;
      response = await _ask(request, openAiTranscriptionModel);
    }

    if (response.statusCode != 200) {
      throw _describeFailure(response);
    }

    final Object? decoded;
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      // A server that answers `text` whatever was asked.
      final text = body.trim();
      if (text.isEmpty || text.startsWith('<')) {
        throw const TranscriptionException(
          'The transcription endpoint returned an unexpected shape',
        );
      }
      return Transcript(text: text, provider: id);
    }

    // verbose_json gives an object; some servers only honour the plain `json`
    // or `text` formats, so all three are accepted.
    if (decoded is String) {
      return Transcript(text: decoded.trim(), provider: id);
    }
    if (decoded is! Map || decoded['text'] is! String) {
      throw const TranscriptionException(
        'The transcription endpoint returned an unexpected shape',
      );
    }

    return Transcript(
      text: (decoded['text'] as String).trim(),
      provider: id,
      // The language asked for, when one was: some models cannot detect one
      // and report English for whatever they were given.
      language: request.languageHint ?? _languageOf(decoded),
      durationMs: decoded['duration'] is num
          ? ((decoded['duration'] as num) * 1000).round()
          : null,
    );
  }

  /// Whether OpenAI refused a saved `whisper-1` as a model it does not have.
  bool _whisperIsGone = false;

  static bool _saysModelIsGone(http.Response response) {
    if (!const {400, 404, 410}.contains(response.statusCode)) return false;
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    return body.contains('model_not_found') ||
        body.contains('model_deprecated') ||
        body.contains(selfHostedTranscriptionModel);
  }

  /// The language the server detected: `language` in Whisper's answer, the
  /// first of `languages` in `gpt-transcribe`'s, which is empty when it could
  /// not tell.
  static String? _languageOf(Map<Object?, Object?> decoded) {
    if (decoded['language'] case final String language) return language;
    if (decoded['languages'] case [{'code': final String code}, ...]) {
      return code;
    }
    return null;
  }

  Future<http.Response> _ask(TranscriptionRequest request, String model) async {
    // verbose_json is the one in which Whisper names the language, but
    // `gpt-transcribe` only knows the plain one and names it there.
    if (_isGptTranscribe(model)) {
      return _post(request, model: model, format: 'json');
    }
    final response = await _post(request, model: model, format: 'verbose_json');
    // Not every server speaks verbose_json: one that refuses the format gets
    // the plain one instead of failing every voice message.
    if (const {400, 415, 422}.contains(response.statusCode) &&
        _mentionsFormat(response)) {
      return _post(request, model: model, format: 'json');
    }
    return response;
  }

  /// `gpt-transcribe`, also behind a proxy that prefixes the provider.
  static bool _isGptTranscribe(String model) =>
      model.split('/').last == openAiTranscriptionModel;

  Future<http.Response> _post(
    TranscriptionRequest request, {
    required String model,
    required String format,
  }) async {
    final multipart = http.MultipartRequest('POST', endpoint)
      ..fields['model'] = model
      ..fields['response_format'] = format
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          request.audio,
          // Servers pick the decoder by the extension, and a bridged voice
          // note's name often has none ("Voice message") or the wrong one.
          filename: audioFilenameFor(request.filename, request.mimeType),
        ),
      );

    if (request.languageHint case final language?) {
      // `gpt-transcribe` takes a list, and refuses the single field.
      multipart.fields[_isGptTranscribe(model) ? 'languages[]' : 'language'] =
          language;
    }
    if (request.prompt != null) multipart.fields['prompt'] = request.prompt!;
    if (apiKey != null && apiKey!.isNotEmpty) {
      multipart.headers['authorization'] = 'Bearer $apiKey';
    }

    try {
      final streamed = await _http.send(multipart).timeout(timeout);
      return await http.Response.fromStream(streamed).timeout(timeout);
    } on Exception catch (e) {
      throw TranscriptionException(
        'Could not reach the transcription endpoint: $e',
        retryable: true,
      );
    }
  }

  static bool _mentionsFormat(http.Response response) => utf8
      .decode(response.bodyBytes, allowMalformed: true)
      .contains('response_format');

  static TranscriptionException _describeFailure(http.Response response) {
    // What the server said, when it said something: "model not available
    // for this key" and "could not decode file" need different fixes, and a
    // status code alone names neither.
    final said = serverErrorMessage(response.bodyBytes);
    final detail = said == null ? '' : ' $said';
    return switch (response.statusCode) {
      401 || 403 => TranscriptionException(
        'The transcription endpoint refused the request (API key or model '
        'name).$detail',
        statusCode: response.statusCode,
      ),
      404 => TranscriptionException(
        'No transcription endpoint at that URL. Check the base URL.$detail',
        statusCode: 404,
      ),
      413 => const TranscriptionException(
        'That voice message is too large for the endpoint.',
        statusCode: 413,
      ),
      429 => TranscriptionException(
        'The transcription endpoint is rate limiting.$detail',
        statusCode: 429,
        retryable: true,
      ),
      >= 500 => TranscriptionException(
        'The transcription endpoint failed (${response.statusCode}).$detail',
        statusCode: response.statusCode,
        retryable: true,
      ),
      _ => TranscriptionException(
        'Transcription failed (${response.statusCode}).$detail',
        statusCode: response.statusCode,
      ),
    };
  }

  @override
  void dispose() {
    if (_ownsClient) _http.close();
  }
}

/// Deepgram's `/v1/listen`, which takes a raw body rather than multipart.
class DeepgramTranscriptionProvider implements TranscriptionProvider {
  DeepgramTranscriptionProvider({
    required this.apiKey,
    Uri? baseUrl,
    this.model,
    this.timeout = const Duration(minutes: 3),
    http.Client? httpClient,
  }) : baseUrl = baseUrl ?? Uri.parse('https://api.deepgram.com/v1/listen'),
       _http = httpClient ?? http.Client(),
       _ownsClient = httpClient == null;

  final Uri baseUrl;
  final String apiKey;

  /// The model's name, or null to take the best one for each clip's language:
  /// see [defaultModelFor].
  final String? model;
  final Duration timeout;

  final http.Client _http;
  final bool _ownsClient;

  @override
  String get id => 'deepgram';

  @override
  String get displayName => 'Deepgram';

  /// Nova-3 for the languages it knows, Nova-2 for any other. Without a
  /// language Deepgram detects it, and takes the next best model by itself
  /// when Nova-3 does not know the one it found.
  static String defaultModelFor(String? language) {
    if (language == null || language.isEmpty) return 'nova-3';
    final code = language.toLowerCase().split(RegExp('[-_]')).first;
    return _nova3Languages.contains(code) ? 'nova-3' : 'nova-2';
  }

  /// From Deepgram's models and languages overview, 28 December 2026.
  static const Set<String> _nova3Languages = {
    'ab', 'ady', 'af', 'ak', 'am', 'ar', 'as', 'az', 'be', 'bg', 'bn', //
    'brx', 'bs', 'ca', 'ckb', 'cs', 'cy', 'da', 'dav', 'de', 'dv', 'el',
    'en', 'es', 'et', 'eu', 'fa', 'fi', 'fr', 'fy', 'gl', 'gu', 'ha', 'he',
    'hi', 'hr', 'hu', 'hy', 'id', 'is', 'it', 'ja', 'ka', 'kab', 'kbd',
    'kk', 'kln', 'kmr', 'kn', 'ko', 'kok', 'ks', 'ky', 'lg', 'lt', 'luo',
    'lv', 'mhr', 'mk', 'ml', 'mn', 'mr', 'ms', 'ne', 'nl', 'no', 'nr', 'or',
    'pa', 'pl', 'ps', 'pt', 'ro', 'ru', 'rw', 'sat', 'sd', 'si', 'sk', 'sl',
    'sq', 'sr', 'sv', 'sw', 'ta', 'te', 'th', 'tl', 'tn', 'tr', 'ug', 'uk',
    'ur', 'uz', 've', 'vi', 'xh', 'yo', 'zh', 'zu',
  };

  @override
  Future<Transcript> transcribe(TranscriptionRequest request) async {
    final uri = baseUrl.replace(
      queryParameters: {
        'model': model ?? defaultModelFor(request.languageHint),
        'smart_format': 'true',
        if (request.languageHint != null) 'language': request.languageHint!,
        if (request.languageHint == null) 'detect_language': 'true',
      },
    );

    final http.Response response;
    try {
      response = await _http
          .post(
            uri,
            headers: {
              'authorization': 'Token $apiKey',
              'content-type': request.mimeType,
            },
            body: request.audio,
          )
          .timeout(timeout);
    } on Exception catch (e) {
      throw TranscriptionException(
        'Could not reach Deepgram: $e',
        retryable: true,
      );
    }

    if (response.statusCode != 200) {
      throw TranscriptionException(
        'Deepgram returned ${response.statusCode}.',
        statusCode: response.statusCode,
        retryable: response.statusCode >= 500 || response.statusCode == 429,
      );
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    final alternative = _firstAlternative(decoded);
    if (alternative == null) {
      throw const TranscriptionException(
        'Deepgram returned no transcription for that audio',
      );
    }

    return Transcript(
      text: (alternative['transcript'] as String? ?? '').trim(),
      provider: id,
      language: _detectedLanguage(decoded),
      confidence: (alternative['confidence'] as num?)?.toDouble(),
    );
  }

  /// Digs `results.channels[0].alternatives[0]` out defensively — the response
  /// is deeply nested and a shape change should be an error message, not a
  /// cast exception.
  static Map<String, Object?>? _firstAlternative(Object? decoded) {
    if (decoded is! Map) return null;
    final results = decoded['results'];
    if (results is! Map) return null;
    final channels = results['channels'];
    if (channels is! List || channels.isEmpty) return null;
    final first = channels.first;
    if (first is! Map) return null;
    final alternatives = first['alternatives'];
    if (alternatives is! List || alternatives.isEmpty) return null;
    final alternative = alternatives.first;
    return alternative is Map ? alternative.cast<String, Object?>() : null;
  }

  static String? _detectedLanguage(Object? decoded) {
    if (decoded is! Map) return null;
    final results = decoded['results'];
    if (results is! Map) return null;
    final channels = results['channels'];
    if (channels is! List || channels.isEmpty) return null;
    final first = channels.first;
    return first is Map ? first['detected_language'] as String? : null;
  }

  @override
  void dispose() {
    if (_ownsClient) _http.close();
  }
}
