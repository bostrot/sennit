import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:weft/services/notifications/notification_channels.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft/services/notifications/notification_service.dart';
import 'package:weft_domain/weft_domain.dart' show ChatNetwork;
import 'package:weft_matrix/weft_matrix.dart';

/// The device around a process without the app: folders, a keychain and
/// notifications.
class BackgroundDevice {
  BackgroundDevice() {
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      ..setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        (call) async {
          if (call.method == 'show') {
            final notice = call.arguments as Map;
            shown.add(notice['id']);
            titles.add(notice['title']);
            bodies.add(notice['body']);
          }
          if (call.method == 'cancel') {
            cancelled.add((call.arguments as Map)['id']);
          }
          return call.method == 'initialize' ? true : null;
        },
      )
      ..setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => folder.path,
      )
      ..setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        _keychain,
      );
  }

  final Directory folder = Directory.systemTemp.createTempSync('background');
  late final File index = File(p.join(folder.path, 'weft', 'weft.db'));

  /// The ids of the notifications shown.
  final shown = <Object?>[];

  /// What they said.
  final titles = <Object?>[], bodies = <Object?>[];

  /// The ids of those taken back.
  final cancelled = <Object?>[];

  /// How often the index's key was asked for.
  int asked = 0;

  /// Whether the keychain refuses just now.
  bool Function() locked = () => false;

  final _secrets = <String, String>{};

  Future<Object?> _keychain(MethodCall call) async {
    final arguments = (call.arguments as Map?) ?? const {};
    final key = '${arguments['key']}';
    if (call.method == 'read' && key.contains('index')) asked++;
    if (locked()) throw PlatformException(code: 'locked');
    switch (call.method) {
      case 'read':
        return _secrets[key];
      case 'write':
        _secrets[key] = '${arguments['value']}';
      case 'containsKey':
        return _secrets.containsKey(key);
      case 'readAll':
        return _secrets;
    }
    return null;
  }

  /// Puts something in the index's place that is one to no key.
  void damageIndex() => index
    ..createSync(recursive: true)
    ..writeAsBytesSync(List.filled(8192, 7));

  void dispose() => folder.deleteSync(recursive: true);
}

/// A signed-in session over [client], without the encryption library.
class BackgroundSession extends WeftMatrixSession {
  BackgroundSession(this.client);

  @override
  final sdk.Client client;

  @override
  bool get isInitialized => true;

  @override
  Future<WeftSessionState> initialize() async => WeftSessionState.ready;
}

/// A reply typed into the notification of [roomId].
NotificationActivation replyTo(String roomId, String text) =>
    NotificationActivation(
      payload: NotificationPayload(
        link: 'weft://chat/$roomId',
        chatId: roomId,
        roomId: roomId,
        eventId: r'$asked',
        network: ChatNetwork.matrix,
      ),
      actionId: WeftNotificationActions.reply,
      input: text,
    );

/// [BackgroundSession]'s client. It has an account and never calls a server.
class BackgroundClient extends sdk.Client {
  BackgroundClient(sdk.DatabaseApi database)
    : super('background', database: database);

  @override
  String? get userID => '@me:example.org';

  /// The messages that went to the server, by their text.
  final sent = <Object?>[];

  bool closed = false;

  @override
  Future<void> dispose({bool closeDatabase = true}) {
    closed = true;
    return super.dispose(closeDatabase: closeDatabase);
  }

  /// Holds a message on its way to the server.
  Completer<void>? sending;

  @override
  Future<String> sendMessage(
    String roomId,
    String eventType,
    String txnId,
    Map<String, Object?> body,
  ) async {
    sent.add(body['body']);
    await sending?.future;
    return '\$sent_${sent.length}';
  }
}
