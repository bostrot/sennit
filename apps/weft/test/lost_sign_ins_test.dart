import 'dart:ui' show Locale;

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/intents.dart';
import 'package:weft/app/l10n_labels.dart';
import 'package:weft/l10n/gen/app_l10n.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/bridges/lost_sign_ins.dart';
import 'package:weft/services/bridges/sign_in_notices.dart';
import 'package:weft/services/notifications/notification_presentation.dart'
    show stableNotificationId;
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

/// When the user hears that a messenger is signed out, and when not.
void main() {
  late WeftStores stores;
  late _Notices notices;
  late NotificationPolicy policy;
  late bool inFront;
  late List<String> withdrawn;
  late Set<String> shownByIos;
  late Future<void> Function(ChatNetwork)? confirm;
  var clockTick = 0;

  setUp(() {
    stores = WeftStores.inMemory();
    notices = _Notices();
    policy = NotificationPolicy();
    inFront = false;
    withdrawn = [];
    shownByIos = {};
    confirm = null;
    clockTick = 0;
  });
  tearDown(() => stores.dispose());

  /// The service as one run of the app has it; the store outlives it.
  LostSignIns service() => LostSignIns(
    settings: stores.settings,
    notices: notices,
    policy: () => policy,
    words: () => SignInWords(
      lost: (network, account) => (
        title: account == null ? '$network out' : '$network out ($account)',
        body: 'Sign in again',
      ),
      phoneAway: (network, account) => (
        title: account == null ? 'Open $network' : 'Open $network ($account)',
        body: 'Not opened for long',
      ),
      sessionTitle: 'Sennit out',
      sessionBody: 'Still here',
      channel: 'c',
      channelDescription: 'd',
    ),
    inFront: () => inFront,
    confirm: confirm,
    withdrawEvent: (id) async => withdrawn.add(id),
    shownAlready: (id) async => shownByIos.contains(id),
    settle: Duration.zero,
  );

  BridgeStateReport report(
    BridgeSignIn signIn, {
    String login = '1',
    ChatNetwork network = ChatNetwork.whatsapp,
    String? name = '+49 30 000001',
    int? at,
  }) => BridgeStateReport(
    network: network,
    loginId: login,
    accountName: name,
    signIn: signIn,
    at: DateTime.utc(2026, 12, 1, 12, 0, at ?? ++clockTick),
    botUserId: '@whatsappbot:example.org',
    eventId: '\$${at ?? clockTick}',
  );

  BridgeLogin login(
    BridgeLoginState state, {
    String id = '1',
    bool byUser = false,
    bool away = false,
  }) => BridgeLogin(
    id: id,
    state: state,
    signedOutByUser: byUser,
    phoneAway: away,
  );

  const wa = ChatNetwork.whatsapp;

  test('a lost sign-in is said once, with the way to that account', () async {
    final s = service();
    await s.report(report(BridgeSignIn.lost));
    expect(notices.shown.single.title, 'WhatsApp out');
    expect(notices.shown.single.at, isNull);
    final link = WeftLink.parse(notices.shown.single.link)! as OpenSignInLink;
    expect((link.network, link.loginId), (wa, '1'));

    await s.report(report(BridgeSignIn.lost));
    await s.answered(wa, [login(BridgeLoginState.badCredentials)]);
    await s.tell();
    await service().resume();
    expect(notices.shown, hasLength(1));
    expect(s.open.single.loginId, '1');
  });

  group('the warning before it', () {
    final awayLogin = login(BridgeLoginState.transientDisconnect, away: true);

    test('is said once, without a sound, and leads to the chats', () async {
      final s = service();
      await s.report(report(BridgeSignIn.phoneAway));
      final notice = notices.shown.single;
      expect(notice.title, 'Open WhatsApp');
      expect(notice.silent, isTrue);
      expect(notice.at, isNull);
      expect(WeftLink.parse(notice.link), isA<OpenInboxLink>());
      expect(s.open.single.phoneAway, isTrue);

      // The bridge says it again after a restart, and when asked.
      await s.report(report(BridgeSignIn.phoneAway));
      await s.answered(wa, [awayLogin]);
      await service().resume();
      expect(notices.shown, hasLength(1));
      expect(service().open.single.phoneAway, isTrue);
    });

    test('is heard from the bridge\'s answer too', () async {
      final s = service();
      await s.answered(wa, [awayLogin]);
      expect(notices.shown.single.title, 'Open WhatsApp');
      // One of two accounts is named.
      await s.answered(wa, [
        login(BridgeLoginState.connected),
        const BridgeLogin(
          id: '2',
          state: BridgeLoginState.connected,
          name: '+49 30 000002',
          phoneAway: true,
        ),
      ]);
      expect(notices.shown.last.title, 'Open WhatsApp (+49 30 000002)');
      expect(s.open.single.loginId, '2');
    });

    test('goes once the bridge says all is well, however it says so', () async {
      final s = service();
      await s.report(report(BridgeSignIn.phoneAway));
      final id = notices.shown.single.id;
      // A hiccup in between says nothing about the phone.
      await s.report(report(BridgeSignIn.other));
      await s.answered(wa, [login(BridgeLoginState.transientDisconnect)]);
      expect(s.open, hasLength(1));
      await s.report(report(BridgeSignIn.connected));
      expect(s.open, isEmpty);
      expect(notices.showing, isNot(contains(id)));

      await s.report(report(BridgeSignIn.phoneAway));
      expect(notices.shown, hasLength(2), reason: 'days later, it is news');
      await s.answered(wa, [login(BridgeLoginState.connected)]);
      expect(s.open, isEmpty);
    });

    test('gives way to the loss, which is said aloud', () async {
      final s = service();
      await s.report(report(BridgeSignIn.phoneAway));
      await s.dismiss(s.open.single);
      expect(s.open, isEmpty);
      await s.report(report(BridgeSignIn.lost));
      expect(s.all, hasLength(1));
      expect(s.open.single.phoneAway, isFalse);
      expect(notices.shown.last.title, 'WhatsApp out');
      expect(notices.shown.last.silent, isFalse);
    });

    test('put away, it stays away on every device until next time', () async {
      final s = service();
      await s.report(report(BridgeSignIn.phoneAway));
      await s.dismiss(s.open.single);
      await s.report(report(BridgeSignIn.phoneAway));
      await s.answered(wa, [awayLogin]);
      expect(s.open, isEmpty);

      final marks = stores.settings.getJson(WeftSettings.dismissedSignIns)!;
      final other = WeftStores.inMemory();
      addTearDown(other.dispose);
      other.settings.setJson(WeftSettings.dismissedSignIns, marks);
      final there = notices.shown.length;
      stores = other;
      final second = service();
      await second.answered(wa, [awayLogin]);
      expect(second.open, isEmpty);
      expect(notices.shown, hasLength(there));

      // Opened, and away again weeks later.
      await second.answered(wa, [login(BridgeLoginState.connected)]);
      await second.answered(wa, [awayLogin]);
      expect(second.open, hasLength(1));
    });

    test('waits for quiet hours, and is silent after them too', () async {
      policy = NotificationPolicy(
        quietHours: const QuietHours(startMinute: 22 * 60, endMinute: 7 * 60),
      );
      await withClock(Clock.fixed(DateTime.utc(2026, 12, 1, 23)), () async {
        await service().report(report(BridgeSignIn.phoneAway));
      });
      expect(notices.shown.single.at, DateTime.utc(2026, 12, 2, 7));
      expect(notices.shown.single.silent, isTrue);
    });

    test('is not notified in the app, or for a network switched off', () async {
      inFront = true;
      await service().report(report(BridgeSignIn.phoneAway));
      expect(notices.shown, isEmpty);
      expect(service().open, hasLength(1));
      inFront = false;
      policy = NotificationPolicy(disabledNetworks: const {wa});
      await service().tell();
      expect(notices.shown, isEmpty);
    });
  });

  test('the same or an older message again changes nothing', () async {
    final s = service();
    await s.report(report(BridgeSignIn.lost, at: 5));
    await s.report(report(BridgeSignIn.connected, at: 9));
    await s.report(report(BridgeSignIn.lost, at: 5));
    await s.report(report(BridgeSignIn.lost, at: 7));
    expect(s.all, isEmpty);
    expect(notices.shown, hasLength(1));
  });

  test('a short outage or a restart is no loss', () async {
    final s = service();
    await s.report(report(BridgeSignIn.other));
    for (final state in [
      BridgeLoginState.transientDisconnect,
      BridgeLoginState.connecting,
      BridgeLoginState.unknown,
    ]) {
      await s.answered(wa, [login(state)]);
    }
    expect(s.all, isEmpty);
    expect(notices.shown, isEmpty);
  });

  test('an outage while signed out does not end the loss', () async {
    final s = service();
    await s.report(report(BridgeSignIn.lost));
    await s.report(report(BridgeSignIn.other));
    await s.answered(wa, [login(BridgeLoginState.connecting)]);
    expect(s.open, hasLength(1));
  });

  test('an account the user signed out is not reported', () async {
    final s = service();
    await s.report(report(BridgeSignIn.signedOut));
    await s.answered(wa, [
      login(BridgeLoginState.badCredentials, byUser: true),
    ]);
    expect(s.all, isEmpty);
    expect(notices.shown, isEmpty);
  });

  test('taking a lost account off the bridge ends it too', () async {
    final s = service();
    await s.report(report(BridgeSignIn.lost));
    await s.answered(wa, const []);
    expect(s.all, isEmpty);
    expect(notices.showing, isEmpty);
  });

  test('connected again, notification and notice go', () async {
    for (final back in [
      (LostSignIns s) => s.report(report(BridgeSignIn.connected)),
      (LostSignIns s) => s.answered(wa, [login(BridgeLoginState.connected)]),
    ]) {
      final s = service();
      await s.report(report(BridgeSignIn.lost));
      expect(notices.showing, isNotEmpty);
      final event = s.all.single.eventId!;
      await back(s);
      expect(s.open, isEmpty);
      expect(notices.showing, isEmpty);
      expect(withdrawn, contains(event), reason: 'the one iOS posted');
    }
  });

  test('a bridge that takes it back at once is not reported', () async {
    late LostSignIns s;
    confirm = (network) =>
        s.answered(network, [login(BridgeLoginState.connected)]);
    s = service();
    await s.report(report(BridgeSignIn.lost));
    expect(notices.shown, isEmpty);
    expect(s.all, isEmpty);
  });

  test('a bridge that cannot be asked is taken at its word', () async {
    confirm = (_) => throw StateError('offline');
    await service().report(report(BridgeSignIn.lost));
    expect(notices.shown, hasLength(1));
  });

  test('the next loss after a reconnect is news again', () async {
    final s = service();
    await s.report(report(BridgeSignIn.lost));
    await s.dismiss(s.open.single);
    expect(s.open, isEmpty);
    expect(notices.showing, isEmpty);
    await s.answered(wa, [login(BridgeLoginState.badCredentials)]);
    expect(s.open, isEmpty, reason: 'put away for this loss');
    expect(service().open, isEmpty, reason: 'and after a restart');

    await s.report(report(BridgeSignIn.connected));
    await s.report(report(BridgeSignIn.lost));
    expect(s.open, hasLength(1));
    expect(notices.shown, hasLength(2));
  });

  test('put away on another device, it is not said here', () async {
    final s = service();
    inFront = true;
    await s.report(report(BridgeSignIn.lost));
    stores.settings.setJson(WeftSettings.dismissedSignIns, {
      '${stableNotificationId('whatsapp|1')}': true,
    });
    inFront = false;
    await s.tell();
    expect(s.open, isEmpty);
    expect(notices.shown, isEmpty);
  });

  test('what travels to other devices names no account', () async {
    final s = service();
    await s.report(report(BridgeSignIn.lost, login: '4930000001'));
    await s.dismiss(s.open.single);
    final synced = '${stores.settings.getJson(WeftSettings.dismissedSignIns)}';
    expect(synced, isNot(contains('4930000001')));
  });

  test('only what was put away travels to other devices', () {
    expect(SyncPolicy.syncsSetting(WeftSettings.lostSignIns), isFalse);
    expect(SyncPolicy.syncsSetting(WeftSettings.dismissedSignIns), isTrue);
  });

  test('in the app the notice says it, and no notification follows', () async {
    final s = service();
    inFront = true;
    await s.report(report(BridgeSignIn.lost));
    expect(notices.shown, isEmpty);
    await s.seen(s.open.single);
    inFront = false;
    await s.tell();
    expect(notices.shown, isEmpty);
    expect(s.open, hasLength(1), reason: 'the notice stays');
  });

  test('left before the notice was drawn, the notification says it', () async {
    final s = service();
    inFront = true;
    await s.report(report(BridgeSignIn.lost));
    inFront = false;
    await s.tell();
    expect(notices.shown, hasLength(1));
  });

  test('said by the iOS extension, it is not said twice', () async {
    shownByIos = {r'$1'};
    final s = service();
    await s.report(report(BridgeSignIn.lost));
    expect(notices.shown, isEmpty);
    expect(s.open, hasLength(1));
  });

  test('one of several accounts is named, a single one is not', () async {
    final s = service();
    await s.answered(wa, [
      login(BridgeLoginState.connected),
      login(BridgeLoginState.connected, id: '2'),
    ]);
    await s.report(report(BridgeSignIn.lost, login: '2'));
    expect(notices.shown.single.title, 'WhatsApp out (+49 30 000001)');
    await s.report(
      report(BridgeSignIn.lost, network: ChatNetwork.signal, name: 'x'),
    );
    expect(notices.shown.last.title, 'Signal out');
  });

  test('the account comes first, where a notification does not cut it', () {
    String body(String locale) => signInWordsFrom(
      lookupAppL10n(Locale(locale)),
    ).lost('WhatsApp', '+49 30 000001').body;
    expect(body('en'), startsWith('+49 30 000001 · '));
    // Isolated: the number would read backwards.
    expect(body('ar'), startsWith('\u2068+49 30 000001\u2069 · '));
  });

  test('several losses are each said and end each on their own', () async {
    final s = service();
    await s.report(report(BridgeSignIn.lost));
    await s.report(report(BridgeSignIn.lost, login: '2'));
    await s.report(report(BridgeSignIn.lost, network: ChatNetwork.signal));
    expect(notices.showing, hasLength(3));
    await s.answered(wa, [
      login(BridgeLoginState.connected),
      login(BridgeLoginState.badCredentials, id: '2'),
    ]);
    expect(s.open.map((l) => l.key), ['whatsapp|2', 'signal|1']);
    expect(notices.showing, hasLength(2));
  });

  test('a loss a stopped run did not get to is told by the next', () async {
    stores.settings.setJson(WeftSettings.lostSignIns, {
      'lost': [
        const LostSignIn(network: wa, loginId: '1', confirmed: false).toJson(),
      ],
    });
    final s = service();
    expect(s.open, isEmpty);
    await s.resume();
    expect(s.open, hasLength(1));
    expect(notices.shown, hasLength(1));
  });

  group('settings', () {
    test(
      'the main switch off, or the network, means no notification',
      () async {
        policy = NotificationPolicy(enabled: false);
        final s = service();
        await s.report(report(BridgeSignIn.lost));
        policy = NotificationPolicy(disabledNetworks: const {wa});
        await s.report(report(BridgeSignIn.lost, login: '2'));
        expect(notices.shown, isEmpty);
        expect(s.open, hasLength(2), reason: 'the notice is in the app');
      },
    );

    test('quiet hours queue it for their end, or show it silently', () async {
      final night = DateTime.utc(2026, 12, 1, 23, 30);
      await withClock(Clock.fixed(night), () async {
        policy = NotificationPolicy(
          quietHours: const QuietHours(startMinute: 22 * 60, endMinute: 7 * 60),
        );
        await service().report(report(BridgeSignIn.lost));
        expect(notices.shown.single.at, DateTime.utc(2026, 12, 2, 7));
        expect(notices.shown.single.silent, isFalse);

        // Solved overnight: nothing is left for the morning.
        await service().report(report(BridgeSignIn.connected));
        expect(notices.showing, isEmpty);

        policy = NotificationPolicy(
          quietHours: const QuietHours(
            startMinute: 22 * 60,
            endMinute: 7 * 60,
            deliverSilently: true,
          ),
        );
        await service().report(report(BridgeSignIn.lost));
        expect(notices.shown.last.at, isNull);
        expect(notices.shown.last.silent, isTrue);
      });
    });

    test('the end of quiet hours is by the user\'s clock', () {
      const quiet = QuietHours(
        startMinute: 22 * 60,
        endMinute: 7 * 60,
        offsetMinutes: 330,
      );
      expect(
        quietEnd(quiet, DateTime.utc(2026, 12, 1, 20, 15, 30)),
        DateTime.utc(2026, 12, 2, 1, 30),
      );
    });
  });

  group('the session of Sennit itself', () {
    test('its end is said when the user is not looking', () async {
      final s = service();
      await s.sessionEnded();
      expect(notices.shown.single.title, 'Sennit out');
      expect(notices.shown.single.link, isEmpty);
      await s.sessionReady();
      expect(notices.showing, isEmpty);
    });

    test('in the app the sign-in screen says it', () async {
      inFront = true;
      await service().sessionEnded();
      expect(notices.shown, isEmpty);
    });

    test('signed out for good, nothing stays', () async {
      final s = service();
      await s.report(report(BridgeSignIn.lost));
      await s.forget();
      expect(s.all, isEmpty);
      expect(notices.showing, isEmpty);
      expect(stores.settings.getJson(WeftSettings.lostSignIns), isNull);
    });
  });

  test('the link and the id are the ones the iOS extension makes', () {
    const loss = LostSignIn(network: wa, loginId: '+49 ü&x');
    for (final link in [
      loss.link,
      // `PushSignInTests.swift` has the same line.
      'weft://bridges/signin?network=whatsapp&login=%2B49%20%C3%BC%26x',
    ]) {
      final parsed = WeftLink.parse(link)! as OpenSignInLink;
      expect((parsed.network, parsed.loginId), (wa, '+49 ü&x'));
    }
    expect(stableNotificationId('whatsapp|1'), 1776145328);
    expect(
      WeftLink.parse('weft://bridges/signin?network=nope&login=1'),
      isNull,
    );
    expect(WeftLink.parse('weft://bridges/signin?network=whatsapp'), isNull);
  });
}

class _Notices implements SignInNotices {
  final shown = <SignInNotice>[];
  final showing = <int, SignInNotice>{};

  @override
  Future<void> show(SignInNotice notice) async {
    shown.add(notice);
    showing[notice.id] = notice;
  }

  @override
  Future<void> cancel(int id) async => showing.remove(id);
}
