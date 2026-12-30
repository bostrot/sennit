import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

import 'package:http/http.dart' as http;

import 'sennit_ai.dart';

/// What a chat completion is being asked for, which decides how long it may
/// take.
enum LlmTask {
  /// A quick message the user tapped for and is watching being written.
  quickMessage,

  /// An auto-reply, written in the background while the user is away.
  autoReply,

  /// The to-do assistant's review of a conversation, in the background.
  todo,

  /// A calendar entry's title, asked for on the chip's tap — the rule-made
  /// title stands when it does not come.
  eventTitle,

  /// Facts about a person the model proposes for their note, asked for on a
  /// tap or after a quick message — never waited on by a message.
  personFacts,

  /// A message translated on the user's tap, with them watching a spinner.
  translate,

  /// The endpoints screen's test button.
  probe,

  /// Whether a message waiting for an answer needs one, asked in the
  /// background before a reply reminder — which comes anyway when this does
  /// not answer in time.
  replyCheck,

  /// A picture in a chat read for the other features — what it shows and
  /// says, and the event on it — in the background, or while a prompt the
  /// user asked for waits a little for it.
  imageRead,
}

/// Hosts of the hosted model APIs people point Sennit at.
///
/// Everything else is read as self-hosted — Ollama, LM Studio, llama.cpp,
/// vLLM, a litellm proxy on the user's own domain — because getting that
/// wrong the other way is the bug this list exists for: a local model on a
/// laptop takes minutes for an answer a hosted one gives in seconds, and a
/// timeout sized for the second gives up on the first every time. A hosted
/// API missing from here only means its failures take longer to report.
const List<String> kHostedLlmDomains = [
  'api.openai.com',
  'openai.azure.com',
  'services.ai.azure.com',
  'api.anthropic.com',
  'generativelanguage.googleapis.com',
  'openrouter.ai',
  'api.groq.com',
  'api.mistral.ai',
  'api.together.xyz',
  'api.together.ai',
  'api.deepseek.com',
  'api.fireworks.ai',
  'api.perplexity.ai',
  'api.x.ai',
  'api.cohere.ai',
  'api.cohere.com',
  'api.deepinfra.com',
  'api.cerebras.ai',
  'router.huggingface.co',
  'api-inference.huggingface.co',
];

/// Whether [baseUrl] is one of the [kHostedLlmDomains], or a subdomain of one.
bool isHostedLlm(String baseUrl) {
  final host = Uri.tryParse(baseUrl.trim())?.host.toLowerCase() ?? '';
  if (host.isEmpty) return false;
  // Sennit AI's gateway answers like any hosted API.
  if (SennitAi.enabled && host == Uri.tryParse(SennitAi.baseUrl)?.host) {
    return true;
  }
  return kHostedLlmDomains.any(
    (domain) => host == domain || host.endsWith('.$domain'),
  );
}

/// How long [task] may wait for [baseUrl] to finish answering.
///
/// A hosted API keeps the short limits each feature always had: when one of
/// those has not answered in a minute, it is not going to. A self-hosted one
/// gets minutes — a model loading from disk, or running on a CPU, takes that
/// long for an answer that is still worth having. None of these requests
/// stream, so this is the whole wait: the server says nothing until it is done,
/// and there is no gap between chunks to time instead.
Duration llmResponseTimeout(String baseUrl, LlmTask task) {
  final hosted = isHostedLlm(baseUrl);
  return switch (task) {
    LlmTask.quickMessage ||
    LlmTask.autoReply ||
    LlmTask.translate => hosted ? kHostedReplyTimeout : kSelfHostedReplyTimeout,
    LlmTask.todo =>
      hosted ? const Duration(seconds: 20) : kSelfHostedReplyTimeout,
    // Learning reads far more of the chat than anything else — thousands of
    // tokens on a big window — and a hosted API takes longer for that too.
    LlmTask.personFacts =>
      hosted ? const Duration(seconds: 60) : kSelfHostedReplyTimeout,
    // Someone is looking at a spinner on the chip, and a title is not worth
    // ten minutes of it.
    LlmTask.eventTitle =>
      hosted ? const Duration(seconds: 8) : const Duration(minutes: 2),
    // Nobody waits on it, but a reminder does: past this it is sent unasked.
    LlmTask.replyCheck =>
      hosted ? const Duration(seconds: 15) : const Duration(minutes: 2),
    // A picture is more for a model to read than a chat, and a local one
    // reading it on a CPU takes minutes; nothing waits on it past its own
    // short wait (see `kImageReadWait`).
    LlmTask.imageRead =>
      hosted ? const Duration(seconds: 30) : const Duration(minutes: 3),
    // The first request after a model is chosen is also the one that loads it.
    LlmTask.probe =>
      hosted ? const Duration(seconds: 12) : const Duration(minutes: 3),
  };
}

/// What asks [baseUrl]'s thinking model to answer straight away, for a task
/// too small to reason about and too urgent to wait for it.
///
/// Every server spells it differently and ignores the spellings it does not
/// know, so a self-hosted one is sent both that matter:
/// `reasoning_effort: none` — litellm, Ollama and vLLM — and the chat
/// template's `enable_thinking: false` — llama.cpp, vLLM and the Qwen
/// templates litellm passes it on to. A Qwen behind litellm went from five to
/// twelve seconds of thinking to one or two with these.
///
/// A hosted API gets only `low`: the one effort every reasoning model there
/// accepts — `none` and `minimal` are refused by some — and no template
/// switch, which a strict API refuses as an unknown field. A model that is
/// not a reasoning one refuses `reasoning_effort` outright, which is why
/// [requestCompletion] asks once more without these on a 400.
Map<String, Object?> noThinkingOptions(String baseUrl) => isHostedLlm(baseUrl)
    ? const {'reasoning_effort': 'low'}
    : const {
        'reasoning_effort': 'none',
        'chat_template_kwargs': {'enable_thinking': false},
      };

/// [noThinkingOptions] for a hosted model whose budget leaves no room for
/// thinking ([thinking] false — a hosted model's default, Sennit AI's
/// included), and nothing otherwise.
///
/// A hosted reasoning model left to its default spends a budget sized for
/// the answer alone on its reasoning and is cut off before it writes a word,
/// or inside the JSON a feature reads. A self-hosted model the user marked
/// as not thinking is left alone, as it always was; one that thinks has its
/// room.
Map<String, Object?> budgetThinkingOptions(
  String baseUrl, {
  required bool thinking,
}) => !thinking && isHostedLlm(baseUrl) ? noThinkingOptions(baseUrl) : const {};

/// A hosted API's limit for a written message.
const Duration kHostedReplyTimeout = Duration(seconds: 60);

/// A self-hosted model's limit for a written message.
const Duration kSelfHostedReplyTimeout = Duration(minutes: 10);

/// How long reaching the server may take, whatever it then takes to answer.
///
/// Kept short for every endpoint: a server that is down should say so in
/// seconds, not after the minutes a slow model is allowed.
const Duration kLlmConnectTimeout = Duration(seconds: 15);

/// POSTs [body] to [url], giving up after [timeout] and when [cancel]
/// completes.
///
/// Both abort the request itself rather than only stop waiting for it, so a
/// cancelled quick message does not keep a local model busy for the minutes
/// it was allowed. A timeout throws [TimeoutException], a cancel
/// [http.RequestAbortedException].
Future<http.Response> postLlm(
  http.Client client,
  Uri url, {
  required Map<String, String> headers,
  required String body,
  required Duration timeout,
  Future<void>? cancel,
}) async {
  final abort = Completer<void>();
  void stop() {
    if (!abort.isCompleted) abort.complete();
  }

  unawaited(cancel?.whenComplete(stop));
  final request = http.AbortableRequest('POST', url, abortTrigger: abort.future)
    ..headers.addAll(headers)
    ..body = body;
  try {
    final response = await client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(timeout);
    // Sennit AI's monthly allowance or rate limit, for the app to say once.
    noteSennitAiAnswer(url, response.statusCode, response.body);
    return response;
  } on TimeoutException {
    stop();
    rethrow;
  }
}

/// One tool the model asks to have called, from `message.tool_calls`.
class LlmToolCall {
  const LlmToolCall({
    required this.id,
    required this.name,
    required this.arguments,
  });

  /// The id the tool's result is answered under.
  final String id;

  final String name;

  /// The arguments as the model wrote them: JSON text, or whatever it made
  /// of it.
  final String arguments;

  /// The calls in an answer's `message`, skipping what is not one.
  static List<LlmToolCall> listFrom(Object? message) {
    final calls = message is Map ? message['tool_calls'] : null;
    if (calls is! List) return const [];
    return [
      for (final (index, call) in calls.indexed)
        if (call is Map && call['function'] is Map)
          if ((call['function'] as Map)['name'] case final String name
              when name.isNotEmpty)
            LlmToolCall(
              id: switch (call['id']) {
                final String id when id.isNotEmpty => id,
                _ => 'call_$index',
              },
              name: name,
              // A string as OpenAI sends it; an object as some servers do.
              arguments: switch ((call['function'] as Map)['arguments']) {
                final String text => text,
                null => '{}',
                final Object other => jsonEncode(other),
              },
            ),
    ];
  }

  /// This call as the assistant's turn repeats it.
  Map<String, Object?> toJson() => {
    'id': id,
    'type': 'function',
    'function': {'name': name, 'arguments': arguments},
  };
}

/// One chat completion's answer: the HTTP status, the text, and why the model
/// stopped.
class LlmAnswer {
  const LlmAnswer({
    required this.status,
    this.content,
    this.finishReason,
    this.toolCalls = const [],
    this.toolsRefused = false,
  });

  final int status;

  /// The answer's text, or null when the model gave none — a thinking model
  /// cut off while still reasoning leaves it empty and its reasoning in
  /// `reasoning_content`.
  final String? content;

  /// `stop`, `length`, or whatever the server said; null when it said nothing.
  final String? finishReason;

  /// The tools the model asks to have called, when the request offered any.
  final List<LlmToolCall> toolCalls;

  /// The server refused the request and its error names tools: the model, or
  /// the server as it runs, cannot use them.
  final bool toolsRefused;

  bool get ok => status == 200;

  /// Whether the model stopped at `max_tokens` rather than at its answer's
  /// end.
  bool get cutOff => finishReason == 'length';
}

/// Asks [url] for one chat completion of [body] — everything but
/// `max_tokens`, which is [maxTokens] — and reads the answer.
///
/// When the model is cut off at [maxTokens] before it wrote anything
/// [answered] accepts, it is asked once more with [retryMaxTokens], if that is
/// more: a thinking model that spent a short answer's budget on its reasoning
/// usually finishes with room to. The second answer is returned whatever it
/// is, and the caller tells the user it was cut off if it was. [timeout] is
/// per request, so a retry on a slow local model can take as long again.
///
/// [optional] is merged into [body] until the server refuses a request with
/// a 400 or 422 — it is then asked once more, and from then on, without it.
///
/// [plainMessages] replaces `body['messages']` when the server refuses those
/// — see [usePlainMessages].
///
/// A timeout throws [TimeoutException] and a cancel
/// [http.RequestAbortedException], as [postLlm] does; anything else that is
/// not JSON throws too.
Future<LlmAnswer> requestCompletion(
  http.Client client,
  Uri url, {
  required Map<String, String> headers,
  required Map<String, Object?> body,
  required int maxTokens,
  int? retryMaxTokens,
  bool Function(String content)? answered,
  required Duration timeout,
  Future<void>? cancel,
  String what = 'llm',
  Map<String, Object?> optional = const {},
  List<Map<String, String>>? plainMessages,
}) async {
  var extra = optional;
  var plain = plainMessages != null && usePlainMessages(url);
  Future<LlmAnswer> ask(int tokens) async {
    Future<http.Response> post() => postLlm(
      client,
      url,
      headers: headers,
      body: jsonEncode({
        ...body,
        ...extra,
        if (plain) 'messages': plainMessages,
        'max_tokens': tokens,
      }),
      timeout: timeout,
      cancel: cancel,
    );
    var response = await post();
    // A server that does not know one of the [optional] fields and says so:
    // the request is worth more than the option.
    if (extra.isNotEmpty &&
        (response.statusCode == 400 || response.statusCode == 422)) {
      debugPrint(
        'weft: $what: ${response.statusCode} with ${extra.keys.join(', ')}, '
        'asking without',
      );
      extra = const {};
      response = await post();
    }
    if (plainMessages != null && !plain && _refusesTurns(response.statusCode)) {
      debugPrint(
        'weft: $what: ${response.statusCode} for chat turns, asking with one '
        'message',
      );
      plain = true;
      response = await post();
      if (response.statusCode == 200) _plainEndpoints.add(_endpointKey(url));
    }
    if (response.statusCode != 200) {
      return LlmAnswer(
        status: response.statusCode,
        toolsRefused:
            body.containsKey('tools') &&
            response.statusCode != 429 &&
            response.body.toLowerCase().contains('tool'),
      );
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    final choice = (decoded is Map ? decoded['choices'] as List? : null)
        ?.whereType<Map>()
        .firstOrNull;
    final message = choice?['message'];
    return LlmAnswer(
      status: 200,
      content: message is Map ? message['content'] as String? : null,
      finishReason: choice?['finish_reason'] as String?,
      toolCalls: LlmToolCall.listFrom(message),
    );
  }

  final first = await ask(maxTokens);
  final more = retryMaxTokens ?? maxTokens;
  if (!first.ok || !first.cutOff || more <= maxTokens) return first;
  final content = first.content;
  if (content != null && (answered?.call(content) ?? false)) return first;
  debugPrint('weft: $what: cut off at $maxTokens tokens, asking with $more');
  return ask(more);
}

/// Asks [url] for one chat completion of [body], streamed, calling [onContent]
/// with the whole answer so far each time a piece of it arrives.
///
/// For a draft the user is watching being written: a local model that takes
/// a minute for a reply shows its first words in seconds. A server that
/// ignores `stream` and answers in one piece is read the way
/// [requestCompletion] reads it, with [onContent] called once — so is the
/// model on the phone when it is not asked to stream, and a test's
/// `MockClient`.
///
/// [timeout] bounds the whole answer, not the gap between pieces, as it does
/// for every other request; [cancel] aborts it. [optional] is dropped after a
/// 400 or 422, and [plainMessages] taken after a refusal, as
/// [requestCompletion] does. There is no second ask after a cut-off answer:
/// the caller gives the room for one ask.
Future<LlmAnswer> streamCompletion(
  http.Client client,
  Uri url, {
  required Map<String, String> headers,
  required Map<String, Object?> body,
  required int maxTokens,
  required Duration timeout,
  void Function(String soFar)? onContent,
  Future<void>? cancel,
  String what = 'llm',
  Map<String, Object?> optional = const {},
  List<Map<String, String>>? plainMessages,
}) async {
  final abort = Completer<void>();
  void stop() {
    if (!abort.isCompleted) abort.complete();
  }

  unawaited(cancel?.whenComplete(stop));

  Future<LlmAnswer> ask(
    Map<String, Object?> extra, {
    bool plain = false,
  }) async {
    final request =
        http.AbortableRequest('POST', url, abortTrigger: abort.future)
          ..headers.addAll(headers)
          ..body = jsonEncode({
            ...body,
            ...extra,
            if (plain) 'messages': plainMessages,
            'max_tokens': maxTokens,
            'stream': true,
          });
    final response = await client.send(request);
    if (response.statusCode != 200) {
      await response.stream.drain<void>();
      return LlmAnswer(status: response.statusCode);
    }
    final type = response.headers['content-type'] ?? '';
    if (!type.contains('event-stream')) {
      final decoded = jsonDecode(utf8.decode(await response.stream.toBytes()));
      final choice = (decoded is Map ? decoded['choices'] as List? : null)
          ?.whereType<Map>()
          .firstOrNull;
      final message = choice?['message'];
      final content = message is Map ? message['content'] as String? : null;
      if (content != null) onContent?.call(content);
      return LlmAnswer(
        status: 200,
        content: content,
        finishReason: choice?['finish_reason'] as String?,
      );
    }

    final text = StringBuffer();
    String? finish;
    final ended = Completer<void>();
    late final StreamSubscription<String> lines;
    // Listened to rather than looped over: `[DONE]` ends the answer without
    // waiting for the connection to — breaking out of an `await for` waits
    // on the cancel, and a connection kept open never gives it.
    lines = response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (!line.startsWith('data:') || ended.isCompleted) return;
            final data = line.substring(5).trim();
            if (data.isEmpty) return;
            if (data == '[DONE]') {
              ended.complete();
              unawaited(lines.cancel());
              return;
            }
            final Object? chunk;
            try {
              chunk = jsonDecode(data);
            } on FormatException {
              return;
            }
            final choice = (chunk is Map ? chunk['choices'] as List? : null)
                ?.whereType<Map>()
                .firstOrNull;
            if (choice == null) return;
            finish = choice['finish_reason'] as String? ?? finish;
            final delta = choice['delta'];
            final piece = delta is Map ? delta['content'] : null;
            if (piece is String && piece.isNotEmpty) {
              text.write(piece);
              onContent?.call(text.toString());
            }
          },
          onError: (Object error, StackTrace stack) {
            if (!ended.isCompleted) ended.completeError(error, stack);
          },
          onDone: () {
            if (!ended.isCompleted) ended.complete();
          },
          cancelOnError: true,
        );
    await ended.future;
    return LlmAnswer(
      status: 200,
      content: text.isEmpty ? null : text.toString(),
      finishReason: finish,
    );
  }

  Future<LlmAnswer> run() async {
    final startPlain = plainMessages != null && usePlainMessages(url);
    var extra = optional;
    var answer = await ask(extra, plain: startPlain);
    if (optional.isNotEmpty && (answer.status == 400 || answer.status == 422)) {
      debugPrint(
        'weft: $what: ${answer.status} with ${optional.keys.join(', ')}, '
        'asking without',
      );
      extra = const {};
      answer = await ask(extra, plain: startPlain);
    }
    if (plainMessages != null && !startPlain && _refusesTurns(answer.status)) {
      debugPrint(
        'weft: $what: ${answer.status} for chat turns, asking with one message',
      );
      answer = await ask(extra, plain: true);
      if (answer.ok) _plainEndpoints.add(_endpointKey(url));
    }
    return answer;
  }

  try {
    return await run().timeout(timeout);
  } on TimeoutException {
    stop();
    rethrow;
  }
}

/// The endpoints that refused a reply prompt's chat turns and answered the
/// same prompt as one message, for the life of the process.
///
/// Some chat templates have no system role (Gemma's) or raise on anything
/// but strictly alternating `user`/`assistant` turns (several Mistral and
/// Llama ones in llama.cpp), and say so with a 400, a 422 or — a template
/// that raises inside the server — a 500. One refusal costs one more request;
/// after that, the endpoint is sent the one message straight away.
final Set<String> _plainEndpoints = {};

String _endpointKey(Uri url) => url.toString();

/// Whether [url] has refused chat turns before, so a request with
/// `plainMessages` should send those from the start.
bool usePlainMessages(Uri url) => _plainEndpoints.contains(_endpointKey(url));

/// Forgets which endpoints refused chat turns. For tests.
@visibleForTesting
void resetPlainEndpoints() => _plainEndpoints.clear();

bool _refusesTurns(int status) =>
    status == 400 || status == 422 || status == 500;
