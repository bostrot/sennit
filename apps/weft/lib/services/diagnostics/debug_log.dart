/// A small log on the device, for "Send debug log".
///
/// Nothing here leaves the phone: the file is only ever read by the settings
/// row that shows it to the user and hands it to the share sheet. Every line
/// goes through [scrubLogLine] before it is kept, so the file on disk holds no
/// content, ids, tokens or keys either.
///
/// Each part of the app that runs on its own — the UI, the built-in
/// connection's daemon, a push woken from nothing, the calendar job — writes
/// a file of its own ([DebugLogRole]), so two engines never fight over one
/// file. A file that reaches its cap is moved aside to `.1` and started again,
/// which keeps the last stretch of each: for the UI, about its last two or
/// three sessions; all of it together stays under two megabytes.
///
/// Logging must never cost the app anything it would notice: lines are
/// buffered and written a few seconds later in one go, a burst beyond a few
/// hundred lines a second is dropped and counted, and every failure is
/// swallowed. An error that is about to end the process is written at once.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart' show Level, LogEvent, Logs;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'log_scrubber.dart';

/// Who is writing: one file per kind of engine.
enum DebugLogRole {
  ui(512 * 1024),
  daemon(128 * 1024),
  push(128 * 1024),
  calendar(64 * 1024),
  tasks(64 * 1024);

  const DebugLogRole(this.cap);

  /// Bytes before the file is moved aside. The moved-aside copy is kept, so a
  /// role holds at most twice this.
  final int cap;
}

/// The folder under app support that holds the logs.
const String kDebugLogFolder = 'logs';

/// MetricKit's crash summaries, written there by the iOS app delegate.
const String kAppleDiagnosticsFile = 'apple-diagnostics.log';

/// The process-wide log of one engine. See the library comment.
class DebugLog {
  DebugLog._(this.role);

  static DebugLog? _current;

  /// This engine's log, once [install] ran.
  static DebugLog? get current => _current;

  final DebugLogRole role;
  File? _file;
  int _size = 0;
  final List<String> _pending = [];
  Timer? _flushTimer;
  bool _flushing = false;

  // The burst guard: lines in the current second, and those dropped.
  int _windowStart = 0;
  int _inWindow = 0;
  int _dropped = 0;

  static const _maxPending = 2000;
  static const _maxPerSecond = 200;
  static const _flushDelay = Duration(seconds: 3);

  /// Starts this engine's log and feeds it from `debugPrint`, the Matrix SDK
  /// and the framework's and the platform's error hooks. Earlier handlers
  /// still run. Safe to call more than once; only the first counts.
  ///
  /// Nothing on the web: there is no file to keep, and the browser has its
  /// own console.
  static void install(DebugLogRole role, {String? version}) {
    if (kIsWeb || _current != null) return;
    final log = _current = DebugLog._(role);
    try {
      log._hook();
      log.add(
        '--- session start · ${role.name}'
        '${version == null ? '' : ' · $version'} · '
        '${Platform.operatingSystem} ${Platform.operatingSystemVersion} ---',
      );
      unawaited(log._open());
    } on Object {
      // A log that cannot start is no reason for the app not to.
    }
  }

  void _hook() {
    final print = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      print(message, wrapWidth: wrapWidth);
      if (message != null) add(message);
    };

    Logs().onLog = (LogEvent event) {
      // Info and worse; debug and verbose are the SDK's chatter.
      if (event.level.index > Level.info.index) return;
      add(
        _withStack(
          event.exception == null
              ? event.title
              : '${event.title} - ${event.exception}',
          event.stackTrace,
        ),
        level: event.level.name,
      );
    };

    final flutterHandler = FlutterError.onError;
    FlutterError.onError = (details) {
      // The exception and where, not the whole report: its widget
      // descriptions can quote the text on screen.
      add(
        _withStack(
          'FlutterError (${details.library ?? 'unknown'}): '
          '${_safe(details.exceptionAsString)}',
          details.stack,
        ),
        level: 'error',
      );
      flushNow();
      flutterHandler?.call(details);
    };

    final platformHandler = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (error, stack) {
      add(
        _withStack('Uncaught: ${_safe(() => '$error')}', stack),
        level: 'error',
      );
      flushNow();
      return platformHandler?.call(error, stack) ?? false;
    };
  }

  /// Keeps [message], scrubbed, with the time and [level].
  void add(String message, {String level = 'info'}) {
    try {
      final now = DateTime.now();
      final ms = now.millisecondsSinceEpoch;
      if (ms - _windowStart >= 1000) {
        _windowStart = ms;
        _inWindow = 0;
      }
      if (++_inWindow > _maxPerSecond || _pending.length >= _maxPending) {
        _dropped++;
        return;
      }
      if (_dropped > 0) {
        _pending.add('${_stamp(now)} warn  ($_dropped lines dropped)');
        _dropped = 0;
      }
      _pending.add(
        '${_stamp(now)} ${level.padRight(5)} ${scrubLogLine(message)}',
      );
      _flushTimer ??= Timer(_flushDelay, () => unawaited(flush()));
    } on Object {
      // Never let a log line take the app down.
    }
  }

  Future<void> _open() async {
    try {
      final dir = Directory(
        p.join((await getApplicationSupportDirectory()).path, kDebugLogFolder),
      );
      await dir.create(recursive: true);
      final file = File(p.join(dir.path, '${role.name}.log'));
      _size = file.existsSync() ? file.lengthSync() : 0;
      _file = file;
      await flush();
    } on Object {
      // No folder, no log; lines stay in memory up to the cap.
    }
  }

  /// Writes what is buffered. Lines are kept in memory until the file is
  /// known.
  Future<void> flush() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    final file = _file;
    if (file == null || _flushing || _pending.isEmpty) return;
    _flushing = true;
    try {
      final text = '${_pending.join('\n')}\n';
      _pending.clear();
      await _rotateIfFull(file, text.length);
      await file.writeAsString(text, mode: FileMode.append);
      _size += text.length;
    } on Object {
      // Dropped; the next flush tries again with new lines.
    } finally {
      _flushing = false;
    }
  }

  /// Writes what is buffered before returning: for an error that may be the
  /// process's last.
  void flushNow() {
    final file = _file;
    if (file == null || _pending.isEmpty) return;
    try {
      _flushTimer?.cancel();
      _flushTimer = null;
      final text = '${_pending.join('\n')}\n';
      _pending.clear();
      if (_size + text.length > role.cap) {
        final aside = File('${file.path}.1');
        if (aside.existsSync()) aside.deleteSync();
        if (file.existsSync()) file.renameSync(aside.path);
        _size = 0;
      }
      file.writeAsStringSync(text, mode: FileMode.append);
      _size += text.length;
    } on Object {
      // As in [flush].
    }
  }

  Future<void> _rotateIfFull(File file, int adding) async {
    if (_size + adding <= role.cap) return;
    final aside = File('${file.path}.1');
    if (aside.existsSync()) aside.deleteSync();
    if (file.existsSync()) await file.rename(aside.path);
    _size = 0;
  }

  static String _stamp(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.'
        '${t.millisecond.toString().padLeft(3, '0')}';
  }

  static String _safe(String Function() describe) {
    try {
      return describe();
    } on Object catch (error) {
      return '<${error.runtimeType}>';
    }
  }

  /// [message] and the first frames of [stack]: enough to find the place,
  /// without twenty lines of framework.
  static String _withStack(String message, StackTrace? stack) {
    if (stack == null) return message;
    final frames = stack.toString().trimRight().split('\n');
    const keep = 25;
    return [
      message,
      ...frames.take(keep),
      if (frames.length > keep) '… ${frames.length - keep} more frames',
    ].join('\n');
  }
}

/// Every log file on the device, oldest first within each role, with a line
/// naming each. Empty when there is none.
Future<String> readDebugLogs() async {
  if (kIsWeb) return '';
  await DebugLog.current?.flush();
  final dir = Directory(
    p.join((await getApplicationSupportDirectory()).path, kDebugLogFolder),
  );
  final out = StringBuffer();
  Future<void> section(String title, File file) async {
    if (!file.existsSync()) return;
    final text = await file.readAsString();
    if (text.trim().isEmpty) return;
    out
      ..writeln('===== $title =====')
      ..writeln(text.trimRight())
      ..writeln();
  }

  for (final role in DebugLogRole.values) {
    await section(
      '${role.name} (older)',
      File(p.join(dir.path, '${role.name}.log.1')),
    );
    await section(role.name, File(p.join(dir.path, '${role.name}.log')));
  }
  // Written by native code, so it is scrubbed here rather than on the way in.
  final apple = File(p.join(dir.path, kAppleDiagnosticsFile));
  if (apple.existsSync()) {
    final text = scrubLogLines(await apple.readAsString());
    if (text.trim().isNotEmpty) {
      out
        ..writeln('===== crash diagnostics (MetricKit) =====')
        ..writeln(text.trimRight())
        ..writeln();
    }
  }
  return out.toString();
}

/// [scrubLogLine] for text of many lines, line by line.
String scrubLogLines(String text) =>
    text.split('\n').map(scrubLogLine).join('\n');
