import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/providers.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft_matrix/weft_matrix.dart';

class _Session extends WeftMatrixSession {
  _Session(this._client, this._tokens);

  final sdk.Client _client;
  final Stream<String?> _tokens;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;

  @override
  Stream<String?> get accessTokens => _tokens;
}

/// The token in the avatar headers after the SDK refreshes it.
///
/// A refresh leaves the session state where it was, so headers that only
/// followed the state kept the old token: every picture fetched after it was a
/// 401, and the inbox showed initials until the app was restarted.
void main() {
  test('a refreshed token reaches the media headers', () async {
    final name = 'headers-${DateTime.now().microsecondsSinceEpoch}';
    final client = sdk.Client(
      name,
      database: await sdk.MatrixSdkDatabase.init(
        name,
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
    )..accessToken = 'old';
    final tokens = StreamController<String?>.broadcast();
    addTearDown(tokens.close);

    final container = ProviderContainer(
      overrides: [
        matrixSessionProvider.overrideWithValue(
          _Session(client, tokens.stream),
        ),
        sessionStateProvider.overrideWithValue(
          const AsyncData(WeftSessionState.ready),
        ),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(mediaHeadersProvider, (_, _) {});
    addTearDown(sub.close);

    expect(sub.read(), {'authorization': 'Bearer old'});

    client.accessToken = 'new';
    tokens.add('new');
    await Future<void>.delayed(Duration.zero);

    expect(container.read(mediaHeadersProvider), {
      'authorization': 'Bearer new',
    });
  });
}
