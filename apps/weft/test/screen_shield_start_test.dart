import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/app/stores.dart';
import 'package:weft/features/lock/screen_shield.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

/// Whether screenshots start blocked. Until 1.0.53 they were for everybody
/// who had not said otherwise, and for those people they stay so; only a new
/// installation starts with them allowed.
void main() {
  late Directory directory;
  late String index;
  setUp(() {
    directory = Directory.systemTemp.createTempSync('weft-shield');
    index = p.join(directory.path, 'weft.db');
  });
  tearDown(() => directory.deleteSync(recursive: true));

  /// What an installation from before leaves: its settings, no decision.
  void usedBefore([Map<String, bool> more = const {}]) {
    final db = WeftDatabase.openAt(index);
    final settings = SettingsStore(db)
      ..setString(WeftSettings.whatsNewLastVersion, '1.0.53');
    more.forEach((key, value) => settings.setBool(key, value: value));
    db.dispose();
  }

  /// One start of the app on [path].
  Future<bool> start({
    String? path,
    void Function(SettingsStore settings)? during,
  }) async {
    final stores = await WeftStores.open(
      directoryOverride: path ?? index,
      secretStore: _NoSecrets(),
    );
    during?.call(stores.settings);
    final blocked = screenShieldEnabled(stores.settings);
    stores.dispose();
    return blocked;
  }

  test('a new installation allows them, at later starts too', () async {
    void use(SettingsStore settings) => settings
      ..setString(WeftSettings.whatsNewLastVersion, '1.0.54')
      ..setBool(WeftSettings.onboardingDone, value: true);
    expect(await start(during: use), isFalse);
    expect(await start(), isFalse);
  });

  test('an update keeps them blocked, at later starts too', () async {
    usedBefore();
    expect(await start(), isTrue);
    expect(await start(), isTrue);
  });

  test('an update from before versions were noted does as well', () async {
    final db = WeftDatabase.openAt(index);
    SettingsStore(db).setBool(WeftSettings.onboardingDone, value: true);
    db.dispose();
    expect(await start(), isTrue);
  });

  for (final chosen in [true, false]) {
    test('whoever had set the switch to $chosen keeps that', () async {
      usedBefore({WeftSettings.screenShield: chosen});
      expect(await start(), chosen);
      expect(await start(), chosen);
    });
  }

  test('signing in again or with a second account changes nothing', () async {
    void signIn(SettingsStore settings, String user) =>
        settings.setString(WeftSettings.lastUserId, user);

    await start(during: (s) => signIn(s, '@anna:example.org'));
    await start(during: (s) => signIn(s, '@anna:example.org'));
    expect(
      await start(during: (s) => signIn(s, '@robin:example.org')),
      isFalse,
    );

    index = p.join(directory.path, 'before.db');
    usedBefore();
    await start(during: (s) => signIn(s, '@anna:example.org'));
    expect(await start(during: (s) => signIn(s, '@robin:example.org')), isTrue);
  });

  test("a phone's own backup of an older version keeps them blocked", () async {
    usedBefore();
    final restored = p.join(directory.path, 'restored.db');
    File(index).copySync(restored);
    expect(await start(path: restored), isTrue);
  });

  test('so does an index that had to be started anew', () async {
    usedBefore();
    File(index).renameSync('$index.unreadable-1798500000000');
    expect(await start(), isTrue);
  });

  test('what a device started with is not sent to the others', () {
    expect(SyncPolicy.syncsSetting(WeftSettings.screenShieldDefault), isFalse);
  });
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read(String key) async => null;
}
