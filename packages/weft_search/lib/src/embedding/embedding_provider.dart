import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import '../vector/vector_math.dart';

/// Thrown when an embedding backend fails in a way worth showing the user.
class EmbeddingException implements Exception {
  const EmbeddingException(this.message, {this.statusCode, this.failure});

  /// An English sentence, kept for logs and for a caller with no translations.
  /// When [failure] is set the app words that instead — see
  /// `docs/architecture/l10n-pipeline.md`, "Packages and their words".
  final String message;
  final int? statusCode;

  /// Which of the common failures this was, for the app to word.
  final EmbeddingFailure? failure;

  @override
  String toString() => 'EmbeddingException: $message';
}

/// The endpoint failures worth telling the user apart.
enum EmbeddingFailure {
  /// 401 or 403: the endpoint refused the API key.
  rejectedKey,

  /// 404: nothing answering at that base URL.
  notFound,

  /// 429: throttled. Backfill retries on its own.
  rateLimited,

  /// 402, or `budget_exceeded`: the key's allowance is spent. Nothing is
  /// wrong with the text, and asking again soon does not help.
  budget,

  /// 5xx: the endpoint itself failed.
  server,

  /// Anything else, with the response body attached.
  other,
}

/// Turns text into vectors.
///
/// Weft never ships a hosted endpoint. The user supplies their own — a local
/// model, their own inference server, or a commercial API they already pay
/// for — which is why this is an interface with several adapters rather than
/// one hard-coded client.
abstract class EmbeddingProvider {
  /// Identifies the model, stored alongside each vector.
  ///
  /// Vectors from different models are not comparable, so a change here has to
  /// invalidate the index rather than silently corrupt search results.
  String get modelId;

  /// Vector length this provider emits.
  int get dimensions;

  /// Embeds a batch, returning one quantised vector per input, in order.
  ///
  /// Batched because per-message HTTP round trips make backfilling a real
  /// history impractically slow.
  Future<List<Int8List>> embed(List<String> texts);

  void dispose() {}
}

/// Talks to any endpoint implementing OpenAI's `/v1/embeddings` shape.
///
/// That covers far more than OpenAI itself: LocalAI, Ollama, llama.cpp's
/// server, text-embeddings-inference, vLLM and Infinity all speak it, so one
/// adapter serves both the privacy-conscious local case and the convenient
/// hosted one.
class OpenAiCompatibleEmbeddingProvider implements EmbeddingProvider {
  OpenAiCompatibleEmbeddingProvider({
    required this.baseUrl,
    required this.modelId,
    required this.dimensions,
    this.apiKey,
    this.batchSize = 32,
    this.maxTextLength,
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client(),
       _ownsClient = httpClient == null;

  /// Endpoint root, e.g. `https://api.openai.com/v1` or `http://localhost:8080/v1`.
  final Uri baseUrl;

  @override
  final String modelId;

  @override
  final int dimensions;

  final String? apiKey;
  final int batchSize;

  /// Longer texts are cut to this many characters, or null for no limit: a
  /// model refuses a text past its context, and what a long message is about
  /// is in its beginning.
  final int? maxTextLength;

  String _fit(String text) {
    final max = maxTextLength;
    if (max == null || text.length <= max) return text;
    // Not through the middle of an emoji.
    final split = text.codeUnitAt(max - 1) & 0xFC00 == 0xD800;
    return text.substring(0, split ? max - 1 : max);
  }

  final http.Client _http;
  final bool _ownsClient;

  @override
  Future<List<Int8List>> embed(List<String> texts) async {
    if (texts.isEmpty) return const [];

    final out = <Int8List>[];
    for (var start = 0; start < texts.length; start += batchSize) {
      final end = (start + batchSize).clamp(0, texts.length);
      out.addAll(await _embedBatch(texts.sublist(start, end)));
    }
    return out;
  }

  Future<List<Int8List>> _embedBatch(List<String> batch) async {
    final uri = baseUrl.replace(
      path: '${baseUrl.path.replaceAll(RegExp(r'/$'), '')}/embeddings',
    );

    final http.Response response;
    try {
      response = await _http
          .post(
            uri,
            headers: {
              'content-type': 'application/json',
              if (apiKey != null && apiKey!.isNotEmpty)
                'authorization': 'Bearer $apiKey',
            },
            body: jsonEncode({
              'model': modelId,
              'input': [for (final text in batch) _fit(text)],
            }),
          )
          .timeout(const Duration(seconds: 60));
    } on Exception catch (e) {
      throw EmbeddingException('Could not reach the embedding endpoint: $e');
    }

    if (response.statusCode != 200) {
      throw EmbeddingException(
        _describeFailure(response),
        failure: failureOf(response),
        statusCode: response.statusCode,
      );
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map || decoded['data'] is! List) {
      throw const EmbeddingException('Endpoint returned an unexpected shape');
    }

    final data = decoded['data'] as List;
    if (data.length != batch.length) {
      throw EmbeddingException(
        'Endpoint returned ${data.length} vectors for ${batch.length} inputs',
      );
    }

    // The API permits results out of order; `index` is authoritative.
    final ordered = List<Int8List?>.filled(batch.length, null);
    for (var i = 0; i < data.length; i++) {
      final entry = data[i];
      if (entry is! Map || entry['embedding'] is! List) {
        throw const EmbeddingException('Endpoint returned a malformed vector');
      }
      final index = entry['index'] is int ? entry['index'] as int : i;
      final values = (entry['embedding'] as List)
          .map((v) => (v as num).toDouble())
          .toList();

      if (values.length != dimensions) {
        throw EmbeddingException(
          'Model returned ${values.length}-dimension vectors but the index '
          'expects $dimensions. Reindex after changing the embedding model.',
        );
      }
      if (index < 0 || index >= ordered.length) {
        throw const EmbeddingException(
          'Endpoint returned an out-of-range index',
        );
      }
      ordered[index] = quantize(values);
    }

    if (ordered.any((v) => v == null)) {
      throw const EmbeddingException('Endpoint skipped one or more inputs');
    }
    return ordered.cast<Int8List>();
  }

  /// Turns the common failures into something actionable rather than dumping
  /// a raw body at the user.
  static EmbeddingFailure failureFor(int status) => switch (status) {
    401 || 403 => EmbeddingFailure.rejectedKey,
    404 => EmbeddingFailure.notFound,
    429 => EmbeddingFailure.rateLimited,
    >= 500 => EmbeddingFailure.server,
    _ => EmbeddingFailure.other,
  };

  /// [failureFor], with what only the body says: gateways answer a spent
  /// budget with 400 or 422, which would otherwise read as a bad text.
  static EmbeddingFailure failureOf(http.Response response) {
    final status = response.statusCode;
    if (status == 402 ||
        (status == 400 || status == 422 || status == 429) &&
            response.body.contains('budget_exceeded')) {
      return EmbeddingFailure.budget;
    }
    return failureFor(status);
  }

  /// The truncated response body, which the app needs for
  /// [EmbeddingFailure.other] and nothing else shows.
  static String truncatedBody(http.Response response) =>
      response.body.length > 300
      ? '${response.body.substring(0, 300)}…'
      : response.body;

  static String _describeFailure(http.Response response) =>
      switch (failureOf(response)) {
        EmbeddingFailure.rejectedKey =>
          'The embedding endpoint rejected the API key.',
        EmbeddingFailure.notFound =>
          'No embeddings endpoint at that URL. The base URL usually ends in '
              '/v1.',
        EmbeddingFailure.rateLimited =>
          'The embedding endpoint is rate limiting. Backfill will retry.',
        EmbeddingFailure.budget =>
          'The allowance for the embedding endpoint is used up.',
        EmbeddingFailure.server =>
          'The embedding endpoint failed (${response.statusCode}).',
        EmbeddingFailure.other =>
          'Embedding request failed (${response.statusCode}): '
              '${truncatedBody(response)}',
      };

  @override
  void dispose() {
    if (_ownsClient) _http.close();
  }
}

/// Deterministic offline provider, for tests and for search that must work
/// before the user has configured anything.
///
/// It is a bag-of-words hash projection, not a semantic model: identical text
/// embeds identically and shared vocabulary moves vectors together, which is
/// enough to exercise ranking, fusion and the ingest pipeline end to end
/// without a network call.
@visibleForTesting
class HashingEmbeddingProvider implements EmbeddingProvider {
  const HashingEmbeddingProvider({this.dimensions = 64});

  @override
  final int dimensions;

  @override
  String get modelId => 'weft-hashing-v1-$dimensions';

  @override
  Future<List<Int8List>> embed(List<String> texts) async =>
      texts.map(embedOne).toList();

  @override
  void dispose() {}

  Int8List embedOne(String text) {
    final vector = Float64List(dimensions);
    final tokens = text
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.isNotEmpty);

    for (final token in tokens) {
      // Two hashes per token: one picks the bucket, the other the sign, so
      // unrelated tokens cancel instead of always accumulating.
      final bucket = token.hashCode.abs() % dimensions;
      final sign = (token.hashCode ~/ dimensions).isEven ? 1.0 : -1.0;
      vector[bucket] += sign;
    }
    return quantize(vector);
  }
}
