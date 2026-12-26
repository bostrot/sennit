import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/tip_providers.dart' show kAppLockEnabledKey;
import 'package:weft/features/lock/app_lock.dart' show AppLockSettings;
import 'package:weft/services/tips/attention.dart';
import 'package:weft/services/tips/tip.dart';
import 'package:weft/services/tips/tip_log.dart';
import 'package:weft/services/tips/tip_signs.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

/// Every number of the queue, the tips and the star, against a clock the test
/// holds.
void main() {
  late WeftStores stores;
  late DateTime now;
  final start = DateTime(2026, 12, 1, 12);
  DateTime clock() => now;
  void wait({int days = 0, int hours = 0, int minutes = 0}) =>
      now = now.add(Duration(days: days, hours: hours, minutes: minutes));

  setUp(() {
    stores = WeftStores.inMemory();
    now = start;
  });
  tearDown(() => stores.dispose());

  group('the queue', () {
    late AttentionLog log;
    setUp(() => log = AttentionLog(stores.settings, clock)..start());

    final waiting = AttentionKind.values.where(
      (kind) => kind != AttentionKind.whatsNew,
    );

    test('stays shut for the first three days', () {
      wait(days: 2, hours: 23, minutes: 59);
      for (final kind in waiting) {
        expect(log.free(kind), isFalse, reason: kind.name);
      }
      wait(minutes: 1);
      for (final kind in waiting) {
        expect(log.free(kind), isTrue, reason: kind.name);
      }
    });

    test('is shut before it was started, and starts once', () {
      stores.settings.remove(WeftSettings.attentionStartedMs);
      expect(log.free(AttentionKind.tip), isFalse);
      log.start();
      wait(days: 3);
      log.start();
      expect(log.free(AttentionKind.tip), isTrue);
    });

    test('lets one through a week, whichever it was', () {
      for (final first in AttentionKind.values) {
        for (final next in waiting) {
          stores.settings
            ..remove(WeftSettings.attentionLastMs)
            ..remove(WeftSettings.attentionWhatsNewMs)
            ..remove(WeftSettings.attentionCard);
          wait(days: 30);
          log.take(first);
          log.close();
          wait(days: 6, hours: 23, minutes: 59);
          expect(log.free(next), isFalse, reason: '$first, then $next');
          wait(minutes: 1);
          expect(log.free(next), isTrue, reason: '$first, then $next');
        }
      }
    });

    test('has room for one card, and counts the week from its answer', () {
      wait(days: 3);
      log.take(AttentionKind.tip, tip: 'snooze');
      wait(days: 20);
      expect(log.card, const AttentionCard(AttentionKind.tip, tip: 'snooze'));
      expect(log.free(AttentionKind.star), isFalse);
      log.close();
      expect(log.card, isNull);
      wait(days: 6);
      expect(log.free(AttentionKind.star), isFalse);
      wait(days: 1);
      expect(log.free(AttentionKind.star), isTrue);
    });

    test('a card seen on three days is not shown on a fourth', () {
      wait(days: 3);
      log.take(AttentionKind.tip, tip: 'snooze');
      expect(log.seenAgain(), isFalse, reason: 'the same day');
      wait(days: 1);
      expect(log.seenAgain(), isFalse);
      expect(log.seenAgain(), isFalse);
      wait(days: 5);
      expect(log.seenAgain(), isFalse);
      wait(days: 1);
      expect(log.seenAgain(), isTrue);
    });

    test("what's new comes every other week, not in the first days", () {
      stores.settings.setInt(
        WeftSettings.reviewFirstSeenMs,
        start.millisecondsSinceEpoch,
      );
      const kind = AttentionKind.whatsNew;
      expect(log.free(kind), isFalse);
      wait(days: 3);
      expect(log.free(kind), isTrue);
      log.take(kind);
      wait(days: 13, hours: 23);
      expect(log.free(kind), isFalse);
      expect(log.free(AttentionKind.tip), isTrue, reason: 'its turn between');
      wait(hours: 1);
      expect(log.free(kind), isTrue);
    });

    test('a clock that was wrong does not shut it for years', () {
      wait(days: 900);
      log.take(AttentionKind.star);
      log.close();
      now = start.add(const Duration(days: 3));
      expect(log.free(AttentionKind.tip), isFalse);
      wait(days: 7);
      expect(log.free(AttentionKind.tip), isTrue);
    });

    test('never over a call, writing, the first start or another note', () {
      const calm = AttentionMoment();
      for (final kind in AttentionKind.values) {
        expect(calm.allows(kind), isTrue);
        for (final moment in const [
          AttentionMoment(firstStart: true),
          AttentionMoment(inCall: true),
          AttentionMoment(typing: true),
          AttentionMoment(somethingElse: true),
        ]) {
          expect(moment.allows(kind), isFalse, reason: kind.name);
        }
        for (final moment in const [
          AttentionMoment(quietHours: true),
          AttentionMoment(hadError: true),
          AttentionMoment(offline: true),
        ]) {
          expect(moment.allows(kind), !kind.needsCalm, reason: kind.name);
        }
      }
      expect(AttentionKind.values.where((kind) => kind.needsCalm), [
        AttentionKind.rating,
        AttentionKind.star,
        AttentionKind.tip,
      ]);
    });
  });

  group('the tips', () {
    late TipLog log;
    setUp(() => log = TipLog(stores.settings, clock));

    /// Every feature unused and fitting, but for [but].
    Map<Tip, TipCase> cases([Map<Tip, TipCase> but = const {}]) => {
      for (final tip in Tip.values)
        tip: TipCase(
          use: TipUse.unused,
          fits: true,
          costsPro: tip == Tip.voiceAsText || tip == Tip.searchByMeaning,
        ),
      ...but,
    };
    Map<Tip, TipCase> only(Set<Tip> tips) => {
      for (final MapEntry(:key, :value) in cases().entries)
        if (tips.contains(key)) key: value,
    };
    Tip? next([Map<Tip, TipCase>? of, int activeDays = 30]) =>
        log.next(of ?? cases(), activeDays: activeDays);
    void show(Tip tip) => log.shown(
      tip,
      pro: tip == Tip.voiceAsText || tip == Tip.searchByMeaning,
    );

    test('the first on the third day of use, the best one first', () {
      expect(next(null, 2), isNull);
      expect(next(null, 3), Tip.quietHours);
    });

    test('only what is unused, there and fitting', () {
      for (final use in [TipUse.used, TipUse.declined, TipUse.unavailable]) {
        expect(
          next(cases({Tip.quietHours: TipCase(use: use, fits: true)})),
          Tip.replyReminders,
          reason: use.name,
        );
      }
      expect(
        next(cases({Tip.quietHours: const TipCase(use: TipUse.unused)})),
        Tip.replyReminders,
        reason: 'does not fit',
      );
      expect(next(const {}), isNull);
    });

    test('two weeks apart after the third', () {
      for (final tip in [Tip.quietHours, Tip.replyReminders]) {
        show(tip);
        log.done(tip);
        wait(days: 7);
        expect(next(), isNotNull);
      }
      show(Tip.mergedChats);
      log.done(Tip.mergedChats);
      wait(days: 13, hours: 23);
      expect(next(), isNull);
      wait(hours: 1);
      expect(next(), Tip.keepArchived);
    });

    test('one put off comes back once, after sixty days', () {
      final quiet = only({Tip.quietHours});
      show(Tip.quietHours);
      wait(hours: 1);
      log.later(Tip.quietHours);
      wait(days: 59, hours: 23);
      expect(next(quiet), isNull);
      wait(hours: 1);
      expect(next(quiet), Tip.quietHours);
      show(Tip.quietHours);
      log.later(Tip.quietHours);
      wait(days: 900);
      expect(next(quiet), isNull);
    });

    test('one followed never comes back', () {
      show(Tip.quietHours);
      log.done(Tip.quietHours);
      wait(days: 900);
      expect(next(only({Tip.quietHours})), isNull);
    });

    test('two put off in a row are a month of rest', () {
      show(Tip.quietHours);
      log.later(Tip.quietHours);
      wait(days: 7);
      expect(next(), Tip.replyReminders);
      show(Tip.replyReminders);
      log.later(Tip.replyReminders);
      wait(days: 29, hours: 23);
      expect(next(), isNull);
      wait(hours: 1);
      expect(next(), Tip.mergedChats);
    });

    test('one followed in between is no row', () {
      show(Tip.quietHours);
      log.later(Tip.quietHours);
      wait(days: 7);
      show(Tip.replyReminders);
      log.done(Tip.replyReminders);
      wait(days: 7);
      expect(next(), Tip.mergedChats);
    });

    test('Pro is never the first', () {
      final pro = only({Tip.voiceAsText, Tip.searchByMeaning});
      expect(next(pro), isNull);
      log.done(Tip.appLock);
      expect(next(pro), isNull, reason: 'in use is not a tip seen');
      show(Tip.snooze);
      log.done(Tip.snooze);
      wait(days: 7);
      expect(next(pro), Tip.voiceAsText);
    });

    test('Pro at most once in sixty days, and never after a no', () {
      final pro = only({Tip.voiceAsText, Tip.searchByMeaning});
      show(Tip.snooze);
      log.done(Tip.snooze);
      wait(days: 7);
      show(Tip.voiceAsText);
      log.done(Tip.voiceAsText);
      wait(days: 59, hours: 23);
      expect(next(pro), isNull);
      wait(hours: 1);
      expect(next(pro), Tip.searchByMeaning);
      show(Tip.searchByMeaning);
      log.later(Tip.searchByMeaning);
      wait(days: 900);
      expect(next(pro), isNull);
      expect(next(), isNotNull, reason: 'the free ones go on');
    });

    test('for somebody with Pro the two are like any other', () {
      expect(
        next(const {Tip.voiceAsText: TipCase(use: TipUse.unused, fits: true)}),
        Tip.voiceAsText,
      );
    });

    test('none after "No more tips", until switched on again', () {
      expect(log.enabled, isTrue);
      log.enabled = false;
      expect(next(), isNull);
      log.enabled = true;
      expect(next(), Tip.quietHours);
    });

    test('a row that makes no sense is none', () {
      stores.settings.setString('tips.tip.quietHours', '{"at":"x"}');
      expect(log.of(Tip.quietHours), isNull);
      stores.settings.setString('tips.tip.quietHours', 'nonsense');
      expect(next(), Tip.quietHours);
    });
  });

  group('the star', () {
    late StarLog log;
    setUp(() => log = StarLog(stores.settings, clock));
    bool due({int activeDays = 10, int sent = 50}) =>
        log.due(firstSeen: start, activeDays: activeDays, messagesSent: sent);

    test('after 21 days, 10 of use and 50 messages', () {
      wait(days: 20, hours: 23);
      expect(due(), isFalse);
      wait(hours: 1);
      expect(due(), isTrue);
      expect(due(activeDays: 9), isFalse);
      expect(due(sent: 49), isFalse);
    });

    test('once more six months later, and then never again', () {
      now = DateTime(2027, 1, 15, 12);
      log.shown();
      now = DateTime(2027, 7, 15, 11, 59);
      expect(due(), isFalse);
      now = DateTime(2027, 7, 15, 12);
      expect(due(), isTrue);
      log.shown();
      now = DateTime(2040);
      expect(due(), isFalse);
    });

    test('not again for somebody who went to look', () {
      wait(days: 21);
      log
        ..shown()
        ..open();
      wait(days: 400);
      expect(due(), isFalse);
      expect(log.opened, isTrue);
    });

    test('not at all for somebody who went by themselves before', () {
      log.open();
      wait(days: 400);
      expect(due(), isFalse);
    });
  });

  group('what speaks for a tip', () {
    late TipSigns signs;
    setUp(() => signs = TipSigns(stores.settings, clock));

    Chat chat(
      String id,
      DateTime at, {
      bool own = false,
      MessageKind kind = MessageKind.text,
      bool muted = false,
      bool archived = false,
      bool group = false,
      int unread = 0,
    }) => Chat(
      id: id,
      title: id,
      isGroup: group,
      muted: muted,
      archived: archived,
      unreadCount: unread,
      sources: [ChatSource(roomId: id, network: ChatNetwork.signal)],
      lastMessage: WeftMessage(
        eventId: '$id-$at',
        roomId: id,
        network: ChatNetwork.signal,
        senderId: own ? 'me' : 'them',
        senderName: own ? 'me' : 'them',
        timestamp: at,
        body: 'hi',
        kind: kind,
        isOwn: own,
      ),
    );

    test('three nights in two weeks, not three messages in one', () {
      now = DateTime(2026, 12, 20, 9);
      signs.onChats([
        chat('a', DateTime(2026, 12, 18, 23, 30)),
        chat('b', DateTime(2026, 12, 19, 2)),
        chat('c', DateTime(2026, 12, 19, 5, 59)),
      ]);
      expect(signs.wokenAtNight, isFalse);
      signs.onChats([chat('a', DateTime(2026, 12, 20, 1))]);
      expect(signs.wokenAtNight, isFalse);
      signs.onChats([chat('a', DateTime(2026, 12, 14, 23))]);
      expect(signs.wokenAtNight, isTrue);
      now = DateTime(2027, 1, 10);
      expect(signs.wokenAtNight, isFalse, reason: 'long ago');
    });

    test('not by day, not muted, archived or my own', () {
      now = DateTime(2026, 12, 20, 9);
      for (final day in [14, 15, 16, 17]) {
        signs.onChats([
          chat('a', DateTime(2026, 12, day, 22, 59)),
          chat('b', DateTime(2026, 12, day, 6)),
          chat('c', DateTime(2026, 12, day, 3), muted: true),
          chat('d', DateTime(2026, 12, day, 3), archived: true),
          chat('e', DateTime(2026, 12, day, 3), own: true),
        ]);
      }
      expect(signs.wokenAtNight, isFalse);
    });

    test('five voice messages, each counted once', () {
      now = DateTime(2026, 12, 20, 9);
      for (var i = 0; i < 4; i++) {
        final list = [
          chat('a', DateTime(2026, 12, 18, 10, i), kind: MessageKind.voice),
        ];
        signs
          ..onChats(list)
          ..onChats(list);
      }
      expect(signs.manyVoiceMessages, isFalse);
      signs.onChats([
        chat('b', DateTime(2026, 12, 19), kind: MessageKind.voice),
      ]);
      expect(signs.manyVoiceMessages, isTrue);
    });

    test('three people read and unanswered for a day', () {
      now = DateTime(2026, 12, 20, 9);
      final old = DateTime(2026, 12, 18);
      final two = [chat('a', old), chat('b', old)];
      expect(signs.leftUnanswered(two), isFalse);
      expect(signs.leftUnanswered([...two, chat('c', old)]), isTrue);
      for (final other in [
        chat('c', now.subtract(const Duration(hours: 23))),
        chat('c', now.subtract(const Duration(days: 15))),
        chat('c', old, own: true),
        chat('c', old, group: true),
        chat('c', old, unread: 1),
        chat('c', old, archived: true),
      ]) {
        expect(signs.leftUnanswered([...two, other]), isFalse);
      }
    });

    test('the same chat archived for the third time', () {
      for (final id in ['a', 'b', 'c', 'a', 'b', 'c']) {
        signs.archived(id);
      }
      expect(signs.archivedAgain, isFalse);
      signs.archived('b');
      expect(signs.archivedAgain, isTrue);
    });

    test('three different chats marked unread', () {
      for (final id in ['a', 'a', 'a', 'b']) {
        signs.markedUnread(id);
      }
      expect(signs.marksUnread, isFalse);
      signs.markedUnread('c');
      expect(signs.marksUnread, isTrue);
    });

    test('three searches in vain', () {
      signs
        ..searchedInVain()
        ..searchedInVain();
      expect(signs.searchesInVain, isFalse);
      signs.searchedInVain();
      expect(signs.searchesInVain, isTrue);
    });

    test('nothing of it leaves the device, in a backup either', () {
      signs
        ..archived('a')
        ..markedUnread('a')
        ..searchedInVain();
      now = DateTime(2026, 12, 20, 9);
      signs.onChats([
        chat('a', DateTime(2026, 12, 19, 1), kind: MessageKind.voice),
      ]);
      AttentionLog(stores.settings, clock)
        ..start()
        ..take(AttentionKind.whatsNew)
        ..take(AttentionKind.star);
      final keys = stores.settings.all().keys.toList();
      expect(keys, hasLength(9));
      for (final key in keys) {
        expect(
          kSettingPrefixesExcludedFromBackup.any(key.startsWith),
          isTrue,
          reason: key,
        );
      }
    });
  });

  test("the lock's key is the one the lock writes", () {
    expect(kAppLockEnabledKey, AppLockSettings.enabled);
  });
}
