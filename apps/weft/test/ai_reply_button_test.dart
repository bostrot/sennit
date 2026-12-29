import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/app/auto_reply_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/reply_draft_providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/ai_reply_button.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft/features/settings/pro_screen.dart';
import 'package:weft/services/ai/auto_reply_service.dart';
import 'package:weft/services/ai/reply_draft.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'support/recording_repository.dart';

/// The composer's AI button: a tap writes a reply draft into the field, never
/// sends it; chips above the field fill it too. The model is a `MockClient`
/// that tells the chips' request from the draft's by the chips' JSON format.
void main() {
  group('AiReplyButton', () {
    Future<void> pumpButton(
      WidgetTester tester, {
      required AiComposerState state,
      bool busy = false,
      bool hasText = false,
      ValueChanged<ReplyDraftMode>? onWrite,
      VoidCallback? onCancel,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: Scaffold(
            body: Center(
              child: AiReplyButton(
                state: state,
                busy: busy,
                hasText: hasText,
                onWrite: onWrite ?? (_) {},
                onCancel: onCancel ?? () {},
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('ready: a tap asks for a reply', (tester) async {
      final asked = <ReplyDraftMode>[];
      await pumpButton(
        tester,
        state: AiComposerState.ready,
        onWrite: asked.add,
      );
      final l10n = tester.element(find.byType(AiReplyButton)).l10n;
      expect(find.byTooltip(l10n.aiReplyTooltip), findsOneWidget);
      expect(find.byType(Badge), findsNothing);

      await tester.tap(find.byKey(const ValueKey('ai-reply-button')));
      expect(asked, [ReplyDraftMode.reply]);
    });

    testWidgets('a long press offers the rewrites, only with text', (
      tester,
    ) async {
      final asked = <ReplyDraftMode>[];
      await pumpButton(
        tester,
        state: AiComposerState.ready,
        onWrite: asked.add,
      );
      final l10n = tester.element(find.byType(AiReplyButton)).l10n;

      await tester.longPress(find.byKey(const ValueKey('ai-reply-button')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.aiReplyMenuWrite), findsOneWidget);
      final shorter = tester.widget<MenuItemButton>(
        find.widgetWithText(MenuItemButton, l10n.aiReplyMenuShorter),
      );
      expect(shorter.onPressed, isNull);

      await pumpButton(
        tester,
        state: AiComposerState.ready,
        hasText: true,
        onWrite: asked.add,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.aiReplyMenuShorter));
      await tester.pumpAndSettle();
      expect(asked, [ReplyDraftMode.shorter]);
    });

    testWidgets('locked: badged, and still answers a tap', (tester) async {
      final asked = <ReplyDraftMode>[];
      await pumpButton(
        tester,
        state: AiComposerState.locked,
        onWrite: asked.add,
      );
      expect(find.byType(Badge), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ai-reply-button')));
      expect(asked, [ReplyDraftMode.reply]);
    });

    testWidgets('no model: says where to set one up', (tester) async {
      await pumpButton(tester, state: AiComposerState.noProvider);
      final l10n = tester.element(find.byType(AiReplyButton)).l10n;
      expect(find.byTooltip(l10n.aiReplySetUpTooltip), findsOneWidget);
    });

    testWidgets('busy: a spinner, and a tap cancels', (tester) async {
      var cancelled = false;
      await pumpButton(
        tester,
        state: AiComposerState.ready,
        busy: true,
        onCancel: () => cancelled = true,
      );
      final l10n = tester.element(find.byType(AiReplyButton)).l10n;
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(find.byTooltip(l10n.aiReplyCancelTooltip));
      expect(cancelled, isTrue);
    });
  });

  group('in the chat', () {
    const mergedChat = 'merged:anna';

    late DemoChatRepository demo;
    late _ChangingRepository repository;
    late List<Map<String, Object?>> drafts;
    late List<Map<String, Object?>> chipRequests;

    setUp(() {
      clearMessageDocumentCache();
      demo = DemoChatRepository(uploadTick: Duration.zero);
      repository = _ChangingRepository(demo);
      drafts = [];
      chipRequests = [];
    });
    tearDown(() => demo.dispose());

    http.Response completion(String content) => http.Response(
      jsonEncode({
        'choices': [
          {
            'message': {'content': content},
          },
        ],
      }),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

    bool isChips(Map<String, Object?> body) =>
        (((body['messages']! as List).first as Map)['content'] as String)
            .contains('"replies"');

    http.Client answering(
      List<String> answers, {
      List<String> chips = const [],
    }) {
      var i = 0;
      return MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, Object?>;
        if (isChips(body)) {
          chipRequests.add(body);
          return completion(jsonEncode({'replies': chips}));
        }
        drafts.add(body);
        return completion(answers[i++ % answers.length]);
      });
    }

    Future<void> pump(
      WidgetTester tester, {
      AiComposerState state = AiComposerState.ready,
      http.Client? client,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatRepositoryProvider.overrideWithValue(repository),
            autoReplyEndpointProvider.overrideWithValue(
              state == AiComposerState.ready
                  ? const AutoReplyEndpoint(
                      baseUrl: 'http://llm.test/v1',
                      model: 'small',
                    )
                  : null,
            ),
            aiComposerStateProvider.overrideWithValue(state),
            replyDraftClientProvider.overrideWithValue(
              client == null ? null : HttpLlmClient(client),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            home: const ChatView(chatId: mergedChat),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Finder button() => find.byKey(const ValueKey('ai-reply-button'));

    String composerText(WidgetTester tester) =>
        tester.widget<TextField>(find.byType(TextField).last).controller!.text;

    Iterable<Object?> sends() => repository.calls
        .where((c) => c.method == 'send' || c.method == 'sendRich')
        .map((c) => c.body);

    String systemPrompt(Map<String, Object?> body) =>
        ((body['messages']! as List).first as Map)['content'] as String;

    testWidgets('a tap puts a draft into the composer, unsent', (tester) async {
      await pump(
        tester,
        client: answering(['Sounds great, see you then!', 'Yes, works!']),
      );
      final l10n = tester.element(find.byType(ChatView)).l10n;

      expect(button(), findsOneWidget);
      await tester.tap(button());
      await tester.pumpAndSettle();

      expect(composerText(tester), 'Sounds great, see you then!');
      expect(find.text(l10n.aiReplyWritten), findsOneWidget);
      expect(sends(), isEmpty);
      expect(drafts.single['stream'], isTrue);
      expect(systemPrompt(drafts.single), contains("chat with Anna"));

      // Regenerate replaces the draft, from the same starting point.
      await tester.tap(find.byTooltip(l10n.quickMessageRegenerate));
      await tester.pumpAndSettle();
      expect(composerText(tester), 'Yes, works!');
      expect(drafts, hasLength(2));
      expect(sends(), isEmpty);
    });

    testWidgets('typed text is what the reply starts from, and Undo restores '
        'it', (tester) async {
      await pump(
        tester,
        client: answering(['Sorry, I can\'t make it this time.']),
      );
      final l10n = tester.element(find.byType(ChatView)).l10n;

      await tester.enterText(find.byType(TextField).last, 'say no politely');
      await tester.pumpAndSettle();
      await tester.tap(button());
      await tester.pumpAndSettle();

      expect(systemPrompt(drafts.single), contains('say no politely'));
      expect(composerText(tester), 'Sorry, I can\'t make it this time.');

      await tester.tap(find.text(l10n.aiReplyUndo));
      await tester.pumpAndSettle();
      expect(composerText(tester), 'say no politely');
      expect(find.text(l10n.aiReplyWritten), findsNothing);
      expect(sends(), isEmpty);
    });

    testWidgets('a streamed answer ends up whole in the composer', (
      tester,
    ) async {
      final client = MockClient.streaming((request, body) async {
        await body.drain<void>();
        String chunk(String text) =>
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': text},
                },
              ],
            })}\n\n';
        return http.StreamedResponse(
          Stream.fromIterable([
            utf8.encode(chunk('<think>hm</think>')),
            utf8.encode(chunk('Klar, ')),
            utf8.encode(chunk('bis Samstag!')),
            utf8.encode('data: [DONE]\n\n'),
          ]),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });
      await pump(tester, client: client);

      await tester.tap(button());
      await tester.pumpAndSettle();
      expect(composerText(tester), 'Klar, bis Samstag!');
      expect(sends(), isEmpty);
    });

    testWidgets('Cancel aborts a slow model and puts the text back', (
      tester,
    ) async {
      var aborted = false;
      final client = MockClient.streaming((request, body) async {
        final sent = jsonDecode(await body.bytesToString()) as Map;
        if (isChips(sent.cast())) {
          return http.StreamedResponse(
            Stream.value(utf8.encode('{"choices":[]}')),
            200,
          );
        }
        await (request as http.Abortable).abortTrigger;
        aborted = true;
        throw http.RequestAbortedException(request.url);
      });
      await pump(tester, client: client);
      final l10n = tester.element(find.byType(ChatView)).l10n;

      await tester.enterText(find.byType(TextField).last, 'mine');
      await tester.tap(button());
      await tester.pump();
      expect(find.text(l10n.aiReplyWriting), findsOneWidget);

      await tester.tap(find.byTooltip(l10n.aiReplyCancelTooltip));
      await tester.pumpAndSettle();
      expect(aborted, isTrue);
      expect(find.text(l10n.aiReplyWriting), findsNothing);
      expect(composerText(tester), 'mine');
      expect(find.textContaining(l10n.aiReplyFailed('')), findsNothing);
      expect(sends(), isEmpty);
    });

    testWidgets('a failed draft says why and leaves the field as it was', (
      tester,
    ) async {
      await pump(tester, client: answering(['<think>hmm, what']));
      final l10n = tester.element(find.byType(ChatView)).l10n;

      await tester.enterText(find.byType(TextField).last, 'mine');
      await tester.tap(button());
      await tester.pumpAndSettle();

      expect(
        find.text(l10n.aiReplyFailed(l10n.autoReplyOutcomeRefused)),
        findsOneWidget,
      );
      expect(composerText(tester), 'mine');
    });

    testWidgets('no model set up: the button says where, writes nothing', (
      tester,
    ) async {
      await pump(tester, state: AiComposerState.noProvider);
      final l10n = tester.element(find.byType(ChatView)).l10n;

      expect(button(), findsOneWidget);
      await tester.tap(button());
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.aiReplyNoEndpoint(l10n.settingsEndpointsTitle)),
        findsOneWidget,
      );
      expect(composerText(tester), isEmpty);
    });

    testWidgets('locked: the button sells Pro instead', (tester) async {
      await pump(tester, state: AiComposerState.locked);
      await tester.tap(button());
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(ProScreen), findsOneWidget);
    });

    testWidgets('switched off: no button', (tester) async {
      await pump(tester, state: AiComposerState.hidden);
      expect(button(), findsNothing);
    });

    testWidgets('chips for the newest incoming message fill the field', (
      tester,
    ) async {
      await pump(
        tester,
        client: answering(const ['x'], chips: ['Sure!', 'Not today']),
      );
      expect(chipRequests, hasLength(1));
      expect(find.widgetWithText(ActionChip, 'Sure!'), findsOneWidget);

      await tester.tap(find.widgetWithText(ActionChip, 'Not today'));
      await tester.pumpAndSettle();
      expect(composerText(tester), 'Not today');
      expect(find.byType(AiReplyChips), findsNothing);
      expect(sends(), isEmpty);
    });

    testWidgets('chips go when the chat is taken apart, though its last '
        'message is the same', (tester) async {
      final late = Completer<void>();
      var asked = 0;
      await pump(
        tester,
        client: MockClient((request) async {
          chipRequests.add(jsonDecode(request.body) as Map<String, Object?>);
          if (++asked > 1) await late.future;
          return completion(
            jsonEncode({
              'replies': asked > 1 ? ['For these two'] : ['For all three'],
            }),
          );
        }),
      );
      expect(find.widgetWithText(ActionChip, 'For all three'), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatView)),
      );
      Chat open() => container
          .read(chatsProvider)
          .value!
          .firstWhere((c) => c.id == mergedChat);
      final before = open();
      final out = before.sources.firstWhere(
        (s) => s.roomId == '!anna_wa_room:example.org',
      );
      expect(before.lastMessage!.roomId, isNot(out.roomId));
      // Said there alone, so the model must not read it any more.
      const gone = 'Let me check and get back to you.';
      expect(jsonEncode(chipRequests.first), contains(gone));

      repository.chats.add([
        before.copyWith(
          sources: [
            for (final s in before.sources)
              if (s != out) s,
          ],
        ),
      ]);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(open().roomIds, isNot(contains(out.roomId)));
      expect(find.widgetWithText(ActionChip, 'For all three'), findsNothing);

      late.complete();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ActionChip, 'For these two'), findsOneWidget);
      expect(chipRequests, hasLength(2));
      expect(jsonEncode(chipRequests.last), isNot(contains(gone)));
    });
  });

  group('prompt and stream', () {
    test('the button follows a set-up model until the user decides', () {
      final db = WeftDatabase.openAt(':memory:');
      addTearDown(db.dispose);
      final settings = SettingsStore(db);
      expect(aiComposerButtonWanted(settings), isFalse);

      settings
        ..setString(WeftSettings.llmBaseUrl, 'http://llm.test/v1')
        ..setString(WeftSettings.llmModel, 'small');
      expect(aiComposerButtonWanted(settings), isTrue);

      settings.setBool(WeftSettings.aiComposerButton, value: false);
      expect(aiComposerButtonWanted(settings), isFalse);

      settings
        ..remove(WeftSettings.llmBaseUrl)
        ..setBool(WeftSettings.aiComposerButton, value: true);
      expect(aiComposerButtonWanted(settings), isTrue);
    });

    test('a rewrite carries the draft and what to do with it', () {
      final messages = replyDraftRequest(
        mode: ReplyDraftMode.shorter,
        transcript: const ['Anna: Kommst du?'],
        language: 'de',
        typed: 'Ja, ich komme sehr gerne heute Abend vorbei!',
      );
      final system = messages.messages.first['content']!;
      expect(system, contains('Ja, ich komme sehr gerne'));
      expect(system, contains('shorter'));
      expect(system, contains('Keep the language of the draft'));
      expect(messages.messages.last['role'], 'user');
      expect(messages.messages.last['content'], startsWith('Kommst du?'));
    });

    test('reasoning is never shown while a draft streams', () {
      expect(partialReplyDraft('<think>let me see'), isNull);
      expect(partialReplyDraft('<thi'), isNull);
      expect(partialReplyDraft('<think>x</think> Hello'), 'Hello');
      expect(partialReplyDraft('Hello'), 'Hello');
    });

    test('a job crosses to the phone and back whole', () {
      const job = ReplyDraftJob(
        chatId: 'c',
        mode: ReplyDraftMode.formal,
        transcript: ['Anna: hi'],
        language: 'de',
        typed: 'hey',
        recipient: 'Anna',
      );
      final back = ReplyDraftJob.fromJson(job.toJson())!;
      expect(back.chatId, 'c');
      expect(back.mode, ReplyDraftMode.formal);
      expect(back.transcript, ['Anna: hi']);
      expect(back.typed, 'hey');
      expect(back.recipient, 'Anna');
      expect(back.groupName, isNull);
    });

    test('streamCompletion reads server-sent events', () async {
      final seen = <String>[];
      final client = MockClient.streaming((request, body) async {
        await body.drain<void>();
        return http.StreamedResponse(
          Stream.fromIterable([
            utf8.encode(
              'data: {"choices":[{"delta":{"content":"Hel"}}]}\n\n'
              'data: {"choices":[{"delta":{"content":"lo"},'
              '"finish_reason":"stop"}]}\n\n',
            ),
            utf8.encode('data: [DONE]\n\n'),
          ]),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });
      final answer = await streamCompletion(
        client,
        Uri.parse('http://llm.test/v1/chat/completions'),
        headers: const {},
        body: const {'model': 'm'},
        maxTokens: 10,
        timeout: const Duration(seconds: 5),
        onContent: seen.add,
      );
      expect(answer.content, 'Hello');
      expect(answer.finishReason, 'stop');
      expect(seen, ['Hel', 'Hello']);
    });
  });
}

/// The demo, with chats a test can change.
class _ChangingRepository extends RecordingChatRepository {
  _ChangingRepository(super.inner);

  // Lives as long as the test.
  // ignore: close_sinks
  final chats = StreamController<List<Chat>>.broadcast();

  @override
  Stream<List<Chat>> watchChats() async* {
    yield await super.watchChats().first;
    yield* chats.stream;
  }
}
