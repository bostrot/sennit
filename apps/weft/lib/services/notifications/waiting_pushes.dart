import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:weft_matrix/weft_matrix.dart' show MatrixPushPayload;

import 'notification_channels.dart';
import 'notification_presentation.dart' show stableNotificationId;

/// The one notification that stands for every message whose own could not be
/// made yet.
abstract interface class NeutralNotice {
  Future<void> show();
  Future<void> cancel();
}

/// Pushes that came while the message index did not open, or while another
/// process had the Matrix client and did not take them.
///
/// Who wrote, what, and whether that chat is muted are all behind a key the
/// device's key store does not give out. So a push is written down, by its
/// ids and nothing else, and one quiet "New message" stands for all of them.
/// As soon as the index opens, [settle] takes that down and has each one
/// decided on like any other push: shown properly, or not at all.
class WaitingPushes {
  /// [words] is what the notice says, in the app's language.
  WaitingPushes({
    required String Function() words,
    NeutralNotice? notice,
    Future<Directory> Function()? folder,
  }) : _notice = notice ?? _LocalNeutralNotice(words),
       _folder = folder ?? getApplicationSupportDirectory;

  final NeutralNotice _notice;
  final Future<Directory> Function() _folder;

  /// Beyond this the oldest go; the inbox has the messages either way.
  static const int _most = 50;

  Future<File> _file() async =>
      File(p.join((await _folder()).path, 'waiting_pushes.json'));

  /// Notes [data] and lets the notice stand. A push that only says a chat was
  /// read elsewhere takes that chat's off again.
  ///
  /// [quietly] leaves the notice out, for one that is most likely shown
  /// properly in a moment. True when [data] is on the list now.
  Future<bool> add(Map<String, Object?> data, {bool quietly = false}) async {
    final payload = MatrixPushPayload.fromJson(data);
    final roomId = payload?.roomId;
    if (payload == null || roomId == null) return false;
    final file = await _file();
    final waiting = _read(file);
    if (payload.isClearing) {
      waiting.removeWhere((push) => push['room_id'] == roomId);
    } else {
      final eventId = payload.eventId;
      waiting
        ..removeWhere((push) => push['event_id'] == eventId)
        ..add({'room_id': roomId, 'event_id': eventId});
      if (waiting.length > _most) {
        waiting.removeRange(0, waiting.length - _most);
      }
    }
    await _write(file, waiting);
    if (payload.isClearing) return false;
    if (!quietly) await _notice.show();
    return true;
  }

  /// Whether [data] still waits: no process has seen to it since [add].
  Future<bool> holds(Map<String, Object?> data) async {
    final eventId = MatrixPushPayload.fromJson(data)?.eventId;
    return _read(await _file()).any((push) => push['event_id'] == eventId);
  }

  /// Takes [data] off again, which was seen to some other way.
  Future<void> remove(Map<String, Object?> data) async {
    final eventId = MatrixPushPayload.fromJson(data)?.eventId;
    final file = await _file();
    final waiting = _read(file);
    final before = waiting.length;
    waiting.removeWhere((push) => push['event_id'] == eventId);
    if (waiting.length < before) await _write(file, waiting);
  }

  /// In one step, because another process may read it at any moment.
  Future<void> _write(File file, List<Map<String, Object?>> waiting) async {
    if (waiting.isEmpty) {
      if (file.existsSync()) file.deleteSync();
      return _notice.cancel();
    }
    File('${file.path}.${identityHashCode(this)}')
      ..writeAsStringSync(jsonEncode(waiting), flush: true)
      ..renameSync(file.path);
  }

  /// The index is open: every waiting push goes to [handle], and the notice
  /// goes. One that fails does not keep the others.
  Future<void> settle(
    Future<void> Function(Map<String, Object?> push) handle,
  ) async {
    try {
      final file = await _file();
      if (!file.existsSync()) return;
      // Out of the way first, so that one another process adds just now is
      // not deleted unread.
      final taken = file.renameSync('${file.path}.taken');
      final waiting = _read(taken);
      taken.deleteSync();
      await _notice.cancel();
      for (final push in waiting) {
        try {
          await handle(push);
        } on Object catch (error) {
          debugPrint('weft: a waiting push failed: ${error.runtimeType}');
        }
      }
    } on Object catch (error) {
      debugPrint('weft: waiting pushes: ${error.runtimeType}');
    }
  }

  static List<Map<String, Object?>> _read(File file) {
    try {
      if (!file.existsSync()) return [];
      final list = jsonDecode(file.readAsStringSync());
      return [
        if (list is List)
          for (final push in list)
            if (push is Map) push.cast<String, Object?>(),
      ];
    } on Object {
      // Cut off while it was written.
      return [];
    }
  }
}

class _LocalNeutralNotice implements NeutralNotice {
  _LocalNeutralNotice(this._words);

  final String Function() _words;
  final _plugin = FlutterLocalNotificationsPlugin();
  static final int _id = stableNotificationId('index|waiting');

  @override
  Future<void> show() async {
    // Made here as well: this can be the first thing a new process posts.
    await _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(_channel);
    await _plugin.show(
      id: _id,
      // l10n-ignore: the app's own name, never translated.
      title: 'Sennit',
      body: _words(),
      // Without a sound: whether the chat is muted or the hour is quiet is
      // not known either.
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _channel.id,
          _channel.name,
          channelDescription: _channel.description,
          importance: Importance.low,
          priority: Priority.low,
          icon: '@mipmap/ic_launcher',
          silent: true,
          onlyAlertOnce: true,
        ),
        iOS: const DarwinNotificationDetails(presentSound: false),
        macOS: const DarwinNotificationDetails(presentSound: false),
        linux: const LinuxNotificationDetails(suppressSound: true),
      ),
    );
  }

  AndroidNotificationChannel get _channel => weftNotificationChannels()
      .firstWhere((channel) => channel.id == kBackgroundChannelId);

  @override
  Future<void> cancel() => _plugin.cancel(id: _id);
}

/// Runs [boot] until it gives something or [silent] says that the key store is
/// not what it failed on, for [within] at most. [onSilence] is called once,
/// after the first attempt that failed on it.
Future<T?> bootWhenKeyAnswers<T>(
  Future<T?> Function() boot, {
  required bool Function() silent,
  required Duration within,
  Future<void> Function()? onSilence,
  Duration pause = const Duration(seconds: 2),
}) async {
  var over = false;
  final limit = Timer(within, () => over = true);
  try {
    for (var told = false; ; told = true) {
      final booted = await boot();
      if (booted != null || !silent()) return booted;
      if (!told) await onSilence?.call();
      if (over) return null;
      await Future<void>.delayed(pause);
      if (over) return null;
    }
  } finally {
    limit.cancel();
  }
}
