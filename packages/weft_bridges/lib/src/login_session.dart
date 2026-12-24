import 'dart:async';

import 'backend.dart';
import 'models.dart';

/// Where a login attempt currently stands.
enum BridgeLoginStatus {
  idle,
  running,
  waitingForUser,
  waitingForRemote,
  complete,
  failed,
}

/// Why an attempt stopped or is held, as a value the app words.
///
/// A package has no translations (see `docs/architecture/l10n-pipeline.md`), so
/// what the session knows about a failure leaves it as one of these plus the
/// bridge's own error code, and the screen picks the sentence.
enum BridgeLoginProblem {
  /// The bridge refused or failed; [BridgeLoginSession.errorCode] and
  /// [BridgeLoginSession.error] say how.
  bridge,

  /// A value the user typed was rejected; the step is still open.
  invalidInput,

  /// The other device never confirmed.
  timedOut,

  /// The user (or the screen going away) abandoned the attempt.
  cancelled,

  /// The bridge asked for a step type this build cannot show.
  unsupportedStep,

  /// The bridge could not be reached for a while. The sign-in may still be
  /// going on there: [BridgeLoginSession.resume] picks it up again.
  connectionLost,

  /// The bridge no longer has this sign-in, and no account came of it.
  ended,
}

/// One answer to a wait, and which request it came from.
typedef _WaitAnswer = ({int request, LoginStep? step, BridgeException? error});

/// Drives one login attempt through a bridge's declarative flow.
///
/// The bridge decides what the steps are; this only sequences them and holds
/// the state the UI renders. That separation is what lets a bridge add a new
/// field, or a whole new flow, without a Weft release.
///
/// A request cut while it waits says nothing about the sign-in. The person has
/// usually just switched to the network's app to confirm it, and the phone
/// closed the connection of the app they left. So the session first asks the
/// bridge whether the account is there now, then goes on waiting with the same
/// sign-in, and reports a failure only once the bridge says there is one.
/// What a bridge does with a cut request depends on its age:
///
/// * mautrix-go 0.34 and later keep the sign-in going and remember how it
///   ended, so asking again answers everything;
/// * 0.33 keeps it going too, but answers "Login not found" once it is over;
/// * older ones cancel it.
///
/// In the last two only the list of accounts tells a success from an end,
/// which is why the accounts from before the sign-in are looked up first.
class BridgeLoginSession {
  BridgeLoginSession({
    required BridgeLoginBackend client,
    required this.flowId,
    this.reloginId,
    this.pollInterval = const Duration(seconds: 2),
    this.maxWait = const Duration(minutes: 10),
    this.reconnectFor = const Duration(minutes: 2),
  }) : _client = client;

  final BridgeLoginBackend _client;
  final String flowId;

  /// The account being signed in again, when this is a reconnect.
  final String? reloginId;

  /// How long to pause before re-asking a bridge that answered a wait with
  /// exactly what it said last time. A bridgev2 wait is a long poll and never
  /// does that; an older bridge or a stub might, and a tight loop of requests
  /// is the wrong way to find out.
  final Duration pollInterval;

  /// How long to wait for the remote side before giving up altogether.
  ///
  /// The bridge refreshes its own QR codes and gives up on its own schedule;
  /// this is only the backstop for a bridge that never answers, so the screen
  /// cannot spin for ever.
  final Duration maxWait;

  /// How long to keep trying to reach the bridge again after the connection
  /// was lost, before saying so and leaving it to the person.
  final Duration reconnectFor;

  /// How long to ask for the accounts when the person is waiting for a button
  /// they pressed.
  static const _quickCheck = Duration(seconds: 8);

  final _controller = StreamController<BridgeLoginSession>.broadcast();

  LoginStep? _step;
  String? _loginId;
  String? _userLoginId;
  BridgeLoginStatus _status = BridgeLoginStatus.idle;
  String? _error;
  String? _errorCode;
  BridgeFailure? _failure;
  BridgeLoginProblem? _problem;
  int _refreshes = 0;
  int _stepNumber = 0;
  bool _cancelled = false;

  /// The accounts the bridge had before this sign-in, or null when it did not
  /// say. An account that was there already proves nothing.
  Map<String, BridgeLoginState>? _before;

  /// Whether an answer of the bridge was lost, so that the account may be
  /// connected without this session knowing.
  bool _interrupted = false;
  bool _reconnecting = false;
  DateTime? _lostSince;

  /// Completed to have the wait look at the bridge again; see [recheck].
  Completer<void>? _nudge;

  /// The bridge being told the attempt is abandoned, once [cancel] sent it.
  Future<void>? _cancelSent;

  /// The pause between two polls of a waiting step, as something that can be
  /// interrupted.
  ///
  /// `Future.delayed` cannot be cancelled, so a login abandoned while its QR
  /// code was on screen left a timer running and a suspended loop waiting on
  /// it — which a widget test reports as a pending timer and a phone reports
  /// as a wakeup it did not need.
  Timer? _delay;
  Completer<void>? _wake;

  /// Emits this session whenever anything the UI shows has changed.
  Stream<BridgeLoginSession> get updates => _controller.stream;

  LoginStep? get currentStep => _step;
  BridgeLoginStatus get status => _status;

  /// The bridge's own words about what went wrong, or this package's English
  /// fallback when it had none.
  String? get error => _error;

  /// The bridge's error code (`FI.MAU.WHATSAPP.LOGIN_TIMEOUT`…), when it sent
  /// one — the key the app's friendlier sentences are looked up by.
  String? get errorCode => _errorCode;

  /// A transport failure this package described itself.
  BridgeFailure? get failure => _failure;

  BridgeLoginProblem? get problem => _problem;

  /// How many times the code on screen has been replaced by a fresh one.
  int get refreshes => _refreshes;

  /// Which step of the flow is on screen, counting from 1; 0 before the
  /// bridge has sent the first.
  ///
  /// A refreshed QR code is the same step, and so is a step the bridge sends
  /// again with a "try again" line. What it is for is knowing whether there is
  /// a step to go back to: the bridge's login process only ever goes forward,
  /// so going back means starting it again, and from the second step that is
  /// exactly one step back.
  int get stepNumber => _stepNumber;

  /// Completes once the bridge has been told about a [cancel], or at once
  /// when there was nothing to tell it.
  ///
  /// A new attempt started straight after a cancel can otherwise reach the
  /// bridge first and be refused as "already in progress".
  Future<void> get settled => _cancelSent ?? Future<void>.value();

  /// The login process id, set once the bridge has started the attempt.
  String? get loginId => _loginId;

  /// The remote account the bridge now holds, set on completion.
  String? get userLoginId => _userLoginId;

  bool get isComplete => _status == BridgeLoginStatus.complete;

  /// Whether the connection is gone and the session is trying to get it back.
  bool get reconnecting => _reconnecting;

  /// Whether [resume] can pick this sign-in up where the connection was lost.
  bool get canResume =>
      !_cancelled &&
      _status == BridgeLoginStatus.failed &&
      _problem == BridgeLoginProblem.connectionLost &&
      _step?.type == LoginStepType.displayAndWait;

  /// Begins the flow and advances to the first step needing attention.
  Future<void> start() async {
    _status = BridgeLoginStatus.running;
    _clearError();
    _emit();

    try {
      if (_client.waitsOverRequest) {
        _before = await _accounts();
        if (_cancelled) return;
      }
      final step = await _client.startLogin(flowId, reloginId: reloginId);
      await _apply(step);
    } on BridgeException catch (e) {
      _fail(e);
    }
  }

  /// Submits the values for a [LoginStepType.userInput] step.
  ///
  /// Validates against the bridge's own patterns first, so a mistyped phone
  /// number is caught locally rather than costing a round trip and, on some
  /// networks, a rate-limit penalty.
  Future<void> submitInput(Map<String, String> values) async {
    final step = _step;
    if (step == null || step.type != LoginStepType.userInput) {
      throw StateError('No input step is awaiting submission');
    }

    final invalid = step.fields
        .where((f) => !f.validate(values[f.id] ?? ''))
        .map((f) => f.name)
        .toList();
    if (invalid.isNotEmpty) {
      _error = 'Check these fields: ${invalid.join(', ')}';
      _errorCode = null;
      _failure = null;
      _problem = BridgeLoginProblem.invalidInput;
      _status = BridgeLoginStatus.waitingForUser;
      _emit();
      return;
    }

    _status = BridgeLoginStatus.running;
    _clearError();
    _emit();

    try {
      final next = await _submit(step, 'user_input', {
        for (final field in step.fields)
          if ((values[field.id] ?? '').trim().isNotEmpty || !field.optional)
            field.id: field.clean(values[field.id] ?? ''),
      });
      if (next != null) await _apply(next);
    } on BridgeException catch (e) {
      // A value the bridge rejected with the step still open — the bot chat
      // keeps asking for the same field after "Invalid value" — goes back to
      // the form with the reason, not to a dead end.
      if (e.errorCode == BridgeException.invalidInputCode) {
        _error = e.message;
        _errorCode = e.errorCode;
        _problem = BridgeLoginProblem.invalidInput;
        _status = BridgeLoginStatus.waitingForUser;
        _emit();
        return;
      }
      _fail(e);
    }
  }

  /// Submits harvested cookies for a [LoginStepType.cookies] step.
  Future<void> submitCookies(Map<String, String> cookies) async {
    final step = _step;
    if (step == null || step.type != LoginStepType.cookies) {
      throw StateError('No cookie step is awaiting submission');
    }

    _status = BridgeLoginStatus.running;
    _emit();

    try {
      final next = await _submit(step, 'cookies', cookies);
      if (next != null) await _apply(next);
    } on BridgeException catch (e) {
      _fail(e);
    }
  }

  /// Submits [step], repeating it after a lost connection where the bridge
  /// can tell a repeat from a second try. Null once the session has settled
  /// without a next step.
  ///
  /// Without a transaction id a repeat could send a second code or a second
  /// sign-in, so then only the list of accounts is asked.
  Future<LoginStep?> _submit(
    LoginStep step,
    String stepType,
    Map<String, Object?> body,
  ) async {
    final deadline = DateTime.now().add(maxWait);
    while (true) {
      try {
        return await _client.submitStep(
          loginId: _loginId ?? '',
          stepId: step.stepId,
          stepType: stepType,
          txnId: step.txnId,
          body: body,
        );
      } on BridgeException catch (e) {
        if (_cancelled) return null;
        if (!_client.waitsOverRequest) rethrow;
        if (!_isLost(e)) {
          if (!_interrupted && !_isGone(e)) rethrow;
          await _settleFailure(e);
          return null;
        }
        if (!await _reconnect(e)) return null;
        if (step.txnId == null || !DateTime.now().isBefore(deadline)) {
          _end(e);
          return null;
        }
        await _sleep(pollInterval);
        if (_cancelled) return null;
      }
    }
  }

  /// Looks at the bridge again now, rather than when the open request ends.
  ///
  /// For when the app comes back to the front: the request may have died
  /// without the socket noticing, and the person has most likely just
  /// confirmed the sign-in elsewhere.
  void recheck() {
    if (!_client.waitsOverRequest) return;
    _lostSince = null;
    if (canResume) {
      unawaited(resume());
      return;
    }
    final nudge = _nudge;
    if (nudge != null && !nudge.isCompleted) nudge.complete();
    if (_reconnecting) _stopWaiting();
  }

  /// Goes on with the sign-in the connection was lost for.
  Future<void> resume() async {
    final step = _step;
    if (!canResume || step == null) return;
    _status = BridgeLoginStatus.waitingForRemote;
    _clearError();
    _lostSince = null;
    _emit();
    await _waitUntilAdvanced(step, checkFirst: true);
  }

  /// Whether the account got connected although the attempt stopped, in which
  /// case the session is complete.
  ///
  /// To be asked before another attempt is started in this one's place. Costs
  /// nothing unless an answer of the bridge was lost.
  Future<bool> connectedAfterAll() async {
    if (isComplete) return true;
    if (!_interrupted || _cancelled) return false;
    final account = await _newAccount(_quickCheck);
    if (_cancelled || account == null) return false;
    _completeWith(account);
    return true;
  }

  /// Abandons the attempt. Safe to call at any point.
  void cancel() {
    if (_cancelled) return;
    // One given up on for a lost answer may still be going on at the bridge.
    final mayStillRun =
        _interrupted && _problem != BridgeLoginProblem.bridge && !isComplete;
    _cancelled = true;
    _stopWaiting();
    if (_status != BridgeLoginStatus.complete) {
      final loginId = _loginId;
      if (loginId != null &&
          (mayStillRun || _status != BridgeLoginStatus.failed)) {
        // Tell the bridge, so the next attempt is not refused as "already in
        // progress". Fire and forget: the user has already left.
        final sent = _cancelSent = _client
            .cancelLogin(loginId)
            .catchError((_) {});
        unawaited(sent);
      }
      _reconnecting = false;
      _status = BridgeLoginStatus.failed;
      _problem ??= BridgeLoginProblem.cancelled;
      _error ??= 'Cancelled';
      _emit();
    }
  }

  Future<void> dispose() async {
    _cancelled = true;
    _stopWaiting();
    await _controller.close();
  }

  /// Sleeps for [duration], or until the attempt is abandoned.
  Future<void> _sleep(Duration duration) {
    final wake = Completer<void>();
    _wake = wake;
    _delay = Timer(duration, () {
      _delay = null;
      _wake = null;
      if (!wake.isCompleted) wake.complete();
    });
    return wake.future;
  }

  /// Ends any sleep in progress, releasing the loop waiting on it.
  void _stopWaiting() {
    _delay?.cancel();
    _delay = null;
    final wake = _wake;
    _wake = null;
    if (wake != null && !wake.isCompleted) wake.complete();
    if (_cancelled) {
      final nudge = _nudge;
      if (nudge != null && !nudge.isCompleted) nudge.complete();
    }
  }

  /// Moves to [step], polling on the user's behalf when the bridge is simply
  /// waiting for the remote side.
  Future<void> _apply(LoginStep step) async {
    if (_cancelled) return;
    if (step.stepId != _step?.stepId) _stepNumber++;
    _step = step;
    _loginId ??= step.loginId;

    switch (step.type) {
      case LoginStepType.complete:
        _userLoginId = step.userLoginId ?? reloginId;
        _status = BridgeLoginStatus.complete;
        _emit();

      case LoginStepType.userInput:
      case LoginStepType.cookies:
        _status = BridgeLoginStatus.waitingForUser;
        _emit();

      case LoginStepType.displayAndWait:
        _status = BridgeLoginStatus.waitingForRemote;
        _emit();
        await _waitUntilAdvanced(step);

      case LoginStepType.unsupported:
        _problem = BridgeLoginProblem.unsupportedStep;
        _error =
            'This bridge asked for a login step Sennit does not understand '
            '("${step.raw['type']}").';
        _status = BridgeLoginStatus.failed;
        _emit();
    }
  }

  /// Waits on a step until the bridge moves on or [maxWait] elapses.
  ///
  /// A loop rather than recursion: a WhatsApp QR refreshes every twenty
  /// seconds for as long as the screen is open, and each refresh used to be
  /// one more frame on the stack.
  ///
  /// [checkFirst] looks for the account before asking the bridge to wait.
  Future<void> _waitUntilAdvanced(
    LoginStep waiting, {
    bool checkFirst = false,
  }) async {
    var deadline = DateTime.now().add(maxWait);
    var current = waiting;
    var request = 0;
    var lostInARow = 0;

    // More than one while a request that may be dead is still open: its answer
    // counts if it comes, and a bridge that serves one wait at a time would
    // otherwise give the next code to a request nobody listens to.
    final open = <int, Future<_WaitAnswer>>{};
    void ask() {
      if (open.length > 2) unawaited(open.remove(open.keys.first));
      final id = request++;
      open[id] = _wait(current, id);
    }

    // The app may have slept past the deadline, with the sign-in confirmed in
    // the meantime. Time enough to find out, whatever the clock says.
    void allowForSleep() {
      final least = DateTime.now().add(reconnectFor);
      if (deadline.isBefore(least)) deadline = least;
    }

    if (checkFirst && !await _reconnect(null)) return;

    while (!_cancelled && DateTime.now().isBefore(deadline)) {
      if (open.isEmpty) ask();
      final nudge = _nudge = Completer<void>();
      final answer = await Future.any<_WaitAnswer?>([
        ...open.values,
        nudge.future.then((_) => null),
      ]);
      if (_cancelled) return;

      if (answer == null) {
        allowForSleep();
        if (!await _reconnect(null)) return;
        ask();
        continue;
      }
      unawaited(open.remove(answer.request));

      final error = answer.error;
      if (error != null) {
        if (!_isLost(error)) return _settleFailure(error);
        // A newer request took this one's place already.
        if (answer.request < request - 1) continue;
        // A long poll that outlived the client's patience is not a failure —
        // nothing happened yet. Ask again; a bridgev2 bridge answers a repeat
        // of the same wait with the same pending step.
        if (_client.waitsOverRequest) {
          if (lostInARow == 0) allowForSleep();
          if (!await _reconnect(error)) return;
          // The bridge is there and still cuts every wait: not in a tight loop.
          if (lostInARow++ > 0) await _sleep(_backoff(lostInARow));
          if (_cancelled) return;
        }
        ask();
        continue;
      }
      lostInARow = 0;

      final next = answer.step!;
      final sameStep =
          next.stepId == current.stepId &&
          next.type == LoginStepType.displayAndWait;
      if (!sameStep) return _apply(next);

      final refreshed = next.displayData != current.displayData;
      // Kept even when it looks the same: its transaction id is what the next
      // wait has to name.
      _step = current = next;
      if (refreshed) {
        // A refreshed code: the old one may have expired, so it has to reach
        // the screen now.
        _refreshes++;
        _emit();
        continue;
      }
      await _sleep(pollInterval);
    }

    if (!_cancelled && !await connectedAfterAll() && !_cancelled) {
      _problem = BridgeLoginProblem.timedOut;
      _error = 'The bridge did not respond in time. The code may have expired.';
      _status = BridgeLoginStatus.failed;
      _emit();
    }
  }

  /// One wait on [step], with a failure as an answer rather than thrown: it
  /// may come after nobody is listening any more.
  Future<_WaitAnswer> _wait(LoginStep step, int request) async {
    try {
      final next = await _client.waitForStep(
        loginId: _loginId ?? '',
        stepId: step.stepId,
        txnId: step.txnId,
      );
      return (request: request, step: next, error: null);
    } on BridgeException catch (e) {
      return (request: request, step: null, error: e);
    }
  }

  /// Whether [e] means the answer never arrived, rather than that it was no.
  bool _isLost(BridgeException e) => switch (e.failure) {
    BridgeFailure.timeout => true,
    // A proxy in front of the bridge cuts a long wait with a 504, and answers
    // 502 or 503 while the bridge restarts.
    BridgeFailure.unreachable ||
    BridgeFailure.unavailable => _client.waitsOverRequest,
    _ => false,
  };

  /// Whether [e] says that the bridge has this sign-in no longer, or moved on
  /// to a step it does not name.
  static bool _isGone(BridgeException e) {
    final code = e.errorCode?.toUpperCase() ?? '';
    return code == 'M_NOT_FOUND' ||
        code == 'M_BAD_STATE' ||
        code.endsWith('LOGIN_LOST') ||
        code.endsWith('LOGIN_CANCELLED') ||
        code.endsWith('LOGIN_ALREADY_FINISHED');
  }

  /// Ends the session over [e], unless the account is there: after a lost
  /// answer "Login not found" is also what a finished sign-in says.
  Future<void> _settleFailure(BridgeException e) async {
    final gone = _client.waitsOverRequest && _isGone(e);
    if (gone) _interrupted = true;
    if (await connectedAfterAll() || _cancelled) return;
    gone ? _end(e) : _fail(e);
  }

  /// Ends a sign-in that cannot go on, with the bridge itself in order.
  void _end(BridgeException e) {
    _error = e.message;
    _errorCode = e.errorCode;
    _failure = null;
    _problem = BridgeLoginProblem.ended;
    _status = BridgeLoginStatus.failed;
    _emit();
  }

  /// Gets hold of the bridge again and asks whether the account is there now.
  ///
  /// True when the bridge answers and it is not, so the sign-in goes on;
  /// false once the session has settled. [cause] is the error that lost the
  /// connection, or null when nothing is known to be wrong.
  Future<bool> _reconnect(BridgeException? cause) async {
    if (cause != null) _interrupted = true;
    var last = cause;
    for (var attempt = 1; ; attempt++) {
      if (_cancelled) return false;
      try {
        final account = _connectedIn((await _client.whoami()).logins);
        if (_cancelled) return false;
        if (account != null) {
          _completeWith(account);
          return false;
        }
        break;
      } on BridgeException catch (e) {
        if (_cancelled) return false;
        // It answered, if not with the accounts: the wait will tell more.
        if (!_isLost(e)) break;
        _interrupted = true;
        last = e;
      }
      final since = _lostSince ??= DateTime.now();
      if (DateTime.now().difference(since) >= reconnectFor) {
        _reconnecting = false;
        _lostSince = null;
        _fail(last, BridgeLoginProblem.connectionLost);
        return false;
      }
      if (!_reconnecting) {
        _reconnecting = true;
        _emit();
      }
      await _sleep(_backoff(attempt));
    }
    _lostSince = null;
    if (_reconnecting) {
      _reconnecting = false;
      _emit();
    }
    return true;
  }

  /// [pollInterval], doubled with every attempt up to eight times.
  Duration _backoff(int attempt) =>
      pollInterval * (1 << (attempt - 1).clamp(0, 3));

  /// The bridge's accounts by id, or null when it did not say.
  Future<Map<String, BridgeLoginState>?> _accounts() async {
    try {
      final whoami = await _client.whoami();
      return {for (final login in whoami.logins) login.id: login.state};
    } on BridgeException {
      return null;
    }
  }

  Future<String?> _newAccount(Duration timeout) async {
    try {
      return _connectedIn((await _client.whoami().timeout(timeout)).logins);
    } on BridgeException {
      return null;
    } on TimeoutException {
      return null;
    }
  }

  /// The account this sign-in connected, if [logins] has it: one that was not
  /// there before, or one that was signed out and no longer is.
  String? _connectedIn(List<BridgeLogin> logins) {
    final before = _before;
    if (before == null) return null;
    for (final login in logins) {
      if (!before.containsKey(login.id)) {
        if (login.state != BridgeLoginState.badCredentials) return login.id;
      } else if (login.isActive &&
          before[login.id] == BridgeLoginState.badCredentials) {
        return login.id;
      }
    }
    return null;
  }

  void _completeWith(String account) {
    _userLoginId = account;
    _reconnecting = false;
    _clearError();
    _status = BridgeLoginStatus.complete;
    _emit();
  }

  void _clearError() {
    _error = null;
    _errorCode = null;
    _failure = null;
    _problem = null;
  }

  void _fail(
    BridgeException e, [
    BridgeLoginProblem problem = BridgeLoginProblem.bridge,
  ]) {
    _error = e.message;
    _errorCode = e.errorCode;
    _failure = e.failure;
    _problem = problem;
    _status = BridgeLoginStatus.failed;
    _emit();
  }

  void _emit() {
    if (!_controller.isClosed) _controller.add(this);
  }
}
