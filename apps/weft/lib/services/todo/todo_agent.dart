import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:weft_ai/weft_ai.dart' show AiFeature, AiPrompt;
import 'package:weft_domain/weft_domain.dart';

import '../ai/auto_reply_service.dart' show AutoReplyEndpoint;
import '../ai/conversation_context.dart';
import '../ai/person_memory.dart' show AiMemory;
import '../ai/voice_transcripts.dart';
import 'todo_assistant.dart';
import 'todo_item.dart';
import 'todo_sources.dart';

/// How long a conversation has to be quiet before it is read.
///
/// People ask in three bubbles: "hey", "could you bring the cable", "the long
/// one". Reading after each would be three completions, the first two of them
/// about a request that has not been made yet.
const Duration kTodoSettle = Duration(seconds: 20);

/// Watches messages and keeps the to-do list in step with them.
///
/// Off unless the user switched it on, and dormant without an endpoint. A
/// message reaches the model only when [mightConcernTodo] thinks it could
/// matter, or when the chat already has open entries the assistant could tick
/// off. The context it sends is the same bounded, in-memory buffer the other
/// AI features use — what arrived this session, never history fetched for the
/// purpose.
///
/// The orchestration only, like `AutoReplyService`: the prompt and the parser
/// are [proposeTodoChanges], the list is whatever [apply] writes to, and every
/// lookup is a function read per message so a switch flipped in settings
/// affects the next message.
class TodoAgent {
  TodoAgent({
    required Stream<WeftMessage> incoming,
    required Chat? Function(String roomId) chatForRoom,
    required bool Function(String chatId) isServiceChat,
    required bool Function(Chat chat) isBroadcast,
    required bool Function() enabled,
    bool Function(String chatId)? isExcluded,
    required AutoReplyEndpoint? Function() endpoint,
    required List<TodoItem> Function(String chatId) openItemsFor,
    List<TodoItem> Function(String chatId)? finishedItemsFor,
    required void Function(Chat chat, TodoChanges changes) apply,
    AiMemory? Function(Chat chat, List<WeftMessage> recent)? memory,
    void Function(TodoProblem? problem)? onReviewed,
    VoiceTranscripts? Function()? voices,
    void Function(Chat chat, WeftMessage message)? onMessage,
    TodoProposer? proposer,
    Duration settle = kTodoSettle,
    DateTime Function()? now,
  }) : _incoming = incoming,
       _chatForRoom = chatForRoom,
       _isServiceChat = isServiceChat,
       _isBroadcast = isBroadcast,
       _enabled = enabled,
       _isExcluded = isExcluded ?? _never,
       _endpoint = endpoint,
       _openItemsFor = openItemsFor,
       _finishedItemsFor = finishedItemsFor,
       _apply = apply,
       _memory = memory,
       _onReviewed = onReviewed,
       _voices = voices,
       _onMessage = onMessage,
       _proposer = proposer ?? proposeTodoChanges,
       _settle = settle,
       _now = now ?? DateTime.now;

  final Stream<WeftMessage> _incoming;
  final Chat? Function(String roomId) _chatForRoom;
  final bool Function(String chatId) _isServiceChat;
  final bool Function(Chat chat) _isBroadcast;
  final bool Function() _enabled;

  /// Whether the user left a chat out of the list. Read per message and
  /// again around the review, so a chat excluded while the model is thinking
  /// gets nothing applied.
  final bool Function(String chatId) _isExcluded;
  final AutoReplyEndpoint? Function() _endpoint;
  final List<TodoItem> Function(String chatId) _openItemsFor;

  /// The entries from a chat already done, most recent first, shown to the
  /// model so the request that led to one is not read as a new one.
  final List<TodoItem> Function(String chatId)? _finishedItemsFor;
  final void Function(Chat chat, TodoChanges changes) _apply;

  /// What the prompt is told about [Chat] and its people, or null — the
  /// personal memory gate, read per review.
  final AiMemory? Function(Chat chat, List<WeftMessage> recent)? _memory;

  /// Told after every review the model was asked for: null when it answered
  /// and its answer was applied (with changes or without), the problem when
  /// not — so the list can say quietly that it is not being kept, rather
  /// than just stay as it was.
  final void Function(TodoProblem? problem)? _onReviewed;
  final TodoProposer _proposer;

  /// Told of every message the assistant may know of, whether or not there is
  /// a model to ask: what the user already has on the list may be asked for
  /// again. Not of those in chats left out of the list.
  final void Function(Chat chat, WeftMessage message)? _onMessage;

  /// Turns a voice message into words, so "can you pick up the keys" said
  /// rather than typed is a to-do too. Null, or null from it, skips voice.
  final VoiceTranscripts? Function()? _voices;
  final Duration _settle;
  final DateTime Function() _now;

  StreamSubscription<WeftMessage>? _sub;
  final ConversationContext<WeftMessage> _context =
      ConversationContext<WeftMessage>();
  final Map<String, Timer> _timers = {};
  final Set<String> _inFlight = {};

  /// Conversations that changed while their completion was running, read
  /// again once it lands so the newest message is never the one skipped.
  final Set<String> _dirty = {};

  void start() {
    _sub ??= _incoming.listen(
      (message) => unawaited(handleMessage(message)),
      onError: (Object error) =>
          debugPrint('weft: to-do stream failed: ${error.runtimeType}'),
    );
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _context.clear();
  }

  /// Remembers [message] and, when it might matter, schedules a read of its
  /// conversation. With a zero settle the read happens before this returns,
  /// which is what the tests use.
  Future<void> handleMessage(WeftMessage arrived) async {
    var message = arrived;
    final chat = _chatForRoom(message.roomId);
    if (chat == null) return;
    if (_isServiceChat(chat.id) || _isBroadcast(chat)) return;
    if (chat.isPendingRequest) return;
    if (_isExcluded(chat.id)) {
      // Before transcribing, so an excluded chat's voice is not heard, and
      // nothing of it is kept: switched back on, the assistant starts from
      // what arrives then, not from what came while it was told to look away.
      _context.forget(chat.id);
      _timers.remove(chat.id)?.cancel();
      return;
    }
    if (message.redacted) return;
    if (message.canTranscribe) {
      final heard = await _heard(message);
      if (heard == null) return;
      message = heard;
    } else if (message.kind != MessageKind.text) {
      return;
    }

    _onMessage?.call(chat, message);

    // Remembered even while the feature is off, so switching it on mid-way
    // through a conversation reads the conversation, not its last line.
    _context.remember(chat.id, message);
    // A reply Sennit wrote itself is not something the user promised.
    if (message.isAutoReply) return;
    if (!_enabled() || _endpoint() == null) return;

    final cue = mightConcernTodo(message.searchableText);
    if (!cue && _openItemsFor(chat.id).isEmpty) return;

    if (_settle == Duration.zero) return review(chat.id);
    _timers.remove(chat.id)?.cancel();
    _timers[chat.id] = Timer(_settle, () {
      _timers.remove(chat.id);
      unawaited(review(chat.id));
    });
  }

  /// [message] with its transcript, or null when it has none and cannot get
  /// one — transcription off, not allowed for the network, or failed.
  Future<WeftMessage?> _heard(WeftMessage message) async {
    VoiceTranscripts? voices;
    try {
      voices = _voices?.call();
    } on Object {
      voices = null;
    }
    if (voices == null) return null;
    final heard = await heardMessages(voices, [message]);
    final text = heard.first.transcript;
    return text == null || text.trim().isEmpty ? null : heard.first;
  }

  /// Reads [chatId]'s conversation and applies whatever the model proposes.
  Future<void> review(String chatId) async {
    if (!_inFlight.add(chatId)) {
      _dirty.add(chatId);
      return;
    }
    try {
      final recent = _context.ofChat(chatId, _chatForRoom);
      if (recent.isEmpty) return;
      final chat = _chatForRoom(recent.last.roomId);
      final endpoint = _endpoint();
      if (chat == null || endpoint == null || !_enabled()) return;
      if (_isExcluded(chat.id)) return;

      final open = _openItemsFor(chatId);
      final changes = await _proposer(
        baseUrl: endpoint.baseUrl,
        model: endpoint.model,
        apiKey: endpoint.apiKey,
        chatTitle: chat.title,
        transcript: fitTranscript(
          transcriptLinesFor(recent),
          endpoint.budget.forFeature(AiFeature.todo).transcriptChars,
        ),
        open: open,
        finished: _finishedItemsFor?.call(chatId) ?? const [],
        today: _now(),
        budget: endpoint.budget,
        memory: _memory?.call(chat, recent),
        promptTemplate: endpoint.prompts[AiPrompt.todo],
      );
      // Switched off while the model was thinking: drop the answer.
      if (changes != null &&
          !changes.isEmpty &&
          _enabled() &&
          !_isExcluded(chat.id)) {
        _apply(chat, withTodoSources(changes, recent, open: open));
        debugPrint(
          'weft: to-do review applied ${changes.add.length} added, '
          '${changes.complete.length} done, ${changes.edit.length} changed, '
          '${changes.remove.length} removed',
        );
      }
      _onReviewed?.call(null);
    } on TodoReviewFailed catch (failure) {
      // What failed and how, never the chat or its words.
      debugPrint('weft: to-do review failed: $failure');
      _onReviewed?.call(failure.problem);
    } on Object catch (error, stack) {
      // A bug here, not the model: said once in the log by its type and
      // where, and on the list like an answer that could not be used, rather
      // than the list just going quiet.
      debugPrint(
        'weft: to-do review failed: ${error.runtimeType}\n'
        '${_firstFrames(stack)}',
      );
      _onReviewed?.call(TodoProblem.unreadable);
    } finally {
      _inFlight.remove(chatId);
      if (_dirty.remove(chatId)) unawaited(review(chatId));
    }
  }
}

bool _never(String _) => false;

/// The top of [stack], where a failure happened, without anything the
/// failure itself said.
String _firstFrames(StackTrace stack) =>
    stack.toString().split('\n').take(4).join('\n');
