import 'package:flutter/foundation.dart';

/// The synchronous work a bubble or a chat row does as it scrolls into view,
/// counted and timed so a test can hold it to a budget.
///
/// Each name is one expensive call made on the UI thread per item: parsing a
/// message's body, running the date detector over it. A scroll that does one
/// of them more often than once per item, or one that suddenly costs ten times
/// what it did, is the regression `test/perf/` is there to catch — the chat
/// that stuttered after #135 did nothing more often, it only ran the date
/// detector slowly.
///
/// Debug builds only, and only while a test has called [record]: a release
/// build's [measure] is the call it wraps and nothing else.
abstract final class HotPath {
  static bool _recording = false;
  static final Map<String, int> _calls = {};
  static final Map<String, int> _micros = {};

  /// Clears every count and starts counting.
  @visibleForTesting
  static void record() {
    _calls.clear();
    _micros.clear();
    _recording = true;
  }

  /// Stops counting; the counts stay readable.
  @visibleForTesting
  static void stop() => _recording = false;

  /// How many times [name] ran since [record].
  @visibleForTesting
  static int calls(String name) => _calls[name] ?? 0;

  /// The time [name] took since [record], in microseconds.
  @visibleForTesting
  static int micros(String name) => _micros[name] ?? 0;

  /// Runs [body], counted and timed under [name] while recording.
  static T measure<T>(String name, T Function() body) {
    if (!kDebugMode || !_recording) return body();
    final clock = Stopwatch()..start();
    try {
      return body();
    } finally {
      _calls[name] = (_calls[name] ?? 0) + 1;
      _micros[name] = (_micros[name] ?? 0) + clock.elapsedMicroseconds;
    }
  }
}
