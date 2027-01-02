import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

void main() {
  late Directory directory;
  late WeftDatabase db;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('weft-wipe');
    db = WeftDatabase.openAt(p.join(directory.path, 'weft.db'));
  });

  tearDown(() {
    db.dispose();
    directory.deleteSync(recursive: true);
  });

  WeftMessage message(String body) => WeftMessage(
    eventId: r'$event',
    roomId: '!room:example.org',
    network: ChatNetwork.whatsapp,
    senderId: '@peer:example.org',
    senderName: 'Peer',
    timestamp: DateTime.utc(2026, 11, 22),
    kind: MessageKind.text,
    isOwn: false,
    body: body,
  );

  test('a wipe leaves the schema and nothing else', () async {
    final settings = SettingsStore(db)..setString('appearance.theme', 'dark');
    final search = SearchStore(db)
      ..indexMessage(message('the zebracorn is in the garden'), chatId: 'c1');
    expect(await search.keywordSearch('zebracorn'), hasLength(1));
    final version = db.schemaVersion;

    db.wipe();

    expect(settings.getString('appearance.theme'), isNull);
    expect(await search.keywordSearch('zebracorn'), isEmpty);
    expect(db.schemaVersion, version);
    // Still usable, as after a fresh install.
    settings.setString('appearance.theme', 'light');
    expect(settings.getString('appearance.theme'), 'light');
  });

  group('screenshots stay as they were', () {
    for (final (name, before, after) in [
      ('blocked', {WeftSettings.screenShieldDefault: true}, true),
      (
        'allowed by the person',
        {
          WeftSettings.screenShieldDefault: true,
          WeftSettings.screenShield: false,
        },
        false,
      ),
      ('blocked by the person', {WeftSettings.screenShield: true}, true),
      ('used before anything was decided', {'appearance.big': true}, true),
      ('never used', <String, bool>{}, null),
    ]) {
      test(name, () {
        final settings = SettingsStore(db);
        before.forEach((key, value) => settings.setBool(key, value: value));

        db.wipe();

        expect(settings.all(), {
          if (after != null) WeftSettings.screenShieldDefault: '$after',
        });
      });
    }

    test('or nothing is deleted', () {
      final settings = SettingsStore(db)
        ..setString('appearance.theme', 'dark')
        ..setBool(WeftSettings.screenShield, value: true);
      db.raw.execute(
        'CREATE TRIGGER stuck BEFORE INSERT ON settings '
        "BEGIN SELECT RAISE(ABORT, 'full'); END",
      );

      expect(db.wipe, throwsA(anything));

      expect(settings.getString('appearance.theme'), 'dark');
      expect(settings.screenShieldOn, isTrue);
    });
  });

  test('the deleted text is gone from the file, not only from the tables', () {
    SearchStore(
      db,
    ).indexMessage(message('the zebracorn is in the garden'), chatId: 'c1');

    db.wipe();

    for (final file in directory.listSync().whereType<File>()) {
      final bytes = String.fromCharCodes(file.readAsBytesSync());
      expect(bytes, isNot(contains('zebracorn')), reason: file.path);
    }
  });
}
