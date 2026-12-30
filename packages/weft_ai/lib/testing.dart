/// Test doubles for the AI port, for packages and the app to test AI
/// features without a model or a server.
///
/// Lives here until there is a shared test kit.
library;

import 'dart:async';

import 'package:http/http.dart' as http;

import 'weft_ai.dart';

/// What a [FakeLlmClient] does with one request: answer it, or fail it.
sealed class FakeLlmReply {
  const FakeLlmReply();

  /// A 200 with [content], stopped for [finishReason].
  const factory FakeLlmReply.text(String? content, {String? finishReason}) =
      _Text;

  /// An HTTP error with no answer.
  const factory FakeLlmReply.status(int status) = _Status;

  /// A 200 that asks for [calls], with [content] beside them.
  const factory FakeLlmReply.tools(List<LlmToolCall> calls, {String? content}) =
      _Tools;

  /// An HTTP error that says the model cannot use tools.
  const factory FakeLlmReply.toolsRefused([int status]) = _ToolsRefused;

  /// The request takes longer than it may: [TimeoutException].
  const factory FakeLlmReply.timeout() = _Throw.timeout;

  /// The request is cancelled: [http.RequestAbortedException].
  const factory FakeLlmReply.aborted() = _Throw.aborted;

  /// The server cannot be reached.
  const factory FakeLlmReply.unreachable() = _Throw.unreachable;
}

class _Text extends FakeLlmReply {
  const _Text(this.content, {this.finishReason = 'stop'});
  final String? content;
  final String? finishReason;
}

class _Status extends FakeLlmReply {
  const _Status(this.status);
  final int status;
}

class _Tools extends FakeLlmReply {
  const _Tools(this.calls, {this.content});
  final List<LlmToolCall> calls;
  final String? content;
}

class _ToolsRefused extends FakeLlmReply {
  const _ToolsRefused([this.status = 400]);
  final int status;
}

enum _Failure { timeout, aborted, unreachable }

class _Throw extends FakeLlmReply {
  const _Throw.timeout() : failure = _Failure.timeout;
  const _Throw.aborted() : failure = _Failure.aborted;
  const _Throw.unreachable() : failure = _Failure.unreachable;
  final _Failure failure;
}

/// An [LlmClient] with scripted answers that records what it was asked.
///
/// Answers [replies] in order, then repeats the last one; with none it
/// answers every request with [FakeLlmReply.status] 500. [respond], when
/// given, decides instead, per request.
class FakeLlmClient implements LlmClient {
  FakeLlmClient({
    List<FakeLlmReply> replies = const [],
    this.respond,
    this.limits,
  }) : _replies = [...replies];

  /// A shorthand for a client that always answers [content].
  FakeLlmClient.answering(String content)
    : this(replies: [FakeLlmReply.text(content)]);

  final List<FakeLlmReply> _replies;

  /// Decides the reply to each request, when set.
  final FakeLlmReply Function(LlmRequest request)? respond;

  /// What [detectLimits] answers.
  final LlmLimits? limits;

  /// Every request, in the order it came.
  final List<LlmRequest> requests = [];

  /// Whether [close] was called.
  bool closed = false;

  int _next = 0;

  FakeLlmReply _replyTo(LlmRequest request) {
    requests.add(request);
    if (respond case final respond?) return respond(request);
    if (_replies.isEmpty) return const FakeLlmReply.status(500);
    final reply = _replies[_next.clamp(0, _replies.length - 1)];
    _next++;
    return reply;
  }

  LlmAnswer _answer(FakeLlmReply reply) => switch (reply) {
    _Text(:final content, :final finishReason) => LlmAnswer(
      status: 200,
      content: content,
      finishReason: finishReason,
    ),
    _Status(:final status) => LlmAnswer(status: status),
    _Tools(:final calls, :final content) => LlmAnswer(
      status: 200,
      content: content,
      finishReason: 'tool_calls',
      toolCalls: calls,
    ),
    _ToolsRefused(:final status) => LlmAnswer(
      status: status,
      toolsRefused: true,
    ),
    _Throw(failure: _Failure.timeout) => throw TimeoutException('fake'),
    _Throw(failure: _Failure.aborted) => throw http.RequestAbortedException(),
    _Throw(failure: _Failure.unreachable) => throw http.ClientException(
      'fake: unreachable',
    ),
  };

  @override
  Future<LlmAnswer> complete(LlmRequest request) async =>
      _answer(_replyTo(request));

  @override
  Future<LlmAnswer> stream(
    LlmRequest request, {
    void Function(String soFar)? onContent,
  }) async {
    final answer = _answer(_replyTo(request));
    final content = answer.content;
    if (content != null) onContent?.call(content);
    return answer;
  }

  @override
  Future<int> probe(LlmRequest request) async =>
      _answer(_replyTo(request)).status;

  @override
  Future<LlmLimits?> detectLimits({
    required String baseUrl,
    required String model,
    String? apiKey,
    Duration timeout = const Duration(seconds: 8),
  }) async => limits;

  @override
  void close() => closed = true;
}
