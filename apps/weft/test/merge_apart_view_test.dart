import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/draft_providers.dart';
import 'package:weft/app/merge_actions.dart';
import 'package:weft/app/names_alike.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/name_merges.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/chat_composer.dart';
import 'package:weft/features/chat/voice_recording_bar.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/waiting_separation_note.dart';
import 'package:weft/features/merge/merge_sheet.dart';
import 'package:weft/services/audio/voice_recorder.dart';
import 'package:weft/services/contacts/separated_chats.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;

import 'support/golden_harness.dart';

/// Who a text belongs to when an open chat is merged, and when that is taken
/// back or the chats are separated. Everybody in here is invented.
void main() {
  NetworkHandle person(String id, ChatNetwork network, String name) =>
      NetworkHandle(
        id: id,
        network: network,
        remoteId: id,
        matrixUserId: '@$id:example.org',
        roomId: '!$id:example.org',
        displayName: name,
      );
  String room(String id) => '!$id:example.org';
  final wa = person('mara_wa', ChatNetwork.whatsapp, 'Mara Lindt');
  final sg = person('mara_sg', ChatNetwork.signal, 'Mara L.');
  final tg = person('ben_tg', ChatNetwork.telegram, 'Ben Muster');

  late WeftStores stores;
  late _Sent repository;
  setUp(() {
    stores = WeftStores.inMemory();
    repository = _Sent([wa, sg, tg]);
  });
  tearDown(() => stores.dispose());

  ProviderContainer containerOf(WidgetTester t) =>
      ProviderScope.containerOf(t.element(find.byType(Scaffold).first));
  Finder field() => find
      .descendant(of: find.byType(ChatView), matching: find.byType(TextField))
      .last;
  String composer(WidgetTester t) =>
      t.widget<TextField>(field()).controller!.text;
  Future<Chat> chatWith(String id) async =>
      (await repository.watchChats().first).firstWhere(
        (c) => c.roomIds.contains(room(id)),
      );
  String? draft(String id) =>
      stores.settings.getString('${DraftsNotifier.prefix}${room(id)}');

  Future<MergeSide> side(String id) async =>
      mergeSideOf(repository, await chatWith(id))!;

  Future<MergeActions> open(WidgetTester t, String id) async {
    await pumpWeft(
      t,
      ChatView(chatId: room(id)),
      size: const Size(360, 780),
      repository: repository,
      stores: stores,
    );
    return containerOf(t).read(mergeActionsProvider);
  }

  Future<MergeUndo> merge(WidgetTester t, MergeActions actions) async {
    final undo = await t.runAsync(
      () async => actions.merge(await side('ben_tg'), await side('mara_wa')),
    );
    await t.pumpAndSettle();
    return undo!;
  }

  Future<MergeUndo> separate(WidgetTester t, MergeActions actions) async {
    final undo = await t.runAsync(() => actions.separate(tg));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 2));
    return undo!;
  }

  Future<void> undo(WidgetTester t, MergeUndo undo) async {
    await t.runAsync(undo);
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 2));
  }

  Future<void> type(WidgetTester t, String text) async {
    await t.enterText(field(), text);
    await t.pump(const Duration(seconds: 2));
  }

  Future<void> tapSend(WidgetTester t) async {
    await t.tap(find.byTooltip('Send').last);
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
  }

  Future<void> leave(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  }

  WeftMessage message(
    String id,
    ChatNetwork network, {
    bool isOwn = false,
    String body = 'How are you?',
  }) => WeftMessage(
    eventId: '\$$id',
    roomId: room(id),
    network: network,
    senderId: isOwn ? '@me:example.org' : '@$id:example.org',
    senderName: isOwn ? 'You' : id,
    timestamp: DateTime(2026, 12, 1),
    kind: MessageKind.text,
    isOwn: isOwn,
    body: body,
  );

  /// What a long press on a message leads to.
  ChatComposerPort port(WidgetTester t) =>
      ChatComposerPort(t.state(find.byType(ChatView)));

  testWidgets('after Undo each chat has its own text, and sends its own', (
    t,
  ) async {
    await repository.mergeHandles('mara_wa', 'mara_sg');
    final merged = (await chatWith('mara_wa')).id;
    final key = '${DraftsNotifier.prefix}$merged';
    stores.settings.setString(key, 'for Mara only');
    final actions = await open(t, 'ben_tg');
    await type(t, 'for Ben only');
    await undo(t, await merge(t, actions));
    expect(composer(t), 'for Ben only');
    expect(draft('ben_tg'), 'for Ben only');
    expect(stores.settings.getString(key), 'for Mara only');
    await tapSend(t);
    expect(repository.sent, [(room('ben_tg'), 'for Ben only')]);
    await leave(t);
    expect(draft('ben_tg'), isNull);
    expect(stores.settings.getString(key), 'for Mara only');
  });

  testWidgets('what was typed after merging is not lost by Undo', (t) async {
    stores.settings.setString(
      '${DraftsNotifier.prefix}${room('mara_wa')}',
      'for Mara only',
    );
    final actions = await open(t, 'ben_tg');
    await type(t, 'for Ben');
    final back = await merge(t, actions);
    expect(composer(t), 'for Mara only\nfor Ben');
    // Without the pause after which it is stored.
    await t.enterText(field(), 'for Mara only\nfor Ben, typed on\nfor both');
    await undo(t, back);
    expect(composer(t), 'for Ben, typed on\nfor both');
    expect(draft('mara_wa'), 'for Mara only');
    await leave(t);
  });

  testWidgets('separated, the text stays with the contact', (t) async {
    final actions = await open(t, 'ben_tg');
    await merge(t, actions);
    await t.enterText(field(), 'written to the merged chat');
    await separate(t, actions);
    expect(composer(t), isEmpty);
    expect(draft('ben_tg'), isNull);
    expect(draft('mara_wa'), 'written to the merged chat');
    await type(t, 'typed after separating');
    expect(draft('ben_tg'), 'typed after separating');
    expect(draft('mara_wa'), 'written to the merged chat');
    await tapSend(t);
    expect(repository.sent, [(room('ben_tg'), 'typed after separating')]);
    await leave(t);
  });

  testWidgets('separated, each takes along what it had typed before', (
    t,
  ) async {
    stores.settings.setString(
      '${DraftsNotifier.prefix}${room('mara_wa')}',
      'for Mara only',
    );
    final actions = await open(t, 'ben_tg');
    await type(t, 'for Ben only');
    await merge(t, actions);
    final back = await separate(t, actions);
    expect(composer(t), 'for Ben only');
    expect(draft('mara_wa'), 'for Mara only');
    await t.enterText(field(), 'for Ben only\nand more');
    await undo(t, back);
    expect(composer(t), 'for Mara only\nfor Ben only\nand more');
    await leave(t);
  });

  testWidgets('with three chats, the one separated shows its own text', (
    t,
  ) async {
    await repository.mergeHandles('mara_wa', 'mara_sg');
    final merged = (await chatWith('mara_wa')).id;
    final actions = await open(t, 'ben_tg');
    await merge(t, actions);
    await type(t, 'written to the merged chat');
    await separate(t, actions);
    expect(composer(t), isEmpty);
    expect(
      stores.settings.getString('${DraftsNotifier.prefix}$merged'),
      'written to the merged chat',
    );
    await leave(t);
  });

  testWidgets('an answer stays with whom it answers', (t) async {
    final actions = await open(t, 'mara_wa');
    await merge(t, actions);
    port(t).reply(message('ben_tg', ChatNetwork.telegram));
    await t.pump();
    await type(t, 'yes, Ben');
    await separate(t, actions);
    expect(composer(t), isEmpty);
    expect(port(t).composing, isNull);
    expect(draft('ben_tg'), 'yes, Ben');
    expect(draft('mara_wa'), isNull);
    await leave(t);
  });

  testWidgets('an answer to the one on screen goes on', (t) async {
    final actions = await open(t, 'ben_tg');
    await merge(t, actions);
    port(t).reply(message('ben_tg', ChatNetwork.telegram));
    await t.pump();
    await type(t, 'yes, Ben');
    await separate(t, actions);
    expect(composer(t), 'yes, Ben');
    expect(port(t).composing, isNotNull);
    expect(draft('mara_wa'), isNull);
    await tapSend(t);
    expect(repository.sent, [(room('ben_tg'), 'yes, Ben')]);
    await leave(t);
  });

  testWidgets('an answer to somebody who is not in the chat does not go', (
    t,
  ) async {
    await open(t, 'ben_tg');
    port(t).reply(message('mara_wa', ChatNetwork.whatsapp));
    await t.pump();
    await type(t, 'yes, Mara');
    await t.tap(find.byTooltip('Send').last);
    await t.pump(const Duration(milliseconds: 600));
    expect(repository.sent, isEmpty);
    expect(composer(t), 'yes, Mara');
    expect(find.textContaining('just been separated or merged'), findsOne);
    await leave(t);
  });

  group('nobody has said who left:', () {
    const merged = 'merged:old';
    const text = 'typed for Mara';
    setUp(() {
      repository = _Apart([wa, sg, tg]);
      stores.settings.setString('${DraftsNotifier.prefix}$merged', text);
      SeparatedChats(stores.settings).waiting = {
        merged: [room('mara_wa'), room('ben_tg')],
      };
    });

    testWidgets('the text is not shown in somebody’s chat', (t) async {
      // Somebody the old id leads to all the same.
      repository = _Guesses([wa, sg, tg], room('ben_tg'));
      await pumpWeft(
        t,
        const ChatView(chatId: merged),
        size: const Size(360, 780),
        repository: repository,
        stores: stores,
      );
      await t.pumpAndSettle();
      expect(composer(t), isEmpty);
      expect(
        stores.settings.getString('${DraftsNotifier.prefix}$merged'),
        text,
      );
      await leave(t);
    });

    testWidgets('the inbox shows it and asks whom it is for', (t) async {
      await pumpWeft(
        t,
        const InboxShell(),
        repository: repository,
        stores: stores,
      );
      await t.pumpAndSettle();
      expect(find.text('Who is your unsent text for?'), findsOneWidget);
      expect(find.text(text), findsOneWidget);
      await t.tap(find.byKey(WaitingSeparationNote.chooseKey));
      await t.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      // Told apart by more than the name.
      for (final address in ['@mara_wa:example.org', '@ben_tg:example.org']) {
        expect(
          find.descendant(of: dialog, matching: find.textContaining(address)),
          findsOneWidget,
        );
      }
      await t.tap(
        find.descendant(of: dialog, matching: find.text('Ben Muster')),
      );
      await t.pumpAndSettle();
      expect((repository as _Apart).said, ['$merged ${room('ben_tg')}']);
      await leave(t);
    });

    testWidgets('it can be for nobody, and put off', (t) async {
      const labels = {
        'chats': {
          merged: ['Family'],
        },
      };
      stores.settings.setJson(WeftSettings.chatLabels, labels);
      await pumpWeft(
        t,
        const InboxShell(),
        repository: repository,
        stores: stores,
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(WaitingSeparationNote.chooseKey));
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(find.text(text), findsOneWidget);
      await t.tap(find.byKey(WaitingSeparationNote.chooseKey));
      await t.pumpAndSettle();
      await t.tap(find.text('Nobody, delete it'));
      await t.pumpAndSettle();
      expect(find.text(text), findsNothing);
      // Nobody was asked about the label, which is the next question.
      expect(stores.settings.getJson(WeftSettings.chatLabels), labels);
      expect(find.text('Who keeps the labels and the sound?'), findsOneWidget);
      expect(
        stores.settings.getString('${DraftsNotifier.prefix}$merged'),
        isNull,
      );
      expect((repository as _Apart).said, isEmpty);
      await leave(t);
    });

    testWidgets('the open chat says so and asks as well', (t) async {
      await pumpWeft(
        t,
        const ChatView(chatId: merged),
        size: const Size(360, 780),
        repository: repository,
        stores: stores,
      );
      await t.pump(const Duration(seconds: 9));
      await t.pumpAndSettle();
      expect(find.text('Who is your unsent text for?'), findsOneWidget);
      await t.tap(find.text('Choose'));
      await t.pumpAndSettle();
      await t.tap(find.text('Mara Lindt'));
      await t.pumpAndSettle();
      expect((repository as _Apart).said, ['$merged ${room('mara_wa')}']);
      await leave(t);
    });
  });

  testWidgets('an edit ends with the chat its message is in', (t) async {
    final actions = await open(t, 'ben_tg');
    await type(t, 'for Ben only');
    await merge(t, actions);
    port(t).edit(message('mara_wa', ChatNetwork.whatsapp, isOwn: true));
    await t.pump();
    await type(t, 'How are you today?');
    await separate(t, actions);
    expect(port(t).composing, isNull);
    expect(composer(t), 'for Ben only');
    expect(draft('mara_wa'), 'How are you today?');
    await tapSend(t);
    expect(repository.edited, isEmpty);
    expect(repository.sent, [(room('ben_tg'), 'for Ben only')]);
    await leave(t);
  });

  for (final yes in [true, false]) {
    testWidgets('a voice message begun before asks who gets it: $yes', (
      t,
    ) async {
      final actions = await open(t, 'ben_tg');
      await merge(t, actions);
      t.widget<ChatComposer>(find.byType(ChatComposer)).onRecordVoice!();
      await t.pump();
      final bar = t.widget<VoiceRecordingBar>(find.byType(VoiceRecordingBar));
      // There is no microphone here, and its animation would never settle.
      bar.onCancel();
      final send = bar.onSend;
      await separate(t, actions);
      send(
        VoiceRecording(
          source: AttachmentSource(
            filename: 'voice.ogg',
            sizeBytes: 4,
            header: Uint8List.fromList('OggS'.codeUnits),
          ),
          durationMs: 1000,
        ),
      );
      await t.pumpAndSettle();
      expect(repository.files, isEmpty);
      expect(find.text('Send to Ben Muster?'), findsOneWidget);
      await t.tap(find.text(yes ? 'Send' : 'Cancel').last);
      await t.pumpAndSettle();
      expect(repository.files, yes ? [room('ben_tg')] : isEmpty);
      await leave(t);
    });
  }

  testWidgets('a voice message of a chat that was merged just goes', (t) async {
    final actions = await open(t, 'ben_tg');
    t.widget<ChatComposer>(find.byType(ChatComposer)).onRecordVoice!();
    await t.pump();
    final bar = t.widget<VoiceRecordingBar>(find.byType(VoiceRecordingBar));
    // There is no microphone here, and its animation would never settle.
    bar.onCancel();
    final send = bar.onSend;
    await merge(t, actions);
    send(
      VoiceRecording(
        source: AttachmentSource(
          filename: 'voice.ogg',
          sizeBytes: 4,
          header: Uint8List.fromList('OggS'.codeUnits),
        ),
        durationMs: 1000,
      ),
    );
    await t.pumpAndSettle();
    expect(repository.files, [room('ben_tg')]);
    await leave(t);
  });

  for (final name in ['陈美', 'آنا بيتر', 'अन्ना शर्मा', 'Анна Петрова']) {
    testWidgets('the picker tells two called $name apart', (t) async {
      final two = _Sent([
        person('one_wa', ChatNetwork.whatsapp, name),
        person('two_tg', ChatNetwork.telegram, name),
        person('other_sg', ChatNetwork.signal, 'Mara Lindt'),
      ]);
      final chat = (await two.watchChats().first).first;
      await pumpWeft(
        t,
        Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                openMergeSheet(context, anchor: mergeSideOf(two, chat)),
            child: const Text('open'),
          ),
        ),
        size: const Size(360, 780),
        repository: two,
        stores: stores,
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.textContaining('two_tg'), findsOneWidget);
      expect(find.textContaining('other_sg'), findsNothing);
      await leave(t);
    });
  }

  test('letters that only look alike make the same name', () {
    expect(sharedNames(['Anna Cope', 'Аnnа Соре', 'Ben']), {'anna cope'});
    expect(sharedNames(['Anna\u200b', ' anna ', 'Anne']), {'anna'});
  });

  for (final maraDraft in ['for Mara only', null]) {
    testWidgets('Undo by the buttons alone, Mara has $maraDraft', (t) async {
      await repository.mergeHandles('mara_wa', 'mara_sg');
      final mara = await chatWith('mara_wa');
      if (maraDraft != null) {
        stores.settings.setString(
          '${DraftsNotifier.prefix}${mara.id}',
          maraDraft,
        );
      }
      await pumpWeft(
        t,
        ChatView(chatId: room('ben_tg')),
        size: const Size(360, 780),
        repository: repository,
        stores: stores,
      );
      await t.enterText(field(), 'for Ben only');
      final button = find.byTooltip('Merge with another chat');
      if (button.evaluate().isEmpty) {
        await t.tap(find.byTooltip('More'));
        await t.pumpAndSettle();
        await t.tap(find.text('Merge with another chat'));
      } else {
        await t.tap(button);
      }
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(ListTile, mara.title));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('merge-confirm')));
      await t.pumpAndSettle();
      await t.tap(find.text('Undo'));
      await t.pumpAndSettle();
      final shown = composer(t);
      await t.enterText(field(), '${shown}typed on');
      await t.pump(const Duration(seconds: 2));
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
      expect(shown, 'for Ben only');
      expect(draft('ben_tg'), 'for Ben onlytyped on');
      expect(
        stores.settings.getString('${DraftsNotifier.prefix}${mara.id}'),
        maraDraft,
      );
    });
  }
}

/// The ways into the composer a bubble's menu has.
class ChatComposerPort {
  ChatComposerPort(State<StatefulWidget> state) : _state = state;
  final dynamic _state;

  void reply(WeftMessage message) =>
      // ignore: avoid_dynamic_calls
      _state.enterComposerContext(ComposerContext.reply(message));
  // ignore: avoid_dynamic_calls
  void edit(WeftMessage message) => _state.editMessage(message);
  // ignore: avoid_dynamic_calls
  ComposerContext? get composing => _state.composerContext as ComposerContext?;
}

/// Can be told who a contact is that came apart.
class _Apart extends _Sent implements SeparationAnswerer {
  _Apart(super.people);

  final List<String> said = [];

  @override
  void sayWhoStays(String mergedId, Set<String> rooms) =>
      said.add('$mergedId ${rooms.join(' ')}');
}

/// Takes the id of every merged chat that is gone for one person's.
class _Guesses extends _Sent {
  _Guesses(super.people, this._guess);

  final String _guess;

  @override
  Chat? chatForRoom(String roomId) =>
      super.chatForRoom(roomId.startsWith('merged:') ? _guess : roomId);
}

/// Notes the room everything leaves for.
class _Sent extends DemoChatRepository {
  _Sent(super.people) : super.of();

  final List<(String, String)> sent = [];
  final List<String> edited = [];
  final List<String> files = [];

  Future<String> _room(String chatId, ChatNetwork? via) async {
    final chat = (await watchChats().first).firstWhere((c) => c.id == chatId);
    return sendSourceFor(chat, via: via).roomId;
  }

  @override
  Future<void> send(String chatId, String body, {ChatNetwork? via}) async =>
      sent.add((await _room(chatId, via), body));

  @override
  Future<void> sendReply(
    String chatId,
    String body, {
    required String replyToEventId,
    ChatNetwork? via,
  }) async => sent.add((await _room(chatId, via), body));

  @override
  Future<void> editMessage(String chatId, String eventId, String body) async =>
      edited.add(body);

  @override
  Future<void> sendAttachment(
    String chatId,
    AttachmentSource source, {
    ChatNetwork? via,
    bool isVoiceNote = false,
    int? durationMs,
    String? caption,
  }) async => files.add(await _room(chatId, via));
}
