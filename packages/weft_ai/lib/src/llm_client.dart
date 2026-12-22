import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'llm_limits.dart';
import 'llm_request.dart';

/// One chat completion to ask a model for: where, with what, and how long it
/// may take.
///
/// The fields are [requestCompletion]'s and [streamCompletion]'s arguments,
/// gathered so a feature can hand them to an [LlmClient] without knowing
/// how the request travels.
class LlmRequest {
  const LlmRequest({
    required this.url,
    required this.headers,
    required this.body,
    required this.maxTokens,
    required this.timeout,
    this.retryMaxTokens,
    this.answered,
    this.cancel,
    this.what = 'llm',
    this.optional = const {},
    this.plainMessages,
  });

  /// The endpoint's `/chat/completions`.
  final Uri url;

  final Map<String, String> headers;

  /// Everything but `max_tokens`, which is [maxTokens].
  final Map<String, Object?> body;

  final int maxTokens;

  /// The room for one more ask after an answer cut off at [maxTokens]
  /// (see [requestCompletion]). Not used by a streamed request.
  final int? retryMaxTokens;

  /// Whether a cut-off answer is good enough not to ask again.
  final bool Function(String content)? answered;

  /// The whole wait, per request.
  final Duration timeout;

  /// Aborts the request when it completes.
  final Future<void>? cancel;

  /// What the request is for, in the debug log.
  final String what;

  /// Merged into [body] until the server refuses it.
  final Map<String, Object?> optional;

  /// What replaces `body['messages']` when the server refuses chat turns.
  final List<Map<String, String>>? plainMessages;
}

/// The port every AI feature asks a model through.
///
/// Features never construct the transport themselves: the app binds one
/// ([HttpLlmClient] over its own HTTP client, which also answers the model on
/// the phone), and a test hands in a fake (`FakeLlmClient` in
/// `package:weft_ai/testing.dart`).
///
/// A timeout throws [TimeoutException] and a cancel
/// [http.RequestAbortedException], as [postLlm] does.
abstract interface class LlmClient {
  /// One chat completion, asked again once when it was cut off (see
  /// [requestCompletion]).
  Future<LlmAnswer> complete(LlmRequest request);

  /// One chat completion, streamed: [onContent] gets the whole answer so far
  /// each time a piece of it arrives (see [streamCompletion]).
  Future<LlmAnswer> stream(
    LlmRequest request, {
    void Function(String soFar)? onContent,
  });

  /// Sends [request] once, as it is, and returns the HTTP status without
  /// reading the answer: the endpoints screen's test button.
  Future<int> probe(LlmRequest request);

  /// What the server at [baseUrl] says about [model]'s limits (see
  /// [detectLlmLimits]).
  Future<LlmLimits?> detectLimits({
    required String baseUrl,
    required String model,
    String? apiKey,
    Duration timeout = const Duration(seconds: 8),
  });

  /// Frees the transport. Called by whoever made the client.
  void close();
}

/// [LlmClient] over HTTP: OpenAI-style chat completions sent with [inner].
class HttpLlmClient implements LlmClient {
  HttpLlmClient(this.inner);

  /// The HTTP client requests are sent with.
  final http.Client inner;

  @override
  Future<LlmAnswer> complete(LlmRequest request) => requestCompletion(
    inner,
    request.url,
    headers: request.headers,
    body: request.body,
    maxTokens: request.maxTokens,
    retryMaxTokens: request.retryMaxTokens,
    answered: request.answered,
    timeout: request.timeout,
    cancel: request.cancel,
    what: request.what,
    optional: request.optional,
    plainMessages: request.plainMessages,
  );

  @override
  Future<LlmAnswer> stream(
    LlmRequest request, {
    void Function(String soFar)? onContent,
  }) => streamCompletion(
    inner,
    request.url,
    headers: request.headers,
    body: request.body,
    maxTokens: request.maxTokens,
    timeout: request.timeout,
    onContent: onContent,
    cancel: request.cancel,
    what: request.what,
    optional: request.optional,
    plainMessages: request.plainMessages,
  );

  @override
  Future<int> probe(LlmRequest request) async {
    final response = await postLlm(
      inner,
      request.url,
      headers: request.headers,
      body: jsonEncode({...request.body, 'max_tokens': request.maxTokens}),
      timeout: request.timeout,
      cancel: request.cancel,
    );
    return response.statusCode;
  }

  @override
  Future<LlmLimits?> detectLimits({
    required String baseUrl,
    required String model,
    String? apiKey,
    Duration timeout = const Duration(seconds: 8),
  }) => detectLlmLimits(
    baseUrl: baseUrl,
    model: model,
    apiKey: apiKey,
    client: inner,
    timeout: timeout,
  );

  @override
  void close() => inner.close();
}
