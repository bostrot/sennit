import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_matrix/weft_matrix.dart';

import '../data/chat_repository.dart';
import 'providers.dart';
import 'session_providers.dart';
import 'stores.dart';

/// A container for invented chats, over [stores] in memory.
///
/// Nothing in it reads the account or what is stored on this device, and
/// nothing done in it reaches the app around it. Whoever makes one disposes
/// of it and of [stores].
ProviderContainer apartContainer({
  required WeftStores stores,
  required ChatRepository repository,
  required DateTime Function() clock,
}) => ProviderContainer(
  overrides: [
    storesProvider.overrideWithValue(stores),
    storesBootstrapProvider.overrideWith((ref) async => stores),
    // The app's own session is running behind this. Starting another here
    // put a second client on its database and, on leaving this page,
    // closed it under the app.
    matrixSessionProvider.overrideWith((ref) {
      final session = WeftMatrixSession(
        databaseOverride: () =>
            throw StateError('Invented chats have no account'),
      );
      ref.onDispose(session.dispose);
      return session;
    }),
    sessionBootstrapProvider.overrideWithValue(
      const AsyncData(WeftSessionState.loggedOut),
    ),
    sessionStateProvider.overrideWithValue(
      const AsyncData(WeftSessionState.loggedOut),
    ),
    chatRepositoryProvider.overrideWithValue(repository),
    clockProvider.overrideWithValue(clock),
    catchingUpProvider.overrideWith((ref) => Stream.value(false)),
  ],
);
