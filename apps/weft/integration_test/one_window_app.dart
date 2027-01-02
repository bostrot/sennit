import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:path_provider/path_provider.dart';
import 'package:weft/app/first_start.dart';
import 'package:weft/app/matrix_database_keys.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/main.dart' as app;
import 'package:weft/services/background/background_work.dart';
import 'package:weft/services/notifications/client_lease.dart';
import 'package:weft/services/notifications/kept_replies.dart';
import 'package:weft/services/sync/store_sync_local.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// Sennit as it is, for `tooling/scripts/one_window_device.py`: signs in to a
/// local test server at the first start and prints what the script cannot see
/// from outside. Every line begins with "WINDOW".
const _server = String.fromEnvironment(
  'WEFT_HOMESERVER',
  defaultValue: 'http://10.0.2.2:8008',
);

void say(String line) => debugPrint('WINDOW $line');

/// Says what Android hands to the app.
class _Binding extends WidgetsFlutterBinding {
  @override
  BinaryMessenger createBinaryMessenger() =>
      _Listening(super.createBinaryMessenger());
}

class _Listening implements BinaryMessenger {
  _Listening(this._messenger);

  static const _channel = 'com.bostrot.weft/intents';
  static const _codec = StandardMethodCodec();

  final BinaryMessenger _messenger;

  void _arrived(Object? intent) {
    if (intent is! Map) return;
    say('ARRIVED ${intent['type']} ${intent['url'] ?? intent['text'] ?? ''}');
  }

  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    final answer = _messenger.send(channel, message);
    if (channel != _channel ||
        _codec.decodeMethodCall(message).method != 'getInitialIntent') {
      return answer;
    }
    return answer?.then((data) {
      if (data != null) _arrived(_codec.decodeEnvelope(data));
      return data;
    });
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) =>
      _messenger.setMessageHandler(
        channel,
        channel != _channel || handler == null
            ? handler
            : (message) {
                _arrived(_codec.decodeMethodCall(message).arguments);
                return handler(message);
              },
      );

  @override
  // ignore: deprecated_member_use
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    PlatformMessageResponseCallback? callback,
    // ignore: deprecated_member_use
  ) => _messenger.handlePlatformMessage(channel, data, callback);
}

Future<void> _signIn(File signedIn) async {
  final stores = await WeftStores.open(encryptOld: true);
  final session = WeftMatrixSession(
    databaseKeys: KeychainMatrixDatabaseKeys(stores.secrets),
    mayStartOver: true,
  );
  await session.initialize();
  await session.checkHomeserver(_server);
  await session.loginWithPassword(
    username: 'alice',
    password: 'weft-test-password',
  );
  await Future<void>.delayed(const Duration(seconds: 5));
  await session.client.dispose();
  FirstStart(stores.settings).finish(DateTime.now());
  stores.dispose();
  signedIn.writeAsStringSync('');
  say('SIGNED IN');
  exit(0);
}

Future<void> main(List<String> args) async {
  _Binding();
  final window = args.isEmpty;
  final who = window ? 'app' : args.first;
  say('ENGINE $who');
  final files = await getApplicationSupportDirectory();
  final signedIn = File('${files.path}/one_window_signed_in');
  if (window && !signedIn.existsSync()) {
    try {
      return await _signIn(signedIn);
    } on Object catch (error) {
      say('SIGN-IN FAILED $error');
      rethrow;
    }
  }

  /// Asked for by the script, once.
  bool asked(String what) {
    final file = File('${files.path}/$what');
    if (!window || !file.existsSync()) return false;
    file.deleteSync();
    return true;
  }

  var last = '';
  WeftStores? stores;
  Timer.periodic(const Duration(seconds: 1), (_) async {
    if (!window) return;
    const privacy = MethodChannel('com.bostrot.weft/privacy');
    unawaited(privacy.invokeMethod<void>('setScreenShield', {'on': false}));
    final client = await appClientAlive();
    if (client) stores ??= await WeftStores.open();
    final settings = stores?.settings;
    final now = settings == null
        ? 'STATE client=$client'
        : 'STATE client=$client drafts=${{for (final MapEntry(:key, :value) in settings.all().entries)
                if (key.startsWith(StoreSyncLocal.draftPrefix)) value}} kept=${{for (final reply in KeptReplies(settings).all) '${reply.state.name}:${reply.text}'}}'
              .replaceAll('\n', '|');
    if (now != last) say(now);
    last = now;
    if (asked('pick')) unawaited(openFiles());
    if (asked('locate')) {
      try {
        final here = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            timeLimit: Duration(seconds: 20),
          ),
        );
        say('POSITION ${here.latitude.round()} ${here.longitude.round()}');
      } on Object catch (error) {
        say('NO POSITION ${error.runtimeType}');
      }
    }
    if (asked('long_task')) {
      final task = ProviderContainer()
          .read(backgroundWorkProvider)
          .begin('Test', fraction: 0);
      Timer(
        const Duration(seconds: 100),
        () => task.end(BackgroundWorkEnd.done),
      );
    }
  });
  app.main(args);
}
