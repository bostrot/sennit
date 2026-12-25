import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import '../notifications/notification_presentation.dart'
    show stableNotificationId;
import 'sign_in_notices.dart';

/// An account on a chat network whose sign-in the network ended.
@immutable
class LostSignIn {
  const LostSignIn({
    required this.network,
    required this.loginId,
    this.accountName,
    this.botUserId,
    this.eventId,
    this.told = false,
    this.confirmed = true,
  });

  final ChatNetwork network;

  /// The account on the bridge: what signing in again is asked for with.
  final String loginId;

  /// The account as its owner knows it: a phone number or a handle.
  final String? accountName;

  final String? botUserId;

  /// The bridge's message about it: what a notification the iOS service
  /// extension posted is found by.
  final String? eventId;

  /// Whether the user has been told, by a notification or by the notice above
  /// the chats.
  final bool told;

  /// Whether the bridge was given a moment to take it back.
  final bool confirmed;

  String get key => '${network.id}|$loginId';

  /// The link that opens this account's sign-in.
  String get link => Uri(
    scheme: 'weft',
    host: 'bridges',
    path: '/signin',
    queryParameters: {'network': network.id, 'login': loginId},
  ).toString();

  LostSignIn copyWith({
    String? accountName,
    String? botUserId,
    String? eventId,
    bool? told,
    bool? confirmed,
  }) => LostSignIn(
    network: network,
    loginId: loginId,
    accountName: accountName ?? this.accountName,
    botUserId: botUserId ?? this.botUserId,
    eventId: eventId ?? this.eventId,
    told: told ?? this.told,
    confirmed: confirmed ?? this.confirmed,
  );

  Map<String, Object?> toJson() => {
    'network': network.id,
    'login': loginId,
    'name': ?accountName,
    'bot': ?botUserId,
    'event': ?eventId,
    'told': told,
    'confirmed': confirmed,
  };

  static LostSignIn? fromJson(Object? json) {
    if (json is! Map) return null;
    final network = ChatNetwork.fromId(json['network'] as String? ?? '');
    final login = json['login'];
    if (network == ChatNetwork.unknown || login is! String) return null;
    return LostSignIn(
      network: network,
      loginId: login,
      accountName: json['name'] as String?,
      botUserId: json['bot'] as String?,
      eventId: json['event'] as String?,
      told: json['told'] == true,
      confirmed: json['confirmed'] != false,
    );
  }
}

/// Which connected accounts have lost their sign-in, and telling the user once.
///
/// Fed by both ways a bridge says it: its report in its own chat ([report]),
/// which arrives by sync and by push, and its answer when asked ([answered]).
/// A loss is held under its account until the bridge says the account is
/// connected again or gone, so a bridge that repeats itself — after a restart
/// it does — is not a second loss.
///
/// One notification per loss, and none while the user is in the app: there the
/// notice above the chats says it. A short outage is not a loss; bridges report
/// those apart. Runs without widgets too, for the headless stack a push boots.
class LostSignIns {
  LostSignIns({
    required SettingsStore settings,
    required SignInNotices notices,
    required NotificationPolicy Function() policy,
    required SignInWords Function() words,
    bool Function()? inFront,
    Future<void> Function(ChatNetwork network)? confirm,
    Future<void> Function(String eventId)? withdrawEvent,
    Future<bool> Function(String eventId)? shownAlready,
    VoidCallback? onChanged,
    this.settle = const Duration(seconds: 2),
  }) : _settings = settings,
       _notices = notices,
       _policy = policy,
       _words = words,
       _inFront = inFront ?? _never,
       _confirm = confirm,
       _withdrawEvent = withdrawEvent,
       _shownAlready = shownAlready,
       _onChanged = onChanged;

  final SettingsStore _settings;
  final SignInNotices _notices;
  final NotificationPolicy Function() _policy;
  final SignInWords Function() _words;
  final bool Function() _inFront;

  /// Asks the bridge itself how [ChatNetwork] is doing, which comes back
  /// through [answered].
  final Future<void> Function(ChatNetwork network)? _confirm;

  /// Takes down the notification the iOS service extension posted.
  final Future<void> Function(String eventId)? _withdrawEvent;

  /// Whether the iOS service extension has said it, from the bridge's message.
  final Future<bool> Function(String eventId)? _shownAlready;
  final VoidCallback? _onChanged;

  /// How long a reported loss waits for the reconnect that may be right
  /// behind it.
  final Duration settle;

  static bool _never() => false;

  static final int _sessionNoticeId = stableNotificationId('sign-in|sennit');

  // Read and written whole each time: the app and the headless stack share
  // the store, one after the other.

  Map<String, Object?> get _stored =>
      _settings.getJson(WeftSettings.lostSignIns) ?? const {};

  void _store({
    List<LostSignIn>? losses,
    Map<String, int>? lastReports,
    Map<String, List<String>>? accounts,
  }) {
    final next = {
      ..._stored,
      if (losses != null) 'lost': [for (final l in losses) l.toJson()],
      'at': ?lastReports,
      'accounts': ?accounts,
    };
    _settings.setJson(WeftSettings.lostSignIns, next);
    if (losses != null) _onChanged?.call();
  }

  /// Every loss, dismissed or not.
  List<LostSignIn> get all => [
    if (_stored['lost'] case final List<Object?> list)
      for (final json in list) ?LostSignIn.fromJson(json),
  ];

  /// The losses the notice above the chats is about.
  List<LostSignIn> get open {
    final dismissed = _dismissed;
    return [
      for (final loss in all)
        if (loss.confirmed && !dismissed.contains(_mark(loss))) loss,
    ];
  }

  LostSignIn? find(ChatNetwork network, String loginId) => all
      .where((l) => l.network == network && l.loginId == loginId)
      .firstOrNull;

  /// Whether it takes the account's name to say which one [loss] is.
  bool namesAccount(LostSignIn loss) =>
      loss.accountName != null &&
      {
            ...accountsOf(loss.network),
            for (final l in all)
              if (l.network == loss.network) l.loginId,
          }.length >
          1;

  /// The accounts connected on [network], as its bridge last said.
  List<String> accountsOf(ChatNetwork network) {
    final accounts = _stored['accounts'];
    final ids = accounts is Map ? accounts[network.id] : null;
    return ids is List ? ids.whereType<String>().toList() : const [];
  }

  // Dismissals travel to the user's other devices, so they name no account.

  String _mark(LostSignIn loss) => '${stableNotificationId(loss.key)}';

  Set<String> get _dismissed =>
      (_settings.getJson(WeftSettings.dismissedSignIns) ?? const {}).keys
          .toSet();

  void _setDismissed(LostSignIn loss, {required bool dismissed}) {
    final marks = _dismissed;
    final mark = _mark(loss);
    if (marks.contains(mark) == dismissed) return;
    dismissed ? marks.add(mark) : marks.remove(mark);
    _settings.setJson(WeftSettings.dismissedSignIns, {
      for (final m in marks) m: true,
    });
  }

  /// Takes in what a bridge wrote about one account.
  ///
  /// Done once the user has been told, if there was something to tell.
  Future<void> report(BridgeStateReport report) async {
    final key = '${report.network.id}|${report.loginId}';
    final at = report.at.millisecondsSinceEpoch;
    final last = {
      if (_stored['at'] case final Map<Object?, Object?> map)
        for (final entry in map.entries)
          if (entry.value case final int time) '${entry.key}': time,
    };
    // The same message again, by the other way in, or an older one.
    if (at <= (last[key] ?? 0)) return;
    if (report.signIn == BridgeSignIn.other) return;
    _store(lastReports: {...last, key: at});

    if (report.signIn != BridgeSignIn.lost) {
      await _solved([
        LostSignIn(network: report.network, loginId: report.loginId),
      ]);
      return;
    }
    await _lost(
      LostSignIn(
        network: report.network,
        loginId: report.loginId,
        accountName: report.accountName,
        botUserId: report.botUserId,
        eventId: report.eventId,
        confirmed: false,
      ),
    );
    await _confirmAndTell(key);
  }

  /// Takes in [network]'s bridge answering how its accounts are.
  Future<void> answered(
    ChatNetwork network,
    Iterable<BridgeLogin> logins,
  ) async {
    if (network == ChatNetwork.unknown) return;
    final ids = [for (final login in logins) login.id];
    if (!listEquals(ids, accountsOf(network))) {
      _store(
        accounts: {
          if (_stored['accounts'] case final Map<Object?, Object?> map)
            for (final entry in map.entries)
              if (entry.value case final List<Object?> list)
                '${entry.key}': list.whereType<String>().toList(),
          network.id: ids,
        },
      );
    }
    final byId = {for (final login in logins) login.id: login};
    await _solved([
      // Gone from the bridge, signed out by the user, or back. One that is
      // still connecting has not said yet.
      for (final loss in all)
        if (loss.network == network && !byId.containsKey(loss.loginId)) loss,
      for (final login in logins)
        if (login.signedOutByUser || login.state == BridgeLoginState.connected)
          LostSignIn(network: network, loginId: login.id),
    ]);
    for (final login in logins) {
      if (login.state != BridgeLoginState.badCredentials ||
          login.signedOutByUser) {
        continue;
      }
      await _lost(
        LostSignIn(
          network: network,
          loginId: login.id,
          accountName: login.name ?? login.remoteProfileName,
        ),
      );
    }
    await tell();
  }

  Future<void> _lost(LostSignIn loss) async {
    final losses = all;
    final at = losses.indexWhere((l) => l.key == loss.key);
    if (at < 0) {
      _store(losses: [...losses, loss]);
      return;
    }
    final known = losses[at];
    final next = known.copyWith(
      accountName: loss.accountName,
      botUserId: loss.botUserId,
      eventId: loss.eventId,
      confirmed: known.confirmed || loss.confirmed,
    );
    if (mapEquals(next.toJson(), known.toJson())) return;
    losses[at] = next;
    _store(losses: losses);
  }

  /// Gives the bridge a moment to take [key]'s loss back, then tells.
  Future<void> _confirmAndTell(String key) async {
    LostSignIn? current() => all.where((l) => l.key == key).firstOrNull;
    if (current()?.confirmed ?? true) return;
    await Future<void>.delayed(settle);
    final loss = current();
    if (loss == null) return;
    try {
      await _confirm?.call(loss.network).timeout(const Duration(seconds: 10));
    } on Object {
      // Not to be asked right now. Its own report stands.
    }
    final still = current();
    if (still == null) return;
    _replace(still.copyWith(confirmed: true));
    await tell();
  }

  void _replace(LostSignIn loss) => _store(
    losses: [
      for (final l in all)
        if (l.key == loss.key) loss else l,
    ],
  );

  /// Goes on with losses an earlier run did not get to the end of.
  Future<void> resume() async {
    for (final loss in all) {
      if (!loss.confirmed) await _confirmAndTell(loss.key);
    }
    await tell();
  }

  /// Notifies about every loss the user has not heard of, unless they are in
  /// the app, where the notice above the chats is.
  Future<void> tell() async {
    if (_inFront()) return;
    final dismissed = _dismissed;
    for (final loss in all) {
      if (loss.told || !loss.confirmed) continue;
      _replace(loss.copyWith(told: true));
      if (dismissed.contains(_mark(loss))) continue;
      if (!_policy().isNetworkEnabled(loss.network)) continue;
      if (loss.eventId case final id?) {
        if (await _shownAlready?.call(id) ?? false) continue;
      }
      final words = _words().lost(
        loss.network.label,
        namesAccount(loss) ? loss.accountName : null,
      );
      await _notify(
        id: stableNotificationId(loss.key),
        title: words.title,
        body: words.body,
        link: loss.link,
      );
    }
  }

  /// By the main switch and quiet hours, like any message.
  Future<void> _notify({
    required int id,
    required String title,
    required String body,
    String link = '',
  }) async {
    final policy = _policy();
    if (!policy.enabled) return;
    final now = clock.now();
    final quiet = policy.quietHours;
    final hold = quiet != null && quiet.isActiveAt(now);
    try {
      await _notices.show(
        SignInNotice(
          id: id,
          title: title,
          body: body,
          link: link,
          silent: hold && quiet.deliverSilently,
          at: hold && !quiet.deliverSilently ? quietEnd(quiet, now) : null,
        ),
      );
    } on Object catch (error) {
      debugPrint('weft: sign-in notice not posted: ${error.runtimeType}');
    }
  }

  /// The notice above the chats was on screen for [loss].
  Future<void> seen(LostSignIn loss) async {
    final current = find(loss.network, loss.loginId);
    if (current == null || current.told) return;
    _replace(current.copyWith(told: true));
  }

  /// The user put the notice away; it stays away for this loss.
  Future<void> dismiss(LostSignIn loss) async {
    _setDismissed(loss, dismissed: true);
    final current = find(loss.network, loss.loginId);
    if (current != null) _replace(current.copyWith(told: true));
    await _withdraw(loss);
  }

  /// The accounts [solved] names are no longer lost, if they were.
  Future<void> _solved(List<LostSignIn> solved) async {
    final keys = {for (final l in solved) l.key};
    for (final account in solved) {
      _setDismissed(account, dismissed: false);
    }
    final losses = all;
    final gone = [
      for (final l in losses)
        if (keys.contains(l.key)) l,
    ];
    if (gone.isEmpty) return;
    _store(
      losses: [
        for (final l in losses)
          if (!keys.contains(l.key)) l,
      ],
    );
    for (final loss in gone) {
      await _withdraw(loss);
    }
  }

  Future<void> _withdraw(LostSignIn loss) async {
    try {
      await _notices.cancel(stableNotificationId(loss.key));
      if (loss.eventId case final id?) await _withdrawEvent?.call(id);
    } on Object catch (error) {
      debugPrint('weft: sign-in notice not removed: ${error.runtimeType}');
    }
  }

  /// The server ended the session of Sennit itself. Said when the user is not
  /// looking; in the app, the sign-in screen says it.
  Future<void> sessionEnded() async {
    if (_inFront()) return;
    final words = _words();
    await _notify(
      id: _sessionNoticeId,
      title: words.sessionTitle,
      body: words.sessionBody,
    );
  }

  /// Signed in to Sennit.
  Future<void> sessionReady() async {
    try {
      await _notices.cancel(_sessionNoticeId);
    } on Object {
      // No notifications here, so none to take back.
    }
  }

  /// Signed out of Sennit for good: nothing here is anybody's any more.
  Future<void> forget() async {
    final losses = all;
    _settings.remove(WeftSettings.lostSignIns);
    for (final loss in losses) {
      await _withdraw(loss);
    }
    _onChanged?.call();
  }
}

/// The end of the [quiet] hours [now] is in.
@visibleForTesting
DateTime quietEnd(QuietHours quiet, DateTime now) {
  final local = now.toUtc().add(quiet.offset);
  final minutes =
      (quiet.endMinute - local.hour * 60 - local.minute) % (24 * 60);
  return now.add(
    Duration(minutes: minutes) -
        Duration(
          seconds: local.second,
          milliseconds: local.millisecond,
          microseconds: local.microsecond,
        ),
  );
}
