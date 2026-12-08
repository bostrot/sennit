import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/labels.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

/// The rail's entries as a test sets them: empty until "the chats load".
class _Rail extends Notifier<List<InboxNetwork>> {
  @override
  List<InboxNetwork> build() => const [];

  void set(List<InboxNetwork> entries) => state = entries;
}

final _railProvider = NotifierProvider<_Rail, List<InboxNetwork>>(_Rail.new);

const _whatsapp = InboxNetwork(ChatNetwork.whatsapp);
const _telegram = InboxNetwork(ChatNetwork.telegram);
const _kleinanzeigen = InboxNetwork.bridge(
  BridgeIdentity(id: 'kleinanzeigen', name: 'Kleinanzeigen'),
);

void main() {
  late WeftStores stores;

  setUp(() => stores = WeftStores.inMemory());
  tearDown(() => stores.dispose());

  /// A fresh app start on the same device: a new container, the same store.
  ProviderContainer start() {
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        availableNetworksProvider.overrideWith(
          (ref) => ref.watch(_railProvider),
        ),
      ],
    );
    addTearDown(container.dispose);
    // Keep the notifiers alive the way the inbox does by watching them.
    container
      ..listen(networkFilterProvider, (_, _) {})
      ..listen(inboxQuickFilterProvider, (_, _) {})
      ..listen(labelFilterProvider, (_, _) {});
    return container;
  }

  group('rail entry', () {
    test('comes back once the chats have loaded', () {
      start().read(networkFilterProvider.notifier).toggle(_telegram);

      final next = start();
      // Before the chats are in the rail is empty and nothing is matched yet.
      expect(next.read(networkFilterProvider), isEmpty);
      next.read(_railProvider.notifier).set(const [_whatsapp, _telegram]);
      expect(next.read(networkFilterProvider), {_telegram});
    });

    test('a bridge entry comes back by its id', () {
      final first = start();
      first.read(_railProvider.notifier).set(const [_kleinanzeigen]);
      first.read(networkFilterProvider.notifier).toggle(_kleinanzeigen);

      final next = start();
      next.read(_railProvider.notifier).set(const [_whatsapp, _kleinanzeigen]);
      expect(next.read(networkFilterProvider), {_kleinanzeigen});
    });

    test('a removed account falls back to everything', () {
      start().read(networkFilterProvider.notifier).toggle(_telegram);

      final next = start();
      next.read(_railProvider.notifier).set(const [_whatsapp]);
      expect(next.read(networkFilterProvider), isEmpty);
      // And it stays that way when the account is added back later on.
      next.read(_railProvider.notifier).set(const [_whatsapp, _telegram]);
      expect(next.read(networkFilterProvider), isEmpty);
    });

    test('a pick made before the chats load is not overridden', () {
      start().read(networkFilterProvider.notifier).toggle(_telegram);

      final next = start();
      next.read(networkFilterProvider.notifier).only(_whatsapp);
      next.read(_railProvider.notifier).set(const [_whatsapp, _telegram]);
      expect(next.read(networkFilterProvider), {_whatsapp});
    });

    test('going back to All is remembered too', () {
      final first = start();
      first.read(networkFilterProvider.notifier)
        ..toggle(_telegram)
        ..clear();

      final next = start();
      next.read(_railProvider.notifier).set(const [_whatsapp, _telegram]);
      expect(next.read(networkFilterProvider), isEmpty);
      expect(stores.settings.getString(WeftSettings.inboxLastRail), isNull);
    });
  });

  group('quick filter', () {
    test('comes back on the next start', () {
      start()
          .read(inboxQuickFilterProvider.notifier)
          .toggle(InboxQuickFilter.unread);
      expect(start().read(inboxQuickFilterProvider), InboxQuickFilter.unread);
    });

    test('turned off stays off', () {
      start().read(inboxQuickFilterProvider.notifier)
        ..toggle(InboxQuickFilter.unread)
        ..toggle(InboxQuickFilter.unread);
      expect(start().read(inboxQuickFilterProvider), isNull);
    });

    test('a name this version does not know reads as none', () {
      stores.settings.setString(WeftSettings.inboxLastQuickFilter, 'starred');
      expect(start().read(inboxQuickFilterProvider), isNull);
    });
  });

  group('label', () {
    test('comes back while a chat still carries it', () {
      final first = start();
      first.read(chatLabelsProvider.notifier).toggle(['!a:x'], 'Work');
      first.read(labelFilterProvider.notifier).select('Work');

      expect(start().read(labelFilterProvider), 'Work');
    });

    test('a deleted label falls back to all conversations', () {
      final first = start();
      first.read(chatLabelsProvider.notifier).toggle(['!a:x'], 'Work');
      first.read(labelFilterProvider.notifier).select('Work');
      // Taking the label off its last chat is what deletes it.
      first.read(chatLabelsProvider.notifier).toggle(['!a:x'], 'Work');

      expect(start().read(labelFilterProvider), isNull);
    });
  });
}
