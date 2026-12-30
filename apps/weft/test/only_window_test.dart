import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/services/notifications/client_lease.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// Sennit opened again while the window before it is still closing.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('no client opens, and the name stays with the old window, until that '
      'is gone', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final gone = Completer<void>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('com.bostrot.weft/window');
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'whenAlone');
      await gone.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final old = claimAppClient();
    final session = _Session();
    final container = ProviderContainer(
      overrides: [matrixSessionProvider.overrideWithValue(session)],
    );
    addTearDown(container.dispose);
    final opened = container.read(sessionBootstrapProvider.future);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(session.starts, 0);

    // The old one gives up what is its own, so nobody has taken it over.
    expect(await appClientAlive(), isTrue);
    old.close();
    expect(await appClientAlive(), isFalse);
    gone.complete();
    await opened;
    expect(session.starts, 1);
    expect(await appClientAlive(), isTrue);
  });
}

class _Session extends WeftMatrixSession {
  int starts = 0;

  @override
  Future<WeftSessionState> initialize() async {
    starts++;
    return WeftSessionState.loggedOut;
  }
}
