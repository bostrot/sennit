import 'dart:async';

import 'package:flutter/foundation.dart';

import 'companion_tools.dart';

/// A tool being used, for the "Using …" line.
typedef CompanionToolActivity = ({
  /// The tool's own name, which the screen has a word for when it is one of
  /// Sennit's.
  String tool,

  /// What a server calls it, and the server; null for Sennit's own.
  String? label,
  String? server,
});

/// What the user said to a call.
enum CompanionToolDecision { once, always, no }

/// A call waiting for the user's yes.
@immutable
class CompanionToolQuestion {
  const CompanionToolQuestion({
    required this.id,
    required this.activity,
    required this.arguments,
    this.changed = false,
    this.sennitData = false,
    this.canAllowAlways = false,
  });

  final int id;
  final CompanionToolActivity activity;

  /// Everything that would be sent, as readable JSON.
  final String arguments;

  /// Asked because the server changed the tool.
  final bool changed;

  /// Asked, whatever was allowed before, because the model has something from
  /// Sennit in front of it.
  final bool sennitData;

  /// Whether "always" is an answer: for a server's tool, not for Sennit's.
  final bool canAllowAlways;
}

/// Where a running answer and the screen meet: what is being used now, what
/// is being asked, and the button that stops it.
///
/// The answers come in through [decide] and [stop], which only the screen
/// calls. Nothing the model writes gets here.
class CompanionToolDesk extends ChangeNotifier {
  CompanionToolActivity? _activity;
  CompanionToolQuestion? _question;
  Completer<CompanionToolDecision>? _deciding;
  Completer<void>? _stop;
  int _questions = 0;
  bool _disposed = false;

  CompanionToolActivity? get activity => _activity;
  CompanionToolQuestion? get question => _question;

  /// Whether an answer with tools is being written.
  bool get running => _stop != null;

  /// Starts an answer, stopping one still running, and returns what
  /// completes when it is stopped.
  Completer<void> start() {
    stop();
    final stopped = _stop = Completer<void>();
    _notify();
    return stopped;
  }

  /// The answer that [start] returned [stopped] for is done.
  void finish(Completer<void> stopped) {
    if (!identical(_stop, stopped)) return;
    _stop = null;
    _activity = null;
    _close(CompanionToolDecision.no);
    _notify();
  }

  /// Stops the running answer and whatever tool it is using.
  void stop() {
    final running = _stop;
    if (running == null) return;
    // First, so whoever hears that the question is closed knows why.
    if (!running.isCompleted) running.complete();
    finish(running);
  }

  /// Shows [activity] on the "Using …" line, or takes it away.
  void show(CompanionToolActivity? activity) {
    _activity = activity;
    _notify();
  }

  /// Asks the user about a call. No answer in time is a no.
  Future<CompanionToolDecision> ask({
    required CompanionToolActivity activity,
    required String arguments,
    bool changed = false,
    bool sennitData = false,
    bool canAllowAlways = false,
    Duration timeout = kCompanionApprovalTimeout,
  }) async {
    if (!running) return CompanionToolDecision.no;
    _close(CompanionToolDecision.no);
    final deciding = _deciding = Completer<CompanionToolDecision>();
    _question = CompanionToolQuestion(
      id: ++_questions,
      activity: activity,
      arguments: arguments,
      changed: changed,
      sennitData: sennitData,
      canAllowAlways: canAllowAlways,
    );
    _notify();
    final timer = Timer(timeout, () {
      if (identical(_deciding, deciding)) {
        _close(CompanionToolDecision.no);
        _notify();
      }
    });
    try {
      return await deciding.future;
    } finally {
      timer.cancel();
    }
  }

  /// The user's answer to the question with [id]. One to a question that is
  /// gone does nothing.
  void decide(int id, CompanionToolDecision decision) {
    if (_question?.id != id) return;
    _close(decision);
    _notify();
  }

  void _close(CompanionToolDecision decision) {
    _question = null;
    final deciding = _deciding;
    _deciding = null;
    if (deciding != null && !deciding.isCompleted) deciding.complete(decision);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    stop();
    _disposed = true;
    super.dispose();
  }
}
