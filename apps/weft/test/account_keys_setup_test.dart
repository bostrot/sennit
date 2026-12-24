import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/account_keys_setup.dart';
import 'package:weft/app/stores.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;

/// Making a new account's keys in the background: until it is done, over
/// restarts, and only for a sign-in that went through the sign-in screen.
void main() {
  late WeftStores stores;
  setUp(() => stores = WeftStores.inMemory());
  tearDown(() => stores.dispose());

  bool owed(String key) => stores.settings.getBool(key);

  /// Answers with [answers] in turn; an exception is thrown.
  ({AccountKeysSetup setup, List<Object> left}) make(List<Object> answers) {
    final left = [...answers];
    return (
      left: left,
      setup: AccountKeysSetup(
        settings: () => stores.settings,
        settle: () async {
          final answer = left.removeAt(0);
          if (answer is AccountKeysState) return answer;
          throw answer;
        },
      ),
    );
  }

  test('an install that was signed in before is left as it is', () async {
    final (:setup, :left) = make([AccountKeysState.ready]);
    await setup.start();
    expect(left, hasLength(1));
  });

  testWidgets('tries again until the server gave a clear answer', (
    tester,
  ) async {
    stores.settings.setBool(WeftSettings.accountKeysOwed, value: true);
    final (:setup, :left) = make([
      AccountKeysState.unknown,
      StateError('offline'),
      AccountKeysState.ready,
    ]);
    unawaited(setup.start());
    unawaited(setup.start());
    await tester.pump(const Duration(seconds: 1));
    expect(left, hasLength(2), reason: 'one run at a time');
    expect(owed(WeftSettings.accountKeysOwed), isTrue);
    await tester.pump(const Duration(seconds: 50));
    expect(left, isEmpty);
    expect(owed(WeftSettings.accountKeysOwed), isFalse);
    expect(owed(WeftSettings.unlockOwed), isFalse);
  });

  test('an account with keys is asked on the next start', () async {
    stores.settings.setBool(WeftSettings.accountKeysOwed, value: true);
    await make([AccountKeysState.locked]).setup.start();
    expect(owed(WeftSettings.accountKeysOwed), isFalse);
    expect(owed(WeftSettings.unlockOwed), isTrue);
  });

  testWidgets('stops with the app and stays owed', (tester) async {
    stores.settings.setBool(WeftSettings.accountKeysOwed, value: true);
    final (:setup, :left) = make([
      AccountKeysState.unknown,
      AccountKeysState.ready,
    ]);
    unawaited(setup.start());
    await tester.pump();
    setup.stop();
    await tester.pump(const Duration(hours: 1));
    expect(left, hasLength(1));
    expect(owed(WeftSettings.accountKeysOwed), isTrue);
  });
}
