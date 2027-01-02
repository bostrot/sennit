import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:http/http.dart' as http;
import 'package:weft_ai/weft_ai.dart';

import '../ai/ai_binding.dart';
import '../schedule/when.dart';
import 'companion.dart';
import 'companion_prompt.dart';
import 'companion_tool_kit.dart';
import 'companion_tools.dart';

/// Messages to other people from the end of the conversation, for the model
/// to know what became of them.
String? companionCardsBlock(List<CompanionMessage> conversation) {
  final recent = conversation.length > 12
      ? conversation.sublist(conversation.length - 12)
      : conversation;
  // Of several about one scheduled message, how it is now.
  final latest = {
    for (final message in recent) ?message.card?.scheduledId: message.id,
  };
  final lines = [
    for (final message in recent)
      if (message.card case final card?
          when card.scheduledId == null ||
              latest[card.scheduledId] == message.id)
        '${_cardWhat(card)} ${card.title}'
            '${card.isBroadcast ? ' (a broadcast list)' : ' (${card.network})'}, '
            '${switch (card.status) {
              CompanionCardStatus.pending => 'waiting for the user to say yes',
              CompanionCardStatus.sending => 'being sent',
              CompanionCardStatus.sent => 'sent',
              CompanionCardStatus.scheduled => 'on the list of scheduled messages, id ${card.scheduledId}',
              CompanionCardStatus.unscheduled => 'taken off the list of scheduled messages',
              CompanionCardStatus.cancelled => 'refused by the user',
              CompanionCardStatus.failed => 'did not work',
              CompanionCardStatus.deleted => 'sent, then deleted',
            }}: ${_short(message.text)}',
  ];
  return lines.isEmpty
      ? null
      : companionUntrusted('the messages shown so far', lines.join('\n'));
}

/// Enough of a message to know which one it was.
String _short(String text) =>
    text.length > 200 ? '${text.characters.take(200)}…' : text;

String _cardWhat(CompanionSendCard card) {
  final at = card.dueAt == null ? '' : ' for ${spokenMoment(card.dueAt!)}';
  return switch (card.action) {
    CompanionCardAction.send => 'To',
    CompanionCardAction.schedule => 'Scheduled$at, to',
    CompanionCardAction.change => 'Change of a scheduled message, now$at, to',
    CompanionCardAction.cancel => 'Cancelling the scheduled message$at, to',
  };
}

/// Asks the model for the companion's answer, letting it use [kit] on the
/// way: at most [maxCalls] calls, then it has to answer with what it has.
///
/// Each request to the model may take as long as any other of the
/// companion's, which for a model at home is minutes. Stopping [kit] ends
/// whatever is going on. [onSupport] hears whether the model could use
/// tools; one that cannot answers without them.
Future<CompanionResult> askCompanionWithTools({
  required String baseUrl,
  required String model,
  String? apiKey,
  required String system,
  required List<CompanionMessage> conversation,
  bool systemHoldsSennitData = false,
  bool systemHoldsOthersText = false,
  required CompanionToolKit kit,
  void Function({required bool usesTools})? onSupport,
  LlmBudget? budget,
  LlmClient? client,
  Duration? timeout,
  int maxCalls = kCompanionMaxToolCalls,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  final limits = budget ?? LlmBudget.resolve(base);
  final room = limits.forFeature(AiFeature.quickMessage);
  final llm = client ?? openLlmClient();
  CompanionResult failed(CompanionFailure why) => (answer: null, failure: why);

  Future<CompanionResult> withoutTools() => askCompanion(
    baseUrl: base,
    model: model,
    apiKey: apiKey,
    system:
        '$system\n\nYou cannot look at chats, send messages or use any tool. '
        'If the user asks for that, say so.',
    conversation: conversation,
    systemHoldsSennitData: systemHoldsSennitData,
    systemHoldsOthersText: systemHoldsOthersText || kit.hasOthersText,
    budget: limits,
    client: llm,
    timeout: timeout,
  );

  try {
    final cards = companionCardsBlock(conversation);
    // Before the first call: what an earlier answer read counts as well, for
    // as long as anything of it is in here.
    if (systemHoldsSennitData ||
        cards != null ||
        companionTurnsHoldSennitData(
          conversation,
          maxMessages: room.maxMessages.clamp(6, 40),
          maxChars: room.transcriptChars,
        )) {
      kit.noteSennitData();
    }
    if (systemHoldsOthersText ||
        companionTurnsHoldOthersText(
          conversation,
          maxMessages: room.maxMessages.clamp(6, 40),
          maxChars: room.transcriptChars,
        )) {
      kit.noteOthersText();
    }
    Map<String, Object?> instructions() => {
      'role': 'system',
      'content': [system, kit.rules(clock.now()), ?cards].join('\n\n'),
    };
    // What the window has left for the conversation and the tools' answers.
    int left() =>
        (limits.contextTokens - room.maxTokens) * kLlmCharsPerToken -
        kit.definitions.toString().length -
        '${instructions()['content']}'.length;
    while (left() < kCompanionToolRoom + kCompanionTurnsRoom &&
        kit.withholdOne()) {}
    var space = left();
    // The older part of a long conversation makes way for the answers, or no
    // tool could be used in it.
    final turns = companionTurns(
      conversation,
      maxMessages: room.maxMessages.clamp(6, 40),
      maxChars: math.min(
        room.transcriptChars,
        math.max(kCompanionTurnsRoom, space - kCompanionToolRoom),
      ),
    );
    space -= turns.fold<int>(0, (sum, m) => sum + '${m['content']}'.length);
    final messages = <Map<String, Object?>>[instructions(), ...turns];
    var calls = 0;
    // One round per call at most, one to answer, one for a model that asks
    // for tools once more when told not to.
    for (var round = 0; round < maxCalls + 2; round++) {
      final definitions = kit.definitions;
      final last = calls >= maxCalls || space < 1000;
      final answer = await llm.complete(
        LlmRequest(
          url: Uri.parse('$base/chat/completions'),
          headers: {
            'Content-Type': 'application/json',
            if (apiKey != null && apiKey.isNotEmpty)
              'Authorization': 'Bearer $apiKey',
          },
          body: {
            'model': model,
            'temperature': 0.6,
            'messages': messages,
            if (definitions.isNotEmpty) 'tools': definitions,
            if (definitions.isNotEmpty && last) 'tool_choice': 'none',
          },
          maxTokens: room.maxTokens,
          retryMaxTokens: room.retryMaxTokens,
          answered: (content) => parseCompanionAnswer(content).text.isNotEmpty,
          optional: budgetThinkingOptions(base, thinking: limits.thinking),
          timeout: timeout ?? llmResponseTimeout(base, LlmTask.quickMessage),
          cancel: kit.stopped,
          what: 'companion tools',
        ),
      );
      if (!answer.ok) {
        debugPrint('weft: companion: endpoint answered ${answer.status}');
        if (round > 0) return failed(CompanionFailure.unreachable);
        if (answer.toolsRefused) {
          onSupport?.call(usesTools: false);
          return await withoutTools();
        }
        if (const {400, 404, 422, 501}.contains(answer.status)) {
          final plain = await withoutTools();
          if (plain.answer != null) onSupport?.call(usesTools: false);
          return plain;
        }
        return failed(CompanionFailure.unreachable);
      }
      if (answer.toolCalls.isEmpty) {
        final content = answer.content;
        // A server that passes the model's tool calls through as text has no
        // support for them switched on.
        if (content != null && content.contains('<tool_call>')) {
          onSupport?.call(usesTools: false);
          return await withoutTools();
        }
        final parsed = content == null ? null : parseCompanionAnswer(content);
        if (parsed == null || parsed.text.isEmpty) {
          return failed(CompanionFailure.empty);
        }
        return (
          answer: (
            text: parsed.text,
            // What was read here came from others, and must not become
            // something the companion believes about the user for good.
            remember: calls == 0 ? parsed.remember : const <String>[],
            crisis: parsed.crisis,
            fromSennit: kit.hasSennitData,
            fromOthers: kit.hasOthersText,
          ),
          failure: null,
        );
      }
      if (round == 0) onSupport?.call(usesTools: true);
      if (last && round > maxCalls) break;
      messages.add({
        'role': 'assistant',
        'content': answer.content ?? '',
        'tool_calls': [for (final call in answer.toolCalls) call.toJson()],
      });
      for (final call in answer.toolCalls) {
        String result;
        if (calls >= maxCalls || space < 1000) {
          result =
              'No more tools for this answer. Not done. Answer now with what '
              'you have, and say what is missing.';
        } else {
          calls++;
          result = await kit.run(
            call,
            maxChars: math.min(space - 500, math.max(1500, space ~/ 2)),
          );
          if (kit.isStopped) return failed(CompanionFailure.stopped);
        }
        space -= result.length + call.arguments.length;
        messages.add({
          'role': 'tool',
          'tool_call_id': call.id,
          'content': result,
        });
      }
    }
    return failed(CompanionFailure.toolLimit);
  } on http.RequestAbortedException {
    return failed(CompanionFailure.stopped);
  } on TimeoutException {
    debugPrint('weft: companion: timed out');
    return failed(CompanionFailure.timedOut);
  } on Object catch (error) {
    debugPrint('weft: companion: request failed (${error.runtimeType})');
    return failed(CompanionFailure.unreachable);
  } finally {
    if (client == null) llm.close();
  }
}

/// Whether [model] uses a tool when told to: a request with nothing of the
/// user's in it. Null when it could not be asked.
Future<bool?> probeToolSupport({
  required String baseUrl,
  required String model,
  String? apiKey,
  LlmBudget? budget,
  LlmClient? client,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  final limits = budget ?? LlmBudget.resolve(base);
  final llm = client ?? openLlmClient();
  try {
    final answer = await llm.complete(
      LlmRequest(
        url: Uri.parse('$base/chat/completions'),
        headers: {
          'Content-Type': 'application/json',
          if (apiKey != null && apiKey.isNotEmpty)
            'Authorization': 'Bearer $apiKey',
        },
        body: {
          'model': model,
          'temperature': 0,
          'messages': const [
            {
              'role': 'user',
              'content': 'Call the tool named check. Write nothing else.',
            },
          ],
          'tools': const [
            {
              'type': 'function',
              'function': {
                'name': 'check',
                'description': 'Checks that tools work.',
                'parameters': {
                  'type': 'object',
                  'properties': <String, Object?>{},
                },
              },
            },
          ],
        },
        maxTokens: limits.forFeature(AiFeature.quickMessage).maxTokens,
        optional: budgetThinkingOptions(base, thinking: limits.thinking),
        timeout: llmResponseTimeout(base, LlmTask.probe),
        what: 'companion tool check',
      ),
    );
    if (answer.ok) return answer.toolCalls.isNotEmpty;
    return answer.toolsRefused ? false : null;
  } on Object catch (error) {
    debugPrint('weft: companion: tool check failed (${error.runtimeType})');
    return null;
  } finally {
    if (client == null) llm.close();
  }
}
