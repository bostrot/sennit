import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

import '../services/bridges/lost_sign_ins.dart';
import '../services/bridges/sign_in_notices.dart';
import '../services/notifications/notification_share.dart';
import 'l10n_labels.dart';
import 'localisation.dart';
import 'notification_providers.dart';
import 'session_providers.dart';
import 'stores.dart';

SignInWords _words() => signInWordsFrom(weftPlatformL10n());

final signInNoticesProvider = Provider<SignInNotices>(
  (ref) => LocalSignInNotices(words: _words),
);

/// Asks a network's bridge how its accounts are; the answer reaches
/// [lostSignInsProvider]. Bound in `main.dart`, null without a session.
final askBridgeProvider = Provider<Future<void> Function(ChatNetwork)?>(
  (ref) => null,
);

/// Which connected accounts have lost their sign-in. Null before the stores
/// are open and where there is no session.
final lostSignInsProvider = Provider<LostSignIns?>((ref) {
  if (kNoMatrix) return null;
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return null;
  return LostSignIns(
    settings: settings,
    notices: ref.watch(signInNoticesProvider),
    policy: () => ref
        .read(notificationPolicyProvider)
        .onClock(clock.now().timeZoneOffset),
    words: _words,
    inFront: () {
      final state = WidgetsBinding.instance.lifecycleState;
      return state == null || state == AppLifecycleState.resumed;
    },
    confirm: ref.watch(askBridgeProvider),
    withdrawEvent: (id) => ref.read(notificationSinkProvider).cancelEvent(id),
    shownAlready: (id) async =>
        (await ref.read(notificationSinkProvider).shownEvents()).any(
          (shown) => shown.eventId == id,
        ),
    onChanged: () => ref.read(_changesProvider.notifier).bump(),
  );
});

/// [bots] with what the iOS service extension says for each when its network
/// signs an account out, or is about to.
Map<String, ShareBot> shareBots(
  Map<String, ChatNetwork> bots, {
  required LostSignIns? losses,
  required NotificationPolicy policy,
}) {
  final words = _words();
  final mark = ShareBot.accountMark;
  return {
    for (final MapEntry(key: id, value: network) in bots.entries)
      id: ShareBot(
        network: network,
        title: words.lost(network.label, null).title,
        body: words.lost(network.label, null).body,
        bodyAccount: words.lost(network.label, mark).body,
        phoneAwayTitle: words.phoneAway(network.label, null).title,
        phoneAwayBody: words.phoneAway(network.label, null).body,
        phoneAwayBodyAccount: words.phoneAway(network.label, mark).body,
        accounts: losses?.accountsOf(network) ?? const [],
        off: !policy.isNetworkEnabled(network),
      ),
  };
}

class _Changes extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final _changesProvider = NotifierProvider<_Changes, int>(_Changes.new);

/// The lost sign-in the notice above the chats is about, one at a time, with
/// the account's name when it takes that to tell it from another.
final signInNoteProvider = Provider<({LostSignIn loss, String? account})?>((
  ref,
) {
  ref.watch(_changesProvider);
  // A notice put away on another device arrives as a setting.
  ref.watch(settingsRevisionProvider);
  final service = ref.watch(lostSignInsProvider);
  final loss = service?.open.firstOrNull;
  if (loss == null) return null;
  return (
    loss: loss,
    account: service!.namesAccount(loss) ? loss.accountName : null,
  );
});
