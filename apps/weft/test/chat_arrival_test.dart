import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/chat_arrival.dart';
import 'package:weft/app/intents.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('a tapped push on the intent channel', () {
    const channel = MethodChannel('com.bostrot.weft/intents');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<WeftLink> links;
    late WeftIntents intents;
    Object? initial;

    setUp(() {
      links = [];
      initial = null;
      messenger.setMockMethodCallHandler(channel, (_) async => initial);
      intents = WeftIntents()..onLink = links.add;
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<void> told(Map<String, Object?> intent) =>
        messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall('onIntent', intent)),
          (_) {},
        );

    test('that started the app names its room', () async {
      initial = {'type': 'push', 'roomId': '!a:example.org'};
      await intents.deliverInitialIntent();
      expect((links.single as OpenPushedChatLink).roomId, '!a:example.org');
    });

    test('while it runs names its room, and nothing without one', () async {
      await told({'type': 'push', 'roomId': '!100%:example.org'});
      await told({'type': 'push', 'roomId': ''});
      await told({'type': 'push'});
      expect((links.single as OpenPushedChatLink).roomId, '!100%:example.org');
    });
  });

  group('ChatArrival', () {
    late Set<String> inbox;
    late List<String> opened;
    late bool atInbox;
    late ChatArrival arrival;

    setUp(() {
      inbox = {'!old'};
      opened = [];
      atInbox = true;
      arrival = ChatArrival(
        isThere: (id) => inbox.contains(id),
        atInbox: () => atInbox,
        open: opened.add,
      );
    });

    test('opens a chat the inbox has at once', () {
      arrival.open('!old');
      expect(opened, ['!old']);
      arrival.onChats();
      expect(opened, ['!old']);
    });

    test('opens one that is still to come when it arrives, once', () {
      arrival
        ..open('!new')
        ..onChats();
      expect(opened, isEmpty);
      inbox.add('!new');
      arrival
        ..onChats()
        ..onChats();
      expect(opened, ['!new']);
    });

    test('leaves someone alone who has opened something else', () {
      arrival.open('!new');
      atInbox = false;
      arrival.onChats();
      atInbox = true;
      inbox.add('!new');
      arrival.onChats();
      expect(opened, isEmpty);
    });

    test('a later tap counts, not the earlier one', () {
      arrival
        ..open('!new')
        ..open('!newer');
      inbox.addAll({'!new', '!newer'});
      arrival.onChats();
      expect(opened, ['!newer']);
    });

    testWidgets('gives up after a while', (tester) async {
      arrival.open('!new');
      await tester.pump(arrival.patience);
      inbox.add('!new');
      arrival.onChats();
      expect(opened, isEmpty);
    });
  });
}
