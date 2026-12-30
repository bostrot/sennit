import 'dart:async';

import 'package:flutter/foundation.dart';

/// One thing to ask a model for the start tab.
class NowJob {
  const NowJob(this.key, this.run, {this.urgent = false});

  /// What it is about: a chat and the message in it. Asked once per key.
  final String key;

  /// Does it. The future it is given completes when the answer is no longer
  /// wanted.
  final Future<Object?> Function(Future<void> cancel) run;

  /// Whether the user is looking at the card it is for.
  final bool urgent;
}

/// Does what the start tab wants from a model one after the other, since a
/// model on the phone or at home takes minutes and serves one at a time.
///
/// What is done stays done for its key. What is no longer wanted is
/// cancelled, and so is work ahead when the card in front needs something.
/// Holds answers in memory only.
class NowWork extends ChangeNotifier {
  /// How many answers are kept.
  static const int _kept = 60;

  final Map<String, Object?> _done = {};
  List<NowJob> _wanted = const [];
  NowJob? _running;
  Completer<void>? _cancel;
  bool _disposed = false;

  bool isDone(String key) => _done.containsKey(key);

  /// What came of [key]; null while it has not, and when nothing did.
  Object? operator [](String key) => _done[key];

  /// Lets [key] be asked again.
  void forget(String key) => _done.remove(key);

  /// Says what is wanted now, the most important first, in place of what was
  /// wanted before.
  void want(List<NowJob> jobs) {
    _wanted = jobs;
    final running = _running;
    if (running == null) return _next();
    final first = _open.firstOrNull;
    final overtaken =
        first != null &&
        first.urgent &&
        !running.urgent &&
        first.key != running.key;
    if (overtaken || !jobs.any((job) => job.key == running.key)) {
      final cancel = _cancel;
      if (cancel != null && !cancel.isCompleted) cancel.complete();
    }
  }

  Iterable<NowJob> get _open => _wanted.where((job) => !isDone(job.key));

  void _next() {
    if (_disposed || _running != null) return;
    final job = _open.firstOrNull;
    if (job == null) return;
    _running = job;
    unawaited(_do(job, _cancel = Completer<void>()));
  }

  Future<void> _do(NowJob job, Completer<void> cancel) async {
    // Past the build that asked for it.
    await null;
    Object? answer;
    if (!cancel.isCompleted) {
      try {
        answer = await job.run(cancel.future);
      } on Object catch (error) {
        // Its type only: a message could hold what was asked.
        debugPrint('weft: start tab: ${error.runtimeType}');
      }
    }
    _running = null;
    _cancel = null;
    if (_disposed) return;
    if (!cancel.isCompleted) {
      _done[job.key] = answer;
      while (_done.length > _kept) {
        _done.remove(_done.keys.first);
      }
      notifyListeners();
    }
    _next();
  }

  @override
  void dispose() {
    _disposed = true;
    final cancel = _cancel;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
    super.dispose();
  }
}
