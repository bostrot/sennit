import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/services/contacts/save_to_phone.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/golden_harness.dart';

class _FakeSaver implements PhoneContactSaver {
  _FakeSaver({this.opens = true});

  final bool opens;
  final calls = <(String, PhoneContactDraft)>[];

  @override
  Future<bool> createNew(PhoneContactDraft draft) async {
    calls.add(('new', draft));
    return opens;
  }

  @override
  Future<bool> addToExisting(PhoneContactDraft draft) async {
    calls.add(('existing', draft));
    return opens;
  }
}

NetworkHandle _handle(
  String id,
  ChatNetwork network,
  String remoteId, {
  String? phone,
  String? email,
  String? matrixUserId,
}) => NetworkHandle(
  id: id,
  network: network,
  remoteId: remoteId,
  matrixUserId: matrixUserId ?? '@${network.id}_$id:example.org',
  phoneE164: phone,
  email: email,
);

void main() {
  group('PhoneContactDraft.fromHandles', () {
    test('collects each number, address and username once', () {
      final draft = PhoneContactDraft.fromHandles('  Anna Maven ', [
        _handle(
          'wa',
          ChatNetwork.whatsapp,
          '4915112345678',
          phone: '+4915112345678',
        ),
        _handle('sg', ChatNetwork.signal, '+4915112345678'),
        _handle('sms', ChatNetwork.sms, '+4930123456'),
        _handle('mail', ChatNetwork.email, 'Anna@Example.org'),
        _handle('im', ChatNetwork.imessage, 'anna@example.org'),
        _handle('tg', ChatNetwork.telegram, '@anna_m'),
        _handle('ig', ChatNetwork.instagram, 'anna.maven'),
        _handle(
          'mx',
          ChatNetwork.matrix,
          '@anna:example.org',
          matrixUserId: '@anna:example.org',
        ),
      ], ownId: '@me:example.org');

      expect(draft.name, 'Anna Maven');
      expect(draft.phones, ['+4915112345678', '+4930123456']);
      expect(draft.emails, ['anna@example.org']);
      expect(draft.profiles, [
        (service: 'Telegram', username: 'anna_m'),
        (service: 'Instagram', username: 'anna.maven'),
        (service: 'Matrix', username: '@anna:example.org'),
      ]);
    });

    test('leaves out opaque account ids', () {
      final draft = PhoneContactDraft.fromHandles('Michael', [
        _handle('dc', ChatNetwork.discord, '123456789012345678'),
        _handle('tg', ChatNetwork.telegram, '987654321'),
        _handle(
          'sg',
          ChatNetwork.signal,
          '0b9e6c1e-5c1a-4f37-9e3a-2a1d4f6b8c90',
        ),
        _handle('sl', ChatNetwork.slack, 'U0123ABCD'),
        _handle('mm', ChatNetwork.mattermost, 'q7j8k9m0n1p2r3s4t5u6v7w8x9'),
        _handle('wa', ChatNetwork.whatsapp, 'lid-1234'),
      ], ownId: '@me:example.org');

      expect(draft.phones, isEmpty);
      expect(draft.emails, isEmpty);
      expect(draft.profiles, isEmpty);
    });

    test('reads nothing out of a name anybody could have chosen', () {
      NetworkHandle posing(ChatNetwork network, String remoteId) => _handle(
        '@${network.id}_$remoteId:elsewhere.example',
        network,
        remoteId,
        matrixUserId: '@${network.id}_$remoteId:elsewhere.example',
      );
      final draft = PhoneContactDraft.fromHandles('Anna', [
        posing(ChatNetwork.signal, '+4915112345678'),
        posing(ChatNetwork.sms, '+4915112345678'),
        posing(ChatNetwork.imessage, 'anna@example.org'),
        posing(ChatNetwork.telegram, 'anna_m'),
      ], ownId: '@me:example.org');
      expect(draft.phones, isEmpty);
      expect(draft.emails, isEmpty);
      expect(draft.profiles, isEmpty);
    });

    test('goes over the channel as plain lists', () {
      final draft = PhoneContactDraft.fromHandles('Anna', [
        _handle('tg', ChatNetwork.telegram, 'anna_m', phone: '+4915112345678'),
      ], ownId: '@me:example.org');
      expect(draft.toWire(), {
        'name': 'Anna',
        'phones': ['+4915112345678'],
        'emails': <String>[],
        'profiles': [
          {'service': 'Telegram', 'username': 'anna_m'},
        ],
      });
    });
  });

  group('contact profile', () {
    Future<void> pump(
      WidgetTester tester,
      PhoneContactSaver saver, {
      String chatId = 'merged:anna',
    }) => pumpWeft(
      tester,
      ContactProfileScreen(chatId: chatId),
      size: const Size(412, 1400),
      stores: WeftStores.inMemory(),
      phoneContactSaver: saver,
    );

    Future<void> choose(WidgetTester tester, String option) async {
      final row = find.text('Save to address book');
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.text(option));
      await tester.pumpAndSettle();
    }

    testWidgets('creates a new contact from what the networks know', (
      tester,
    ) async {
      final saver = _FakeSaver();
      await pump(tester, saver);
      await choose(tester, 'Create new contact');

      expect(saver.calls, hasLength(1));
      final (kind, draft) = saver.calls.single;
      expect(kind, 'new');
      expect(draft.name, 'Anna Maven');
      expect(draft.phones, ['+4915112345678']);
    });

    testWidgets('adds to an existing contact', (tester) async {
      final saver = _FakeSaver();
      await pump(tester, saver);
      await choose(tester, 'Add to existing contact');

      expect(saver.calls.single.$1, 'existing');
      expect(find.text('Could not open your contacts app'), findsNothing);
    });

    testWidgets('says so when no contacts app opens', (tester) async {
      await pump(tester, _FakeSaver(opens: false));
      await choose(tester, 'Create new contact');

      expect(find.text('Could not open your contacts app'), findsOneWidget);
    });

    testWidgets('is not offered where there is no system contact editor', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        await pump(tester, _FakeSaver());
        expect(find.text('Save to address book'), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}
