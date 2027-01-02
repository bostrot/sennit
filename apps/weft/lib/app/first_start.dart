import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

/// Where this device is in the first start: the pages between signing in and
/// the chat list, once per install and once per account created on it.
///
/// All of it stays on this device; see [kSettingsExcludedFromBackup].
class FirstStart {
  const FirstStart(this._settings);

  final SettingsStore _settings;

  /// Whether its pages are still to be shown.
  bool get open =>
      createdHere || !_settings.getBool(WeftSettings.onboardingDone);

  /// Whether the account was created here, rather than signed in to.
  bool get createdHere => _settings.getBool(WeftSettings.createdHere);

  int get page => _settings.getInt(WeftSettings.firstStartPage) ?? 0;
  set page(int value) => _settings.setInt(WeftSettings.firstStartPage, value);

  /// Notes that the account being signed in to is a new one. Said before the
  /// server is asked, because the pages follow within the answer; taken back
  /// with [notCreated].
  ///
  /// A new user starts with Clean, somebody who used Sennit here before keeps
  /// what they had.
  void creating() {
    if (newHere) {
      _settings.setString(WeftSettings.designDefault, _newDesign.id);
    }
    _settings
      ..setBool(WeftSettings.createdHere, value: true)
      ..remove(WeftSettings.firstStartPage);
  }

  static const WeftDesign _newDesign = WeftDesign.clean;

  /// Whether nobody has used Sennit or chosen a design here yet.
  bool get newHere =>
      !_settings.getBool(WeftSettings.onboardingDone) &&
      _settings.getString(WeftSettings.design) == null;

  /// What the app looks like once somebody has an account here; [now] is what
  /// it looks like today.
  WeftDesign designAhead(WeftDesign now) => newHere ? _newDesign : now;

  void notCreated() {
    _settings.remove(WeftSettings.createdHere);
    if (!_settings.getBool(WeftSettings.onboardingDone)) {
      _settings.remove(WeftSettings.designDefault);
    }
  }

  /// The chat list is next. What can wait, waits for a later day.
  void finish(DateTime now) => _settings
    ..setBool(WeftSettings.onboardingDone, value: true)
    ..remove(WeftSettings.createdHere)
    ..remove(WeftSettings.firstStartPage)
    ..setString(WeftSettings.firstStartEndedOn, _day(now))
    ..setBool(WeftSettings.contactsOffered, value: true)
    // The designs have just been shown.
    ..setBool(WeftSettings.designNoteClosed, value: true);

  /// Whether today is another day than the one the first start ended on.
  bool laterDay(DateTime now) =>
      !open && _settings.getString(WeftSettings.firstStartEndedOn) != _day(now);

  static String _day(DateTime at) =>
      '${at.year}-${'${at.month}'.padLeft(2, '0')}'
      '-${'${at.day}'.padLeft(2, '0')}';
}

/// What the first start shows out of other parts of the app.
class FirstStartParts {
  const FirstStartParts({
    required this.inboxPreview,
    required this.messengers,
    required this.callApps,
    required this.notificationSettings,
    required this.explainPush,
  });

  /// The chat list in one design, with invented chats.
  final Widget Function(WeftDesign design) inboxPreview;

  /// The messengers the server can connect. Told once one is connected.
  final Widget Function(VoidCallback onConnected) messengers;

  /// How the other apps keep ringing for calls.
  final WidgetBuilder callApps;

  /// The other ways to be told about messages.
  final WidgetBuilder notificationSettings;

  /// What a notification sends to whom, in full. True for Sennit's gateway,
  /// false for another way, null for no answer.
  final Future<bool?> Function(BuildContext context) explainPush;
}

/// Bound in `main.dart`.
final firstStartPartsProvider = Provider<FirstStartParts>(
  (ref) => throw UnimplementedError('bound in main.dart'),
);
