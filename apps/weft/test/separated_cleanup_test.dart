import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/broadcast_lists.dart';
import 'package:weft/app/occasion_providers.dart';
import 'package:weft/data/chat_nicknames.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/services/contacts/separated_chats.dart';
import 'package:weft/services/occasions/occasions.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart' show SyncPolicy;

import 'support/bridged_group.dart';

/// What the user gave a contact, after a chat that was merged with it by
/// itself is a chat of its own again. Every name and address is invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const name = 'Mia Sample';
  const otherRoom = '!other:elsewhere.example';
  const other = '@miasample:elsewhere.example';
  const photo = 'data:image/png;base64,AAAA';

  late BridgedGroup account;
  late WeftDatabase db;
  late IdentityStore store;
  late SettingsStore settings;
  final open = <MatrixChatRepository>[];

  setUp(() async {
    account = await BridgedGroup.open();
    db = WeftDatabase.openAt(':memory:');
    store = IdentityStore(db);
    settings = SettingsStore(db);
  });
  tearDown(() async {
    for (final repository in open) {
      await repository.dispose();
    }
    open.clear();
    db.dispose();
  });

  Future<MatrixChatRepository> start({
    bool tidies = true,
    bool settingsCurrent = true,
  }) async {
    final repository = await account.repository(
      store: store,
      settings: settings,
      tidies: tidies,
      settingsCurrent: settingsCurrent,
    );
    open.add(repository);
    repository.debugRebuild();
    return repository;
  }

  void decided(
    String a,
    String b, {
    MergeDecisionSource source = MergeDecisionSource.auto,
    MergeVerdict verdict = MergeVerdict.merged,
  }) => store.saveDecision((
    pair: pairKey(a, b),
    verdict: verdict.name,
    source: source.name,
    decidedAt: DateTime.utc(2026, 12),
  ));

  /// Mia on Signal, and somebody else of that name merged with them. With
  /// [whatsApp] the contact has a second chat of its own.
  Future<void> merged({
    MergeDecisionSource source = MergeDecisionSource.auto,
    bool whatsApp = false,
  }) async {
    final chats = [
      (maraSignal, ChatNetwork.signal, maraSignalRoom),
      (other, ChatNetwork.matrix, otherRoom),
      if (whatsApp) (maraWhatsApp, ChatNetwork.whatsapp, maraWhatsAppRoom),
    ];
    for (final (id, network, roomId) in chats) {
      final room = network == ChatNetwork.matrix
          ? account.direct(roomId, id, name)
          : account.bridged(roomId, id, name);
      await account.say(room, '\$own$roomId', me, 'Hello');
      store.upsertHandle(
        NetworkHandle(
          id: id,
          network: network,
          remoteId: id,
          matrixUserId: id,
          roomId: roomId,
          displayName: name,
          unifiedContactId: 'contact_mia',
        ),
      );
    }
    decided(maraSignal, other, source: source);
    if (whatsApp) decided(maraSignal, maraWhatsApp);
  }

  /// [value] under every room of the merged chat, as the app writes it.
  void give(String prefix, String value, {List<String>? rooms}) {
    for (final id
        in rooms ?? ['merged:contact_mia', maraSignalRoom, otherRoom]) {
      settings.setString('$prefix$id', value);
    }
  }

  void list(String id, List<BroadcastMember> members) => settings.setString(
    '${WeftSettings.broadcastListPrefix}$id',
    BroadcastList(
      id: id,
      name: id,
      members: members,
      updatedAt: DateTime.utc(2026, 12),
    ).encode(),
  );

  test('nickname, picture and birthday stay with the contact alone', () async {
    await merged();
    const given = {
      ChatNicknames.namePrefix: 'Mimi',
      ChatNicknames.photoPrefix: photo,
      ChatBirthdays.prefix: '1990-05-17',
    };
    given.forEach(give);
    await start();
    for (final MapEntry(key: prefix, :value) in given.entries) {
      expect(settings.getString('$prefix$maraSignalRoom'), value);
      expect(settings.getString('$prefix$otherRoom'), isNull);
    }
  });

  test('labels, sound, calendar and the way through quiet hours too', () async {
    await merged();
    const contact = ['merged:contact_mia', maraSignalRoom];
    settings
      ..setJson(WeftSettings.chatLabels, {
        'chats': {
          for (final id in contact) id: ['Family'],
          otherRoom: ['Family', 'Work'],
        },
      })
      ..setJson(WeftSettings.calendarChatPins, {
        for (final id in [...contact, otherRoom]) id: 'family',
      });
    var policy = NotificationPolicy();
    for (final id in [...contact, otherRoom]) {
      policy = policy.withChatOverride(
        id,
        ChatNotificationOverride(
          muted: id == otherRoom,
          bypassQuietHours: true,
          sound: 'harp',
        ),
      );
    }
    settings.setJson(WeftSettings.notifyPolicy, policy.toJson());
    await start();

    final labels = LabelSchedules.labelsFromJson(
      settings.getJson(WeftSettings.chatLabels),
    );
    expect(labels[maraSignalRoom], {'Family'});
    expect(labels[otherRoom], {'Work'});
    final pins = settings.getJson(WeftSettings.calendarChatPins)!;
    expect(pins[maraSignalRoom], 'family');
    expect(pins[otherRoom], isNull);
    final after = NotificationPolicy.fromJson(
      settings.getJson(WeftSettings.notifyPolicy),
    );
    expect(after.overrideFor(maraSignalRoom).bypassQuietHours, isTrue);
    expect(after.overrideFor(maraSignalRoom).sound, 'harp');
    // Still muted: that lets nobody in.
    expect(
      after.overrideFor(otherRoom),
      const ChatNotificationOverride(muted: true),
    );
  });

  test('what the chat was given itself stays', () async {
    await merged();
    give(ChatNicknames.namePrefix, 'Mimi', rooms: [maraSignalRoom]);
    give(ChatNicknames.namePrefix, 'Mia from work', rooms: [otherRoom]);
    give(ChatBirthdays.prefix, '1990-05-17', rooms: [otherRoom]);
    await start();
    final names = ChatNicknames.fromSettings(settings.all()).names;
    expect(names[maraSignalRoom], 'Mimi');
    expect(names[otherRoom], 'Mia from work');
    expect(
      settings.getString('${ChatBirthdays.prefix}$otherRoom'),
      '1990-05-17',
    );
  });

  test('it is on no broadcast list any more', () async {
    await merged();
    list('both', [
      const BroadcastMember(
        name: name,
        rooms: [otherRoom, maraSignalRoom],
        network: ChatNetwork.matrix,
      ),
      const BroadcastMember(name: 'Ben', rooms: ['!ben:example.org']),
    ]);
    list('alone', [
      const BroadcastMember(name: name, rooms: [otherRoom]),
    ]);
    await start();
    final lists = {for (final l in readBroadcastLists(settings)) l.id: l};
    expect(lists['alone']!.members, isEmpty);
    expect(lists['both']!.members, [
      // The network was the other chat's.
      const BroadcastMember(name: name, rooms: [maraSignalRoom]),
      const BroadcastMember(name: 'Ben', rooms: ['!ben:example.org']),
    ]);
  });

  test('it gets no greeting', () async {
    await merged();
    settings.setJson(
      kOccasionSettingsKey,
      const OccasionSettings(
        autoSend: true,
        autoSendChats: {otherRoom},
        holidayChats: {otherRoom, maraSignalRoom},
      ).toJson(),
    );
    await start();
    final occasions = OccasionSettings.fromJson(
      settings.getJson(kOccasionSettingsKey),
    );
    expect(occasions.sendsAutomatically(otherRoom), isFalse);
    expect(occasions.sendsAutomatically(maraSignalRoom), isTrue);
    expect(occasions.holidayChats, {maraSignalRoom});
  });

  test('messages to send later are held back from it', () async {
    await merged();
    await start();
    expect(SeparatedChats(settings).held, {otherRoom});
  });

  group('a draft', () {
    test('goes on in the one chat that is left', () async {
      await merged();
      settings.setString('draft.merged:contact_mia', 'see you at');
      final repository = await start();
      expect(repository.chatForRoom(maraSignalRoom)!.id, maraSignalRoom);
      expect(settings.getString('draft.$maraSignalRoom'), 'see you at');
      expect(settings.getString('draft.merged:contact_mia'), isNull);
      expect(settings.getString('draft.$otherRoom'), isNull);
    });

    test('is added to one the chat has', () async {
      await merged();
      settings
        ..setString('draft.merged:contact_mia', 'see you at')
        ..setString('draft.$maraSignalRoom', 'older');
      await start();
      expect(settings.getString('draft.$maraSignalRoom'), 'older\nsee you at');
    });

    test('stays where the contact has two chats left', () async {
      await merged(whatsApp: true);
      settings.setString('draft.merged:contact_mia', 'see you at');
      final repository = await start();
      expect(repository.chatForRoom(maraSignalRoom)!.id, 'merged:contact_mia');
      expect(settings.getString('draft.merged:contact_mia'), 'see you at');
    });
  });

  test('a merge by hand keeps everything, also when undone', () async {
    await merged(source: MergeDecisionSource.user);
    give(ChatNicknames.namePrefix, 'Mimi');
    final repository = await start();
    await repository.unmergeHandle(other);
    repository.debugRebuild();
    expect(repository.chatForRoom(otherRoom)!.roomIds, [otherRoom]);
    expect(settings.getString('${ChatNicknames.namePrefix}$otherRoom'), 'Mimi');
    expect(SeparatedChats(settings).held, isEmpty);
  });

  group('what the user gave the chat again', () {
    const nickname = '${ChatNicknames.namePrefix}$otherRoom';
    const friend = BroadcastMember(name: 'Mimi', rooms: [otherRoom]);

    void giveAgain() {
      settings
        ..setString(nickname, 'Mimi')
        ..setJson(
          kOccasionSettingsKey,
          const OccasionSettings(
            autoSend: true,
            autoSendChats: {otherRoom},
          ).toJson(),
        );
      list('friends', const [friend]);
    }

    void expectKept() {
      expect(settings.getString(nickname), 'Mimi');
      expect(readBroadcastLists(settings).single.members, [friend]);
      expect(
        OccasionSettings.fromJson(
          settings.getJson(kOccasionSettingsKey),
        ).sendsAutomatically(otherRoom),
        isTrue,
      );
    }

    /// Another device: what stays on one is not on it.
    void elsewhere() {
      for (final key in settings.all().keys) {
        if (!SyncPolicy.syncsSetting(key)) settings.remove(key);
      }
    }

    test('stays, on this device and on a new one', () async {
      await merged();
      give(ChatNicknames.namePrefix, 'Mimi');
      await start();
      expect(settings.getString(nickname), isNull);
      giveAgain();
      await start();
      expectKept();
      elsewhere();
      await start();
      expectKept();
      expect(SeparatedChats(settings).held, {otherRoom});
    });

    test('stays when a device only hears that it was taken apart', () async {
      await merged(source: MergeDecisionSource.user);
      final repository = await start();
      giveAgain();
      settings.setString('draft.merged:contact_mia', 'see you at');
      decided(maraSignal, other, verdict: MergeVerdict.rejected);
      repository.reloadSyncedPreferences();
      expectKept();
      expect(SeparatedChats(settings).held, {otherRoom});
      expect(settings.getString('draft.$maraSignalRoom'), 'see you at');
    });

    test('stays when a device long off takes it apart as well', () async {
      await merged();
      await start();
      giveAgain();
      final shared = {
        for (final MapEntry(:key, :value) in settings.all().entries)
          if (SyncPolicy.syncsSetting(key)) key: value,
      };
      // The other one has everything as it was before.
      elsewhere();
      shared.keys.forEach(settings.remove);
      decided(maraSignal, other);
      give(ChatNicknames.namePrefix, 'Mimi');
      final repository = await start(settingsCurrent: false);
      expect(repository.chatForRoom(otherRoom)!.roomIds, [otherRoom]);
      expect(settings.getString(nickname), 'Mimi');

      shared.forEach(settings.setString);
      repository
        ..reloadSyncedPreferences()
        ..settingsAreCurrent()
        ..debugRebuild();
      expectKept();
    });
  });

  test('waits for what the other devices did', () async {
    await merged();
    give(ChatNicknames.namePrefix, 'Mimi');
    const key = '${ChatNicknames.namePrefix}$otherRoom';
    await start(settingsCurrent: false);
    expect(settings.getString(key), 'Mimi');
    expect(SeparatedChats(settings).held, {otherRoom});
    // Closed before it had heard from them.
    final repository = await start(settingsCurrent: false);
    expect(settings.getString(key), 'Mimi');
    repository
      ..settingsAreCurrent()
      ..debugRebuild();
    expect(settings.getString(key), isNull);
  });

  test('not lost when nobody could tidy up at first', () async {
    await merged();
    give(ChatNicknames.namePrefix, 'Mimi');
    await start(tidies: false);
    const key = '${ChatNicknames.namePrefix}$otherRoom';
    expect(settings.getString(key), 'Mimi');
    await start();
    expect(settings.getString(key), isNull);
  });
}
