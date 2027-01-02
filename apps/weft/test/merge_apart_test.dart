import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/before_merge.dart';
import 'package:weft/app/broadcast_lists.dart';
import 'package:weft/app/chat_state_carrier.dart';
import 'package:weft/app/draft_providers.dart';
import 'package:weft/app/merge_actions.dart';
import 'package:weft/app/message_scheduler.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/taken_out.dart';
import 'package:weft/app/waiting_separations.dart';
import 'package:weft/data/chat_nicknames.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/services/contacts/separated_chats.dart';
import 'package:weft/services/notifications/notification_actions.dart';
import 'package:weft/services/notifications/notification_service.dart';
import 'package:weft/services/notifications/notification_channels.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft/services/occasions/occasions.dart';
import 'package:weft/services/schedule/scheduled_actions.dart';
import 'package:weft/services/sync/store_sync_local.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

import 'support/bridged_group.dart';

/// Chats that come apart, with the app's own wiring (`chatRepositoryProvider`):
/// what goes with whom, here and on another device. Everybody is invented.
class _Session extends WeftMatrixSession {
  _Session(this._c);
  final sdk.Client _c;
  @override
  sdk.Client get client => _c;
  @override
  bool get isInitialized => true;
}

class _Current extends SettingsCurrent {
  _Current(this.v);
  final bool v;
  @override
  bool build() => v;
}

late BridgedGroup lastAccount;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const name = 'Mia Sample';
  const kept = ChatState(
    draft: 'see you at',
    labels: {'Family'},
    notifications: ChatNotificationOverride(
      bypassQuietHours: true,
      sound: 'harp',
    ),
    calendarPin: 'family',
  );

  Future<(WeftStores, ProviderContainer, MatrixChatRepository)> device({
    bool current = true,
    (WeftStores, BridgedGroup)? again,
    MergeDecisionSource? source = MergeDecisionSource.auto,
    List<(String, ChatNetwork, String)> people = const [
      (maraSignal, ChatNetwork.signal, maraSignalRoom),
      (maraWhatsApp, ChatNetwork.whatsapp, maraWhatsAppRoom),
    ],
  }) async {
    final account = lastAccount = again?.$2 ?? await BridgedGroup.open();
    final stores = again?.$1 ?? WeftStores.inMemory();
    for (final (id, network, room) in again == null ? people : people.take(0)) {
      final chat = account.bridged(room, id, name);
      await account.say(chat, '\$own$room', me, 'Hello');
      stores.identity.upsertHandle(
        NetworkHandle(
          id: id,
          network: network,
          remoteId: id,
          matrixUserId: id,
          roomId: room,
          displayName: name,
          unifiedContactId: source == null ? 'contact_$id' : 'contact_mia',
        ),
      );
    }
    for (final (id, _, _) in people.skip(
      source == null || again != null ? 9 : 1,
    )) {
      stores.identity.saveDecision((
        pair: pairKey(people.first.$1, id),
        verdict: MergeVerdict.merged.name,
        source: source!.name,
        decidedAt: DateTime.utc(2026, 12),
      ));
    }
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        sessionBootstrapProvider.overrideWith(
          (ref) async => WeftSessionState.ready,
        ),
        matrixSessionProvider.overrideWithValue(_Session(account.client)),
        smsRepositoryProvider.overrideWithValue(null),
        settingsCurrentProvider.overrideWith(() => _Current(current)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (again == null) stores.dispose();
    });
    await container.read(sessionBootstrapProvider.future);
    final repository =
        container.read(chatRepositoryProvider) as MatrixChatRepository;
    container.listen(chatsProvider, (_, _) {});
    container.read(chatStateCarrierProvider);
    container.read(draftsProvider);
    for (var i = 0; i < 4; i++) {
      await BridgedGroup.settle();
      repository.debugRebuild();
    }
    await BridgedGroup.settle();
    return (stores, container, repository);
  }

  ChatState of(ProviderContainer c, String id) =>
      c.read(chatStateCarrierProvider).read(id);

  StoreSyncLocal localOf(
    WeftStores stores,
    ProviderContainer c,
    MatrixChatRepository r,
  ) => StoreSyncLocal(
    stores,
    onSettingsChanged: () => c.read(settingsRevisionProvider.notifier).bump(),
    onMergesChanged: r.reloadSyncedPreferences,
    onDraftsChanged: () => c.read(draftsProvider.notifier).reload(),
  );

  final pair = pairKey(maraSignal, maraWhatsApp);

  /// What the other device sends: its verdict on the two, and [more].
  Future<void> hears(
    (WeftStores, ProviderContainer, MatrixChatRepository) device,
    String verdict, {
    Map<String, String?> more = const {},
  }) async {
    final (stores, c, r) = device;
    await localOf(
      stores,
      c,
      r,
    ).apply({...more, '${SyncKeys.merge}$pair': verdict});
    await BridgedGroup.settle();
  }

  const saidKey = '${SyncKeys.setting}${WeftSettings.separatedPrefix}';
  Map<String, String?> leftRow(String? who) => {'$saidKey$pair': who};

  /// The app is closed and opened again.
  Future<(WeftStores, ProviderContainer, MatrixChatRepository)> restart(
    (WeftStores, ProviderContainer, MatrixChatRepository) before,
  ) async {
    final account = lastAccount;
    before.$2.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    return device(again: (before.$1, account));
  }

  void plan(ProviderContainer c, Chat chat, {Duration? ahead}) => c
      .read(messageSchedulerProvider.notifier)
      .schedule(
        ScheduledMessage.to(
          OutgoingPerson.of(chat, network: ChatNetwork.whatsapp)!,
          id: 'one',
          body: 'x',
          dueAt: DateTime.now().add(ahead ?? const Duration(seconds: -1)),
        ),
      );
  Future<void> tick(ProviderContainer c) => c
      .read(messageSchedulerProvider.notifier)
      .tick()
      .timeout(const Duration(seconds: 3), onTimeout: () {});
  ScheduledMessage planned(ProviderContainer c) =>
      c.read(messageSchedulerProvider).single;

  void leaves(String room) =>
      lastAccount.client.rooms.removeWhere((other) => other.id == room);

  /// The stranger comes first, so they keep the id of the contact.
  const strangerFirst = [
    (maraWhatsApp, ChatNetwork.whatsapp, maraWhatsAppRoom),
    (maraSignal, ChatNetwork.signal, maraSignalRoom),
  ];

  group('came apart without a word about who left:', () {
    test('a scheduled message is held until the user picks somebody', () async {
      final d = await device();
      final (_, c, r) = d;
      plan(c, r.chatForRoom(maraSignalRoom)!);
      await hears(d, 'rejected|user');
      lastAccount.sentTo.clear();
      await tick(c);
      expect(lastAccount.sentTo, isEmpty);
      expect(planned(c).separated, isTrue);

      final (_, again, r2) = await restart(d);
      final scheduler = again.read(messageSchedulerProvider.notifier);
      await scheduler.sendAgain('one');
      await tick(again);
      expect(lastAccount.sentTo, isEmpty);
      expect(
        scheduler.choicesFor('one', maraWhatsAppRoom).map((chat) => chat.id),
        unorderedEquals([maraSignalRoom, maraWhatsAppRoom]),
      );
      unawaited(
        scheduler.sendTo(
          'one',
          maraWhatsAppRoom,
          r2.chatForRoom(maraSignalRoom)!,
        ),
      );
      // Until it is out, however busy the machine: sending takes its time.
      for (var i = 0; i < 100 && lastAccount.sentTo.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(lastAccount.sentTo, [maraSignalRoom]);
    });

    test('one the user chose since is not held a second time', () async {
      final d = await device();
      final (_, c, r) = d;
      plan(c, r.chatForRoom(maraSignalRoom)!, ahead: const Duration(hours: 1));
      await hears(d, 'rejected|user');
      await tick(c);
      await c
          .read(messageSchedulerProvider.notifier)
          .sendTo('one', maraWhatsAppRoom, r.chatForRoom(maraWhatsAppRoom)!);
      expect(planned(c).separated, isFalse);
      await hears(d, 'rejected|user', more: leftRow(maraWhatsApp));
      await tick(c);
      expect(planned(c).separated, isFalse);
    });

    test('what is the contact’s goes again once that is said', () async {
      for (final (who, held) in [(maraSignal, false), (maraWhatsApp, true)]) {
        final d = await device();
        final (_, c, r) = d;
        plan(
          c,
          r.chatForRoom(maraSignalRoom)!,
          ahead: const Duration(hours: 1),
        );
        await hears(d, 'rejected|user');
        await tick(c);
        expect(planned(c).separated, isTrue);
        await hears(d, 'rejected|user', more: leftRow(who));
        await tick(c);
        expect(planned(c).separated, held);
      }
    });

    test('held also where this version hears of it only later', () async {
      final d = await device();
      final (stores, c, r) = d;
      final chat = r.chatForRoom(maraSignalRoom)!;
      await hears(d, 'rejected|user');
      plan(c, chat);
      expect(planned(c).separated, isFalse);
      // As an older Sennit would have left it.
      stores.settings
        ..remove(WeftSettings.separatedFormer)
        ..remove(WeftSettings.separatedOpen)
        ..remove(WeftSettings.separatedHeld);
      final (_, again, _) = await restart(d);
      lastAccount.sentTo.clear();
      await tick(again);
      expect(lastAccount.sentTo, isEmpty);
      expect(planned(again).separated, isTrue);
    });

    test('nobody is greeted by itself', () async {
      final d = await device();
      final (stores, c, r) = d;
      const settings = OccasionSettings(enabled: true, autoSend: true);
      final targets = Provider(
        (ref) => occasionTargets(
          ref,
          ref.watch(chatsProvider).value ?? const [],
          settings,
        ),
      );
      Iterable<bool> byItself() {
        c.invalidate(targets);
        return c.read(targets).map((target) => target.autoSend);
      }

      expect(byItself(), [true]);
      await hears(d, 'rejected|user');
      expect(byItself(), [false, false]);
      await hears(d, 'rejected|user', more: leftRow(maraWhatsApp));
      expect(byItself(), [true, true]);
      expect(r.chatForRoom(maraSignalRoom), isNotNull);
      expect(SeparatedChats(stores.settings).open, isEmpty);
    });

    test('an old link leads nowhere, also after a restart', () async {
      final d = await device(
        source: MergeDecisionSource.user,
        people: strangerFirst,
      );
      final (_, c, r) = d;
      final merged = r.chatForRoom(maraSignalRoom)!.id;
      c.read(chatStateCarrierProvider).write(merged, kept);
      await hears(d, 'rejected|user');
      expect(r.chatForRoom(merged), isNull);
      final again = await restart(d);
      expect(again.$3.chatForRoom(merged), isNull);
      expect(of(again.$2, merged), kept);
      expect(of(again.$2, maraWhatsAppRoom), const ChatState());
      // The word comes, and once more nobody asks the one with the id.
      await hears(again, 'rejected|user', more: leftRow(maraWhatsApp));
      expect(again.$3.chatForRoom(merged)?.id, maraSignalRoom);
      expect(of(again.$2, maraSignalRoom).draft, kept.draft);
      final last = await restart(again);
      expect(last.$3.chatForRoom(merged)?.id, maraSignalRoom);
    });

    test('nor does one from before the rooms were kept', () async {
      final d = await device(
        source: MergeDecisionSource.user,
        people: strangerFirst,
      );
      final merged = d.$3.chatForRoom(maraSignalRoom)!.id;
      await hears(d, 'rejected|user');
      d.$1.settings.remove(WeftSettings.separatedFormer);
      final again = await restart(d);
      expect(again.$3.chatForRoom(merged), isNull);
    });

    for (final who in [maraSignal, maraWhatsApp]) {
      test('the user says it is $who', () async {
        final d = await device(
          source: MergeDecisionSource.user,
          people: strangerFirst,
        );
        final (stores, c, r) = d;
        final merged = r.chatForRoom(maraSignalRoom)!.id;
        c.read(chatStateCarrierProvider).write(merged, kept);
        for (final room in [maraSignalRoom, maraWhatsAppRoom]) {
          c.read(chatStateCarrierProvider).write(room, kept.withDraft(null));
        }
        await hears(d, 'rejected|user');
        final (_, c2, r2) = await restart(d);
        c2.listen(waitingSeparationsProvider, (_, _) {});
        final waiting = c2.read(waitingSeparationsProvider).single;
        expect(waiting.text, kept.draft);
        expect(waiting.chats, hasLength(2));

        final (stays, left) = who == maraSignal
            ? (maraSignalRoom, maraWhatsAppRoom)
            : (maraWhatsAppRoom, maraSignalRoom);
        r2.sayWhoStays(merged, {stays});
        await BridgedGroup.settle();
        expect(c2.read(waitingSeparationsProvider), isEmpty);
        expect(of(c2, stays), kept);
        expect(of(c2, left), const ChatState());
        expect(r2.chatForRoom(merged)?.id, stays);
        // The other devices hear it as well.
        expect(SeparatedChats(stores.settings).leftBy(pair), {
          if (who == maraSignal) maraWhatsApp else maraSignal,
        });
      });
    }

    test('the text is for nobody, labels and sound stay', () async {
      final d = await device(source: MergeDecisionSource.user);
      final (_, c, r) = d;
      final merged = r.chatForRoom(maraSignalRoom)!.id;
      final carrier = c.read(chatStateCarrierProvider)..write(merged, kept);
      final rest = kept.withDraft(null);
      for (final room in [maraSignalRoom, maraWhatsAppRoom]) {
        carrier.write(room, rest);
      }
      await hears(d, 'rejected|user');
      carrier.dropWaitingText(merged);
      await BridgedGroup.settle();
      for (final id in [merged, maraSignalRoom, maraWhatsAppRoom]) {
        expect(of(c, id), rest);
      }
      expect(c.read(waitingSeparationsProvider).single.text, isNull);
      // They still go to whoever it is, once that is said.
      r.sayWhoStays(merged, {maraSignalRoom});
      await BridgedGroup.settle();
      expect(of(c, maraSignalRoom), rest);
      expect(of(c, maraWhatsAppRoom), const ChatState());
    });

    test('labels and sound are for nobody, and then nothing waits', () async {
      final d = await device(source: MergeDecisionSource.user);
      final (_, c, r) = d;
      final merged = r.chatForRoom(maraSignalRoom)!.id;
      final carrier = c.read(chatStateCarrierProvider)..write(merged, kept);
      for (final room in [maraSignalRoom, maraWhatsAppRoom]) {
        carrier.write(room, kept.withDraft(null));
      }
      await hears(d, 'rejected|user');
      carrier.dropWaiting(merged);
      await BridgedGroup.settle();
      for (final id in [merged, maraSignalRoom, maraWhatsAppRoom]) {
        expect(of(c, id), const ChatState());
      }
      expect(c.read(waitingSeparationsProvider), isEmpty);
      final (_, c2, r2) = await restart(d);
      expect(c2.read(waitingSeparationsProvider), isEmpty);
      expect(r2.chatForRoom(merged), isNull);
    });

    test('the contact’s chat goes away meanwhile', () async {
      final d = await device(source: MergeDecisionSource.user);
      final (_, c, r) = d;
      final merged = r.chatForRoom(maraSignalRoom)!.id;
      c.read(chatStateCarrierProvider).write(merged, kept);
      await hears(d, 'rejected|user');
      leaves(maraSignalRoom);
      r.debugRebuild();
      await BridgedGroup.settle();
      expect(r.chatForRoom(merged), isNull);
      expect(of(c, maraWhatsAppRoom), const ChatState());
      expect(of(c, merged), kept);
      expect(c.read(waitingSeparationsProvider).single.chats, hasLength(1));
    });
  });

  test('with two chats left, a held message can go to the contact', () async {
    final (_, c, r) = await device(
      source: MergeDecisionSource.user,
      people: const [
        (maraSignal, ChatNetwork.signal, maraSignalRoom),
        (maraWhatsApp, ChatNetwork.whatsapp, maraWhatsAppRoom),
        (
          '@telegram_424242:example.org',
          ChatNetwork.telegram,
          '!dm-telegram:example.org',
        ),
      ],
    );
    final merged = r.chatForRoom(maraSignalRoom)!;
    expect(merged.roomIds, hasLength(3));
    plan(c, merged, ahead: const Duration(hours: 1));
    await c
        .read(mergeActionsProvider)
        .separate(r.identityGraph.handleFor(maraWhatsApp)!);
    await BridgedGroup.settle();
    await tick(c);
    expect(planned(c).separated, isTrue);
    expect(
      c
          .read(messageSchedulerProvider.notifier)
          .choicesFor('one', maraWhatsAppRoom)
          .map((chat) => chat.id),
      unorderedEquals([merged.id, maraWhatsAppRoom]),
    );
  });

  test('a chat that is open does not turn into the one taken out when the '
      'contact’s goes away', () async {
    final d = await device(source: MergeDecisionSource.user);
    final (_, c, r) = d;
    final merged = r.chatForRoom(maraSignalRoom)!.id;
    await c
        .read(mergeActionsProvider)
        .separate(r.identityGraph.handleFor(maraWhatsApp)!);
    await BridgedGroup.settle();
    expect(r.chatForRoom(merged)?.id, maraSignalRoom);
    leaves(maraSignalRoom);
    r.debugRebuild();
    await BridgedGroup.settle();
    expect(r.chatForRoom(merged), isNull);
    final (_, _, again) = await restart(d);
    expect(again.chatForRoom(merged), isNull);
  });

  test('a merged chat that loses one of its chats goes on', () async {
    final d = await device(source: MergeDecisionSource.user);
    final (_, c, r) = d;
    final merged = r.chatForRoom(maraSignalRoom)!.id;
    c.read(chatStateCarrierProvider).write(merged, kept);
    leaves(maraWhatsAppRoom);
    r.debugRebuild();
    await BridgedGroup.settle();
    expect(r.chatForRoom(merged)?.id, maraSignalRoom);
    expect(of(c, maraSignalRoom), kept);
  });

  test('what came with an older merge is nobody’s own', () async {
    final d = await device(source: null);
    final (stores, c, r) = d;
    // It writes what both have under both, in the round of its verdict.
    final other = await device(source: null);
    for (final room in [maraSignalRoom, maraWhatsAppRoom]) {
      other.$2.read(chatStateCarrierProvider).write(room, kept.withDraft(null));
    }
    await BridgedGroup.settle();
    await hears(
      d,
      'merged|user',
      more: {
        for (final e in localOf(other.$1, other.$2, other.$3).collect().entries)
          if (e.key.startsWith(SyncKeys.setting)) e.key: e.value,
      },
    );
    expect(r.chatForRoom(maraSignalRoom)!.roomIds, hasLength(2));
    expect(BeforeMerge.of(stores.settings, maraWhatsAppRoom), isNull);
    await c
        .read(mergeActionsProvider)
        .separate(r.identityGraph.handleFor(maraWhatsApp)!);
    await BridgedGroup.settle();
    expect(of(c, maraWhatsAppRoom), const ChatState());
    expect(of(c, maraSignalRoom).labels, kept.labels);
    expect(of(c, maraSignalRoom).notifications, kept.notifications);
  });

  test(
    'taken out here, merged again there, then the other one leaves',
    () async {
      final d = await device(source: MergeDecisionSource.user);
      final (stores, c, r) = d;
      await c
          .read(mergeActionsProvider)
          .separate(r.identityGraph.handleFor(maraWhatsApp)!);
      await BridgedGroup.settle();
      await hears(d, 'merged|user', more: leftRow(null));
      final merged = r.chatForRoom(maraSignalRoom)!.id;
      expect(r.chatForRoom(merged)!.roomIds, hasLength(2));
      c.read(chatStateCarrierProvider).write(merged, kept);
      // First without a word: who left once says nothing about now.
      await hears(d, 'rejected|user');
      expect(r.chatForRoom(merged), isNull);
      expect(of(c, merged), kept);
      expect(of(c, maraSignalRoom), const ChatState());
      await hears(d, 'rejected|user', more: leftRow(maraSignal));
      expect(of(c, maraWhatsAppRoom), kept);
      expect(of(c, maraSignalRoom), const ChatState());
      expect(of(c, merged), const ChatState());
      expect(SeparatedChats(stores.settings).waiting, isEmpty);
    },
  );

  test('a merge taken back there holds only what was for the merged chat '
      'here', () async {
    final a = await device(source: null);
    final b = await device(source: null);
    plan(
      b.$2,
      b.$3.chatForRoom(maraWhatsAppRoom)!,
      ahead: const Duration(hours: 1),
    );
    Map<String, String> rows() => {
      for (final e in localOf(a.$1, a.$2, a.$3).collect().entries)
        if (e.key.startsWith(SyncKeys.setting) ||
            e.key.startsWith(SyncKeys.merge))
          e.key: e.value,
    };
    MergeSide side(String room) => mergeSideOf(a.$3, a.$3.chatForRoom(room)!)!;
    final undo = await a.$2
        .read(mergeActionsProvider)
        .merge(side(maraSignalRoom), side(maraWhatsAppRoom));
    await BridgedGroup.settle();
    await localOf(b.$1, b.$2, b.$3).apply(rows());
    await BridgedGroup.settle();
    expect(b.$3.chatForRoom(maraWhatsAppRoom)!.roomIds, hasLength(2));
    await undo();
    await BridgedGroup.settle();
    await localOf(b.$1, b.$2, b.$3).apply(rows());
    await BridgedGroup.settle();
    expect(b.$3.chatForRoom(maraWhatsAppRoom)!.roomIds, hasLength(1));
    await tick(b.$2);
    expect(planned(b.$2).separated, isFalse);
  });

  test('this device takes one out, app wiring', () async {
    final (_, c, r) = await device();
    final merged = r.chatForRoom(maraSignalRoom)!.id;
    c.read(chatStateCarrierProvider).write(merged, kept);
    await BridgedGroup.settle();
    final merge = r.nameMerges.merges.single;
    r.separateNameMerge(
      merge,
      leaving: {merge.chats.firstWhere((h) => h.id == maraWhatsApp)},
    );
    await BridgedGroup.settle();
    expect(c.read(takenOutProvider).contains(maraWhatsAppRoom), isTrue);
    expect(of(c, maraWhatsAppRoom), const ChatState());
    expect(of(c, maraSignalRoom).labels, {'Family'});
    expect(of(c, maraSignalRoom).draft, 'see you at');
  });

  for (final current in [true, false]) {
    test('the other device hears of it; first device '
        '${current ? 'was' : 'was NOT'} up to date when separating', () async {
      final (storesA, ca, a) = await device(current: current);
      final (storesB, cb, b) = await device();
      final mergedB = b.chatForRoom(maraSignalRoom)!.id;
      expect(b.chatForRoom(maraWhatsAppRoom)!.id, mergedB);
      cb.read(chatStateCarrierProvider).write(mergedB, kept);
      await BridgedGroup.settle();

      final merge = a.nameMerges.merges.single;
      a.separateNameMerge(
        merge,
        leaving: {merge.chats.firstWhere((h) => h.id == maraWhatsApp)},
      );
      await BridgedGroup.settle();
      // What the first round of A carries: the verdict and who left.
      final sent = localOf(storesA, ca, a).collect();
      final round = {
        for (final e in sent.entries)
          if (e.key.startsWith(SyncKeys.merge) ||
              e.key.contains(WeftSettings.separatedPrefix))
            e.key: e.value,
      };
      await localOf(storesB, cb, b).apply(round);
      await BridgedGroup.settle();
      expect(b.chatForRoom(maraWhatsAppRoom)!.roomIds, [maraWhatsAppRoom]);
      // Nobody gets anything before it is said who left.
      expect(of(cb, maraWhatsAppRoom), const ChatState());
      if (!current) {
        expect(of(cb, maraSignalRoom), const ChatState());
        expect(of(cb, mergedB), kept);
        expect(b.chatForRoom(mergedB), isNull);
      }
      // A's second round, once it is current.
      a.settingsAreCurrent();
      a.debugRebuild();
      await BridgedGroup.settle();
      // What B made of it goes to A, as its next round would bring it.
      await localOf(storesA, ca, a).apply({
        for (final e in localOf(storesB, cb, b).collect().entries)
          if (e.key.contains(WeftSettings.chatLabels) ||
              e.key.contains(WeftSettings.notifyPolicy) ||
              e.key.contains(WeftSettings.calendarChatPins))
            e.key: e.value,
      });
      await BridgedGroup.settle();
      final later = localOf(storesA, ca, a).collect();
      await localOf(storesB, cb, b).apply({
        for (final e in later.entries)
          if (e.key.contains(WeftSettings.separatedPrefix)) e.key: e.value,
      });
      await BridgedGroup.settle();
      expect(of(cb, maraWhatsAppRoom), const ChatState());
      expect(of(ca, maraWhatsAppRoom), const ChatState());
      expect(of(cb, maraSignalRoom), kept);
      expect(of(cb, mergedB), const ChatState());
      expect(b.chatForRoom(mergedB)!.id, maraSignalRoom);
    });
  }

  for (final last in [maraWhatsApp, maraSignal]) {
    test('a chat open under an id another device folded away, '
        'last from $last', () async {
      const telegram = '@discord_424242:example.org';
      const telegramRoom = '!dm-discord:example.org';
      final (stores, c, r) = await device(
        source: MergeDecisionSource.user,
        people: last == maraWhatsApp
            ? const [
                (maraSignal, ChatNetwork.signal, maraSignalRoom),
                (maraWhatsApp, ChatNetwork.whatsapp, maraWhatsAppRoom),
              ]
            : const [
                (maraWhatsApp, ChatNetwork.whatsapp, maraWhatsAppRoom),
                (maraSignal, ChatNetwork.signal, maraSignalRoom),
              ],
      );
      final opened = r.chatForRoom(maraSignalRoom)!.id;
      expect(r.chatForRoom(opened)!.roomIds, hasLength(2));
      // A third chat of the contact, merged on another device. Its id sorts
      // first, so the contact goes on under the third one's.
      final client = c.read(matrixSessionProvider).client;
      final room = sdk.Room(
        id: telegramRoom,
        client: client,
        summary: sdk.RoomSummary.fromJson({
          'm.joined_member_count': 2,
          'm.heroes': [telegram],
        }),
      );
      for (final (id, n) in [(me, 'Robin'), (telegram, name)]) {
        room.setState(
          sdk.Event(
            type: sdk.EventTypes.RoomMember,
            stateKey: id,
            content: {'membership': 'join', 'displayname': n},
            eventId: '\$m$id',
            senderId: id,
            originServerTs: DateTime(2026, 11),
            room: room,
          ),
        );
      }
      client.accountData['m.direct'] = sdk.BasicEvent(
        type: 'm.direct',
        content: {
          ...?client.accountData['m.direct']?.content,
          telegram: [telegramRoom],
        },
      );
      client.rooms.add(room);
      r.debugRebuild();
      await BridgedGroup.settle();
      stores.identity.saveDecision((
        pair: pairKey(telegram, maraSignal),
        verdict: MergeVerdict.merged.name,
        source: MergeDecisionSource.user.name,
        decidedAt: DateTime.utc(2026, 12, 30),
      ));
      r.reloadSyncedPreferences();
      await BridgedGroup.settle();
      expect(r.chatForRoom(maraSignalRoom)!.roomIds, hasLength(3));

      // The user finds that WhatsApp is somebody else, and separates it.
      final stranger = r.identityGraph.handleFor(maraWhatsApp)!;
      await c.read(mergeActionsProvider).separate(stranger);
      await BridgedGroup.settle();
      expect(
        r.chatForRoom(opened)!.roomIds,
        isNot(contains(maraWhatsAppRoom)),
        reason: 'the chat that is open must not turn into the one taken out',
      );
    });
  }

  test('separated by hand: what does the stranger keep', () async {
    final (_, c, r) = await device(source: MergeDecisionSource.user);
    final merged = r.chatForRoom(maraSignalRoom)!.id;
    c.read(chatStateCarrierProvider).write(merged, kept);
    await BridgedGroup.settle();
    await c
        .read(mergeActionsProvider)
        .separate(r.identityGraph.handleFor(maraWhatsApp)!);
    await BridgedGroup.settle();
    expect(of(c, maraWhatsAppRoom), const ChatState());
  });

  /// Two on their own, which the user then merges.
  Future<(WeftStores, ProviderContainer, MatrixChatRepository, MergeUndo)>
  mergedHere(
    Map<String, ChatState> own, {
    void Function(WeftStores)? and,
  }) async {
    final (stores, c, r) = await device(source: null);
    own.forEach(c.read(chatStateCarrierProvider).write);
    and?.call(stores);
    await BridgedGroup.settle();
    MergeSide side(String room) => mergeSideOf(r, r.chatForRoom(room)!)!;
    final undo = await c
        .read(mergeActionsProvider)
        .merge(side(maraSignalRoom), side(maraWhatsAppRoom));
    await BridgedGroup.settle();
    return (stores, c, r, undo);
  }

  const own = {
    maraSignalRoom: ChatState(
      labels: {'Family'},
      notifications: ChatNotificationOverride(
        bypassQuietHours: true,
        sound: 'harp',
      ),
      calendarPin: 'family',
    ),
    maraWhatsAppRoom: ChatState(
      labels: {'Climbing', 'Friends'},
      notifications: ChatNotificationOverride(sound: 'bell'),
      reminderExcluded: true,
      retention: RetentionPolicy(after: Duration(days: 1)),
    ),
  };

  test('separated by hand, a chat has again what it had itself', () async {
    final (stores, c, r, _) = await mergedHere(
      own,
      and: (stores) => stores.settings.setString(
        '${ChatNicknames.namePrefix}$maraWhatsAppRoom',
        'Climber',
      ),
    );
    final merged = r.chatForRoom(maraSignalRoom)!.id;
    expect(of(c, merged).labels, {'Family', 'Climbing', 'Friends'});
    // Given to the merged chat, and so under every room of it.
    c
        .read(chatStateCarrierProvider)
        .write(merged, kept.withDraft(null).withDraft('see you at'));
    for (final room in [maraSignalRoom, maraWhatsAppRoom]) {
      stores.settings.setString('${ChatNicknames.namePrefix}$room', 'Mimi');
    }
    await BridgedGroup.settle();

    final undo = await c
        .read(mergeActionsProvider)
        .separate(r.identityGraph.handleFor(maraWhatsApp)!);
    await BridgedGroup.settle();
    expect(of(c, maraWhatsAppRoom), own[maraWhatsAppRoom]);
    expect(of(c, maraSignalRoom), kept);
    String? nickname(String room) =>
        stores.settings.getString('${ChatNicknames.namePrefix}$room');
    expect(nickname(maraWhatsAppRoom), 'Climber');
    expect(nickname(maraSignalRoom), 'Mimi');

    await undo();
    await BridgedGroup.settle();
    expect(of(c, r.chatForRoom(maraSignalRoom)!.id), kept);
    expect(nickname(maraWhatsAppRoom), 'Mimi');

    // And once more, with the same right to it.
    await c
        .read(mergeActionsProvider)
        .separate(r.identityGraph.handleFor(maraWhatsApp)!);
    await BridgedGroup.settle();
    expect(of(c, maraWhatsAppRoom), own[maraWhatsAppRoom]);
    expect(nickname(maraWhatsAppRoom), 'Climber');
  });

  test('a place of its own on a broadcast list stays', () async {
    const alone = BroadcastMember(name: 'Climber', rooms: [maraWhatsAppRoom]);
    final (stores, c, r, _) = await mergedHere(own);
    stores.settings.setString(
      '${WeftSettings.broadcastListPrefix}one',
      BroadcastList(
        id: 'one',
        name: 'Friends',
        members: const [
          alone,
          BroadcastMember(
            name: 'Mia',
            rooms: [maraSignalRoom, maraWhatsAppRoom],
          ),
        ],
        updatedAt: DateTime.utc(2026),
      ).encode(),
    );
    await c
        .read(mergeActionsProvider)
        .separate(r.identityGraph.handleFor(maraWhatsApp)!);
    await BridgedGroup.settle();
    final members = readBroadcastLists(stores.settings).single.members;
    expect(members.map((m) => m.rooms), [
      [maraWhatsAppRoom],
      [maraSignalRoom],
    ]);
  });

  test('Undo right after merging gives each exactly what it had', () async {
    final (stores, c, r, undo) = await mergedHere(own);
    final merged = r.chatForRoom(maraSignalRoom)!;
    ScheduledMessage to(Chat chat, String id) => ScheduledMessage.to(
      OutgoingPerson.of(chat, network: ChatNetwork.whatsapp)!,
      id: id,
      body: 'x',
      dueAt: DateTime.now().add(const Duration(hours: 1)),
    );
    c.read(messageSchedulerProvider.notifier)
      ..schedule(
        to(
          const Chat(
            id: maraWhatsAppRoom,
            title: name,
            sources: [
              ChatSource(
                roomId: maraWhatsAppRoom,
                network: ChatNetwork.whatsapp,
              ),
            ],
          ),
          'theirs',
        ),
      )
      ..schedule(to(merged, 'merged'));
    await undo();
    await BridgedGroup.settle();
    own.forEach((room, state) => expect(of(c, room), state));
    expect(of(c, merged.id), const ChatState());
    await c.read(messageSchedulerProvider.notifier).tick();
    expect(
      {for (final m in c.read(messageSchedulerProvider)) m.id: m.separated},
      {'theirs': false, 'merged': true},
    );
    // The other devices hear whose chat an open one goes on as.
    expect(
      SeparatedChats(
        stores.settings,
      ).saidOf(pairKey(maraSignal, maraWhatsApp))?.who,
      {maraWhatsApp},
    );
  });

  test('separated by hand does not merge again', () async {
    final (_, c, r) = await device();
    await c
        .read(mergeActionsProvider)
        .separate(r.identityGraph.handleFor(maraWhatsApp)!);
    for (var i = 0; i < 3; i++) {
      r.reloadSyncedPreferences();
      await BridgedGroup.settle();
    }
    expect(r.chatForRoom(maraWhatsAppRoom)!.roomIds, hasLength(1));
    expect(r.identityGraph.suggestions(), isEmpty);
  });

  for (final byHand in [true, false]) {
    test('scheduled for the merged chat, then separated, '
        '${byHand ? 'by hand' : 'on the page for names'}', () async {
      final (stores, c, r) = await device();
      final merged = r.chatForRoom(maraSignalRoom)!;
      c
          .read(messageSchedulerProvider.notifier)
          .schedule(
            ScheduledMessage.to(
              OutgoingPerson.of(merged, network: ChatNetwork.whatsapp)!,
              id: 'one',
              body: 'for the contact',
              dueAt: DateTime.now().subtract(const Duration(seconds: 1)),
            ),
          );
      if (byHand) {
        await c
            .read(mergeActionsProvider)
            .separate(r.identityGraph.handleFor(maraWhatsApp)!);
      } else {
        final merge = r.nameMerges.merges.single;
        r.separateNameMerge(
          merge,
          leaving: {merge.chats.firstWhere((h) => h.id == maraWhatsApp)},
        );
      }
      await BridgedGroup.settle();
      lastAccount.sentTo.clear();
      await c
          .read(messageSchedulerProvider.notifier)
          .tick()
          .timeout(const Duration(seconds: 4), onTimeout: () {});
      expect(lastAccount.sentTo, isEmpty);
      // And the list of scheduled messages says why.
      final held = c.read(messageSchedulerProvider).single;
      expect(held.separated && held.stuck, isTrue);
    });
  }

  test('TakenOut with a chain of two strangers', () {
    Separation apart(String who, String from) => (
      rooms: {who},
      contactRooms: {from},
      contactNetworks: const {},
      mergedId: 'merged:x',
      onlyChat: null,
    );
    final t = TakenOut()
      ..add([apart('a', 'c'), apart('a', 'x'), apart('x', 'a')]);
    expect(t.contains('a'), isTrue);
    expect(t.contains('x'), isTrue, reason: 'x hung on a, which left c');
  });

  const telegram = '@telegram_424242:example.org';
  const telegramRoom = '!dm-telegram:example.org';
  const three = [
    (maraSignal, ChatNetwork.signal, maraSignalRoom),
    (maraWhatsApp, ChatNetwork.whatsapp, maraWhatsAppRoom),
    (telegram, ChatNetwork.telegram, telegramRoom),
  ];

  for (final (what, people) in [
    ('two', three.take(2).toList()),
    ('three', three),
  ]) {
    test('a notification of $what, answered after separating', () async {
      final (_, c, r) = await device(
        source: MergeDecisionSource.user,
        people: people,
      );
      final merged = r.chatForRoom(maraWhatsAppRoom)!.id;
      await c
          .read(mergeActionsProvider)
          .separate(r.identityGraph.handleFor(maraWhatsApp)!);
      await BridgedGroup.settle();
      final sentTo = <String>[];
      final handler = NotificationActionHandler(
        repository: _Recording(r, sentTo),
        muteChat: (_, {until}) {},
        dismiss: (_) async {},
      );
      final result = await handler.handle(
        NotificationActivation(
          payload: NotificationPayload(
            link: 'weft://chat/$merged',
            chatId: merged,
            roomId: maraWhatsAppRoom,
            eventId: r'$x',
            network: ChatNetwork.whatsapp,
          ),
          actionId: WeftNotificationActions.reply,
          input: 'for WhatsApp only',
        ),
      );
      expect(result, NotificationActionResult.replied);
      expect(sentTo, [maraWhatsAppRoom]);
    });
  }

  test('a notification of nobody knows whom is not answered', () async {
    final (_, _, r) = await device(source: MergeDecisionSource.user);
    final merged = r.chatForRoom(maraWhatsAppRoom)!.id;
    final sentTo = <String>[];
    final told = <NotificationActivation>[];
    final result =
        await NotificationActionHandler(
          repository: _Recording(r, sentTo),
          muteChat: (_, {until}) {},
          dismiss: (_) async {},
          notSent: (activation) async => told.add(activation),
        ).handle(
          NotificationActivation(
            payload: NotificationPayload(
              link: 'weft://chat/$merged',
              chatId: merged,
              roomId: '!gone:example.org',
              eventId: r'$x',
              network: ChatNetwork.telegram,
            ),
            actionId: WeftNotificationActions.reply,
            input: 'for somebody else',
            after: 'before',
            sendId: 'kept',
          ),
        );
    expect(result, NotificationActionResult.failed);
    expect(sentTo, isEmpty);
    expect(told.single.input, 'for somebody else');
    // Under the id it is kept under already, or its words are there twice.
    expect(told.single.sendId, 'kept');
    expect(told.single.after, 'before');
  });
}

/// Notes the room a message would leave for.
class _Recording implements ChatRepository {
  _Recording(this._r, this._to);
  final MatrixChatRepository _r;
  final List<String> _to;
  @override
  Future<void> send(
    String chatId,
    String body, {
    ChatNetwork? via,
    Object? linkPreview,
  }) async {
    final chats = await _r.watchChats().first;
    final chat = chats.where((c) => c.id == chatId).firstOrNull;
    if (chat == null) throw ArgumentError('Unknown chat');
    _to.add(sendSourceFor(chat, via: via).roomId);
  }

  @override
  Chat? chatForRoom(String roomId) => _r.chatForRoom(roomId);

  @override
  dynamic noSuchMethod(Invocation i) => Future<void>.value();
}
