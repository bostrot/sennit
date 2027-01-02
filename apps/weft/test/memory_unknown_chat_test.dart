import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/person_memory_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/services/ai/person_memory.dart';

import 'support/bridged_group.dart';

/// A fact about Mara that a build from before chats were kept with facts
/// learned in a group, where this device cannot tell so any more. It is never
/// used in the chat with Mara alone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secret = 'Tilman plans a surprise party';
  late BridgedGroup account;
  late WeftStores stores;
  late ProviderContainer container;
  MatrixChatRepository? repository;

  setUp(() async {
    account = await BridgedGroup.open();
    stores = WeftStores.inMemory();
    const PersonMemorySettings(useInAi: true).writeTo(stores.settings);
    account.bridged(maraSignalRoom, maraSignal, 'Mara');
  });
  tearDown(() async {
    container.dispose();
    await repository?.dispose();
    repository = null;
    stores.dispose();
  });

  /// Starts the app on the rooms there are and lets it tidy its memory, then
  /// looks at what is told about the chat with Mara.
  Future<void> neverUsed({void Function()? then}) async {
    final repo = repository = await account.repository(
      settings: stores.settings,
    );
    then?.call();
    repo.debugRebuild();
    final chats = await repo.watchChats().first;
    final mara = chats.firstWhere((c) => c.roomIds.contains(maraSignalRoom));
    expect(mara.isGroup, isFalse);
    final keys = personMemoryKeysFor(repo.identityGraph, mara);
    container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        chatRepositoryProvider.overrideWithValue(repo),
      ],
    );
    final memory = container.read(personMemoryProvider.notifier)
      ..restore(
        MemoryBook(
          learned: {
            keys.single: [
              LearnedFact(secret, at: DateTime(2026, 12), checked: true),
            ],
          },
        ),
        replace: true,
      );
    container.listen(chatsProvider, (_, _) {});
    container.read(memoryHousekeeperProvider)!.start();
    await BridgedGroup.settle();
    expect(memory.book.merged, isTrue, reason: 'the housekeeper was here');

    // Every AI request about a chat gets its memory here: suggestions, cards,
    // automatic replies and what the user asks for.
    final told = container.read(aiMemoryForPromptProvider);
    expect(told(mara, const []), isNull);

    // Still there, and the user can make it theirs.
    final kept = memory.book.unplacedFor(keys).single;
    expect(kept.text, secret);
    memory.pinLearned(keys, kept, pinned: true);
    expect(told(mara, const [])!.chat, '- $secret');
  }

  test('not when the group shrank to two', () async {
    final room = account.group({tilman: 'Tilman'});
    account.left(room, maraSignal);
    await neverUsed();
  });

  test('not when the user left the group', () async {
    account.group({maraSignal: 'Mara', tilman: 'Tilman'});
    await neverUsed(
      then: () => account.client.rooms.removeWhere((r) => r.id == groupRoom),
    );
  });

  test('not when the server says nobody is in the group', () async {
    final room = account.group({
      maraSignal: 'Mara',
      tilman: 'Tilman',
      jule: 'Jule',
    });
    room.states.remove(sdk.EventTypes.RoomMember);
    await neverUsed();
  });

  test('not when somebody bridged is in a Matrix room', () async {
    final room = account.group({
      maraMatrix: 'Mika',
      for (final n in const ['a', 'b', 'c']) '@$n:example.org': n,
    }, bridged: false);
    account.member(room, maraSignal, 'Mara');
    await neverUsed();
  });
}
