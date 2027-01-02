import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_remote/weft_remote.dart'
    show PairingException, PairingFailure;

import '../../app/localisation.dart';
import '../../app/settings_paths.dart';
import '../../services/web/phone_connection.dart' as phone;
import '../../services/web/phone_connection_errors.dart';

/// Runs number matching and reports the code to show.
typedef PairByNumber =
    Future<void> Function({required void Function(String code) onCode});

/// Sennit Web's front door: shown until this browser reaches its phone.
///
/// A browser that is not paired yet pairs here by number matching: "Connect"
/// makes the phone ask, this page shows a code, and the user picks the same
/// one on the phone. The QR code in the phone's settings stays the other way.
class ConnectPhoneScreen extends StatefulWidget {
  const ConnectPhoneScreen({
    super.key,
    required this.problem,
    required this.onRetry,
    this.isTrying = false,
    this.pair = phone.pairWithPhone,
    this.wakes,
    this.isOnRelay,
  });

  final PhoneConnectionProblem problem;

  /// Connects again — after pairing, with the token the phone handed over.
  final VoidCallback onRetry;

  /// Whether it is connecting right now.
  final bool isTrying;

  final PairByNumber pair;

  /// Each time the page may have its connection back; `pageWakes` if null.
  final Stream<void>? wakes;

  /// Whether this page came over a relay; the page's own answer if null.
  final bool? isOnRelay;

  /// How long until a page tries again at a phone with too many connections.
  /// Up to twice as long, so that many tabs do not all come at once.
  static const Duration retryAfter = Duration(seconds: 5);

  /// The longest such pause for a phone that does not answer: each one is
  /// twice as long as the one before.
  static const Duration longestPause = Duration(minutes: 2);

  @override
  State<ConnectPhoneScreen> createState() => _ConnectPhoneScreenState();
}

enum _Step { idle, asking, showing }

class _ConnectPhoneScreenState extends State<ConnectPhoneScreen> {
  _Step _step = _Step.idle;
  String? _code;
  PairingFailure? _failure;
  Duration? _wait;
  PhoneConnectionProblem? _problem;
  Timer? _retry;
  late final StreamSubscription<void> _waking;

  /// How often in a row the phone did not answer.
  int _unanswered = 0;

  /// The page woke while it was connecting, which may have come too early.
  bool _wokeMeanwhile = false;

  /// Asked for a try that [ConnectPhoneScreen.isTrying] does not tell of yet.
  /// A page nobody sees is not built again until somebody does.
  bool _isStarting = false;

  @override
  void initState() {
    super.initState();
    _waking = (widget.wakes ?? phone.pageWakes).listen((_) => _wake());
    _tryAgainLater();
  }

  void _wake() {
    if (widget.problem != PhoneConnectionProblem.unreachable) return;
    _unanswered = 0;
    if (widget.isTrying || _isStarting) {
      _wokeMeanwhile = true;
    } else {
      _start();
    }
  }

  /// Tries again, unless it is about to already.
  void _start() {
    _retry?.cancel();
    if (_isStarting) return;
    _isStarting = true;
    widget.onRetry();
  }

  @override
  void didUpdateWidget(ConnectPhoneScreen old) {
    super.didUpdateWidget(old);
    // Over before anybody saw it begin.
    final isOver = _isStarting && !widget.isTrying;
    _isStarting = false;
    if (isOver ||
        old.problem != widget.problem ||
        old.isTrying != widget.isTrying) {
      _tryAgainLater();
    }
  }

  @override
  void dispose() {
    _retry?.cancel();
    unawaited(_waking.cancel());
    super.dispose();
  }

  void _tryAgainLater() {
    _retry?.cancel();
    final again = switch (widget.problem) {
      PhoneConnectionProblem.crowded ||
      PhoneConnectionProblem.unreachable => _start,
      _ when _problem == PhoneConnectionProblem.crowded => () => unawaited(
        _connect(),
      ),
      _ => null,
    };
    if (again == null || widget.isTrying) return;
    var pause = ConnectPhoneScreen.retryAfter;
    if (widget.problem == PhoneConnectionProblem.unreachable) {
      if (_wokeMeanwhile) {
        pause = Duration.zero;
      } else {
        for (
          var i = 0;
          i < _unanswered && pause < ConnectPhoneScreen.longestPause;
          i++
        ) {
          pause *= 2;
        }
        if (pause > ConnectPhoneScreen.longestPause) {
          pause = ConnectPhoneScreen.longestPause;
        }
        _unanswered++;
      }
    } else {
      _unanswered = 0;
    }
    _wokeMeanwhile = false;
    _retry = Timer(pause * (1 + Random().nextDouble()), again);
  }

  Future<void> _connect() async {
    _retry?.cancel();
    setState(() {
      _step = _Step.asking;
      _code = null;
      _failure = null;
      _wait = null;
      _problem = null;
    });
    try {
      await widget.pair(
        onCode: (code) {
          if (mounted) {
            setState(() {
              _step = _Step.showing;
              _code = code;
            });
          }
        },
      );
      if (mounted) _start();
    } on PairingException catch (e) {
      if (mounted) {
        setState(() {
          _step = _Step.idle;
          _failure = e.failure;
          _wait = e.wait;
        });
      }
    } on PhoneConnectionException catch (e) {
      if (mounted) {
        setState(() {
          // Not by itself once the phone's user was asked.
          _problem = _step == _Step.showing
              ? PhoneConnectionProblem.unreachable
              : e.problem;
          _step = _Step.idle;
        });
        _tryAgainLater();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final notPaired = widget.problem == PhoneConnectionProblem.notPaired;
    final body = switch (widget.problem) {
      PhoneConnectionProblem.notPaired => l10n.sennitWebConnectNotPaired(
        SettingsPaths.sennitWeb(l10n),
      ),
      PhoneConnectionProblem.unreachable => l10n.sennitWebConnectUnreachable,
      PhoneConnectionProblem.crowded => l10n.sennitWebConnectCrowded,
      PhoneConnectionProblem.versionMismatch => l10n.sennitWebConnectVersion,
    };
    final failure = _problem != null
        ? _problem == PhoneConnectionProblem.crowded
              ? l10n.sennitWebConnectCrowded
              : l10n.sennitWebConnectUnreachable
        : switch (_failure) {
            null => null,
            PairingFailure.busy when _wait != null => l10n.sennitWebPairWait(
              (_wait!.inSeconds / 60).ceil().clamp(1, 60),
            ),
            PairingFailure.mismatch => l10n.sennitWebPairMismatch,
            PairingFailure.declined => l10n.sennitWebPairDeclined,
            PairingFailure.timeout => l10n.sennitWebPairTimeout,
            PairingFailure.busy => l10n.sennitWebPairBusy,
            PairingFailure.unavailable => l10n.sennitWebPairUnavailable(
              SettingsPaths.sennitWeb(l10n),
            ),
            PairingFailure.protocol ||
            PairingFailure.commitment ||
            PairingFailure.crypto => l10n.sennitWebPairFailed,
          };

    final Widget content;
    if (_step == _Step.showing && _code != null) {
      content = Column(
        key: const ValueKey('code'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            l10n.sennitWebConnectPickOnPhone,
            style: context.text.titleMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: WeftSpace.lg),
          Semantics(
            liveRegion: true,
            child: SelectionContainer.disabled(
              child: Text(
                _code!,
                style: context.text.displaySmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                  fontWeight: FontWeight.w600,
                  color: context.colors.primary,
                  letterSpacing: 2,
                ),
              ),
            ),
          ),
          const SizedBox(height: WeftSpace.lg),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: WeftSpace.sm),
              Flexible(
                child: Text(
                  l10n.sennitWebConnectWaitingPhone,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ],
      );
    } else {
      content = Column(
        key: const ValueKey('intro'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            notPaired
                ? Icons.phonelink_lock_rounded
                : Icons.phonelink_off_rounded,
            size: 48,
            color: context.colors.primary,
          ),
          const SizedBox(height: WeftSpace.lg),
          Text(
            l10n.sennitWebConnectTitle,
            style: context.text.titleLarge,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: WeftSpace.sm),
          Text(
            body,
            textAlign: TextAlign.center,
            style: context.text.bodyMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
          if (widget.problem == PhoneConnectionProblem.unreachable &&
              (widget.isOnRelay ?? phone.isOnRelay)) ...[
            const SizedBox(height: WeftSpace.sm),
            Text(
              l10n.sennitWebConnectNewAddress,
              textAlign: TextAlign.center,
              style: context.text.bodyMedium?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ],
          if (failure != null) ...[
            const SizedBox(height: WeftSpace.md),
            Text(
              failure,
              textAlign: TextAlign.center,
              style: context.text.bodyMedium?.copyWith(
                color: context.colors.error,
              ),
            ),
          ],
          const SizedBox(height: WeftSpace.xl),
          if (notPaired)
            FilledButton.icon(
              icon: _step == _Step.asking
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.link_rounded, size: 18),
              label: Text(l10n.sennitWebConnectButton),
              onPressed: _step == _Step.idle
                  ? () => unawaited(_connect())
                  : null,
            )
          else
            FilledButton(
              onPressed: widget.isTrying ? null : _start,
              child: Text(l10n.settingsTryAgain),
            ),
        ],
      );
    }

    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(WeftSpace.xl),
            child: AnimatedSwitcher(
              duration: WeftMotion.normal,
              child: content,
            ),
          ),
        ),
      ),
    );
  }
}
