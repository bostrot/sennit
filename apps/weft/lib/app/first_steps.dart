import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import '../services/notifications/call_apps.dart';
import 'account_keys_setup.dart';
import 'providers.dart';
import 'stores.dart';

/// Whether Sennit runs on a phone, which most likely holds the accounts too.
bool get runsOnPhone =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// What this device keeps about the time after connecting a messenger.
class AfterConnecting {
  const AfterConnecting(this._settings);

  final SettingsStore _settings;

  /// How long the card with the first steps stays if nobody touches it.
  static const Duration stepsStay = Duration(days: 14);

  /// Whether the steps against double alerts have had their page.
  bool get quietOffered => _settings.getBool(WeftSettings.quietAppsOffered);
  void noteQuietOffered() =>
      _settings.setBool(WeftSettings.quietAppsOffered, value: true);

  bool get quietDone => _settings.getBool(WeftSettings.quietAppsDone);
  void noteQuietDone() =>
      _settings.setBool(WeftSettings.quietAppsDone, value: true);

  /// The first messenger is connected: the first steps may show.
  void startSteps(DateTime now) => _settings.setString(
    WeftSettings.firstStepsSince,
    now.toIso8601String().substring(0, 10),
  );

  void endSteps() => _settings.remove(WeftSettings.firstStepsSince);

  bool stepsOpen(DateTime now) {
    final since = DateTime.tryParse(
      _settings.getString(WeftSettings.firstStepsSince) ?? '',
    );
    return since != null && now.difference(since) < stepsStay;
  }
}

/// Pages out of other parts of the app that the time after connecting leads
/// to.
class AfterConnectingParts {
  const AfterConnectingParts({
    required this.quietApp,
    required this.recoveryKey,
    required this.messengers,
  });

  /// The steps that silence one messenger's own app but for its calls.
  final Widget Function(InstalledCallApp app) quietApp;
  final WidgetBuilder recoveryKey;
  final WidgetBuilder messengers;
}

/// Bound in `main.dart`; without it nothing is offered.
final afterConnectingPartsProvider = Provider<AfterConnectingParts?>(
  (ref) => null,
);

/// One of the first things worth doing in Sennit.
enum FirstStep { connect, quiet, recoveryKey, next }

/// The first steps with whether each is done, and the messengers' apps that
/// can be silenced. Null when the card is not to be shown.
typedef FirstSteps = ({
  Map<FirstStep, bool> steps,
  List<ChatNetwork> connected,
  InstalledCallApp? quiet,
});

/// The app of a connected messenger to begin silencing with, on a phone.
final _quietAppProvider = FutureProvider.autoDispose<InstalledCallApp?>((
  ref,
) async {
  if (!runsOnPhone) return null;
  final networks = ref.watch(connectedNetworksProvider);
  final installed = await ref
      .watch(callAppSettingsProvider)
      .installed(networks);
  return installed.firstOrNull;
});

/// Null before the first messenger is connected, once everything on the list
/// is done, when it was put away, and two weeks on.
final firstStepsProvider = Provider.autoDispose<FirstSteps?>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null || ref.watch(afterConnectingPartsProvider) == null) {
    return null;
  }
  final after = AfterConnecting(settings);
  if (!after.stepsOpen(ref.watch(clockProvider)())) return null;
  final connected = ref.watch(connectedNetworksProvider).toList()
    ..sort((a, b) => a.index.compareTo(b.index));
  if (connected.isEmpty) return null;
  final quiet = ref.watch(_quietAppProvider).value;
  final steps = {
    FirstStep.connect: true,
    if (quiet != null || after.quietDone) FirstStep.quiet: after.quietDone,
    // Only while there is one to save: whether an account without one has it
    // written down, or none at all, is not known here.
    if (ref.watch(keptRecoveryKeyProvider).value != null)
      FirstStep.recoveryKey: false,
    FirstStep.next: connected.length > 1,
  };
  if (steps.values.every((done) => done)) return null;
  return (steps: steps, connected: connected, quiet: quiet);
});
