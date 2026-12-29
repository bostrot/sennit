import 'dart:async';

import 'package:flutter/foundation.dart';

/// Something a background process opens once and every message shares: the
/// message index, and the client over it.
///
/// Only a success is kept. An opening that failed closes what it had open,
/// and the next one to ask tries again — a phone that was locked or a file
/// that was busy is a passing thing, and the process can live for hours. It
/// never tries on its own ([KeepTrying] does), and there is never a second one open or opening:
/// whoever asks meanwhile gets the same answer, and a new opening waits until
/// the one before it is closed.
class SharedOpening<T> {
  /// [close] closes what an opening gave, or, given null, what a failed one
  /// left behind.
  SharedOpening({
    required Future<T> Function() open,
    required Future<void> Function(T? opened) close,
    this.pause = const Duration(seconds: 2),
  }) : _open = open,
       _close = close;

  final Future<T> Function() _open;
  final Future<void> Function(T? opened) _close;

  /// The least time between a failure and the next try. Whoever asks sooner
  /// waits for the rest of it.
  final Duration pause;

  Future<T>? _current;
  Future<void>? _closing;
  Future<void>? _rest;

  Future<T> call() => _current ??= _start();

  /// Whether it is open, once an opening that is going on is over. Opens
  /// nothing itself.
  Future<bool> get isOpen async {
    try {
      final current = _current;
      await current;
      return current != null;
    } on Object {
      return false;
    }
  }

  Future<T> _start() {
    late final Future<T> started;
    return started = () async {
      await _closing;
      await _rest;
      try {
        return await _open();
      } on Object {
        await _closeQuietly(null);
        _rest = Future<void>.delayed(pause);
        // Unless it was released, and another one started, in the meantime.
        if (identical(_current, started)) _current = null;
        rethrow;
      }
    }();
  }

  /// Closes what is open, or is opening just now, and returns once it is. The
  /// next one to ask opens it again.
  Future<void> release() async {
    if (_current case final current?) {
      _current = null;
      _closing = () async {
        final T opened;
        try {
          opened = await current;
        } on Object {
          // It has closed itself.
          return;
        }
        await _closeQuietly(opened);
      }();
    }
    await _closing;
  }

  Future<void> _closeQuietly(T? opened) async {
    try {
      await _close(opened);
    } on Object catch (error) {
      debugPrint('weft: background: not closed cleanly: ${error.runtimeType}');
    }
  }
}

/// Repeats an attempt until it succeeds, for a process nobody will ask again.
///
/// One attempt at a time. The pause after a failure doubles from [first] up to
/// what [most] says for that failure, so that a passing fault costs seconds and a lasting one no battery
/// worth mentioning.
class KeepTrying {
  KeepTrying(
    this._attempt, {
    this.first = const Duration(seconds: 15),
    this.most = _fiveMinutes,
  });

  /// True when there is nothing left to try.
  final Future<bool> Function() _attempt;
  final Duration first;
  final Duration Function() most;

  static Duration _fiveMinutes() => const Duration(minutes: 5);

  final _stopped = Completer<void>();

  /// Comes back when an attempt succeeded, or after [stop].
  Future<void> run() async {
    var pause = first;
    while (!_stopped.isCompleted) {
      if (await _attempt() || _stopped.isCompleted) return;
      final limit = most();
      if (pause > limit) pause = limit;
      final over = Completer<void>();
      final timer = Timer(pause, over.complete);
      await Future.any([over.future, _stopped.future]);
      timer.cancel();
      pause *= 2;
    }
  }

  /// No attempt begins after this. One that is going on is let finish.
  void stop() {
    if (!_stopped.isCompleted) _stopped.complete();
  }
}
