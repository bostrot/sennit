import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/ai_features.dart';
import 'package:weft/app/attention_providers.dart';
import 'package:weft/app/billing_providers.dart' show kProOwnershipSetting;
import 'package:weft/app/review_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/tip_providers.dart';
import 'package:weft/features/lock/app_lock.dart' show AppLockSettings;
import 'package:weft/services/billing/entitlements.dart';
import 'package:weft/services/bridges/lost_sign_ins.dart';
import 'package:weft/services/review/review_prompt.dart';
import 'package:weft/services/sync/store_sync_local.dart';
import 'package:weft/services/tips/attention.dart';
import 'package:weft/services/tips/tip.dart';
import 'package:weft/services/tips/tip_log.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_search/weft_search.dart' show EmbeddingProvider;
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

import 'support/attention_scene.dart';

/// Whose turn it is in the chat list, with the app's own providers: one thing
/// at a time, on every platform and in every build, after an update, and on
/// two devices.
void main() {
  late AttentionScene scene;

  setUp(() {
    reviewSessionHadError = false;
    scene = AttentionScene();
  });
  tearDown(() => reviewSessionHadError = false);

  Attention queue(ProviderContainer c) => c.read(attentionProvider.notifier);
  AttentionCard? shown(ProviderContainer c) => c.read(attentionProvider);

  /// A start of the app with the chat list at rest once; back in it from
  /// somewhere else when [returned].
  Future<(ProviderContainer, AttentionKind?)> look({
    bool returned = false,
    bool typing = false,
  }) async {
    final container = await scene.launch();
    addTearDown(container.dispose);
    return (
      container,
      queue(container).look(returned: returned, typing: typing),
    );
  }

  Future<AttentionCard?> card() async => shown((await look()).$1);

  AttentionCard tip(Tip tip) => AttentionCard(AttentionKind.tip, tip: tip.name);

  /// The app lock fits everybody who has used Sennit for ten days.
  final lock = tip(Tip.appLock);

  group('one at a time', () {
    setUp(() {
      scene
        ..settled()
        ..open()
        ..starred();
    });

    test('a week between any two, in the order of the queue', () async {
      scene
        ..contacts = true
        ..design = true
        ..store = ReviewStore.play;
      scene.settings
        ..setBool(WeftSettings.contactsOffered, value: true)
        ..setBool(WeftSettings.usageStatsAsked, value: false);

      final seen = <AttentionKind>[];
      for (var week = 0; week < 5; week++) {
        final (c, opened) = await look(returned: true);
        final card = shown(c);
        expect((opened == null) != (card == null), isTrue, reason: '$week');
        seen.add(opened ?? card!.kind);
        if (opened == AttentionKind.statistics) {
          scene.settings.setBool(WeftSettings.usageStatsAsked, value: true);
        }
        if (opened == AttentionKind.rating) {
          await c.read(reviewPrompterProvider)!.ask();
        }
        // Nothing more on the same day, however often the list is looked at.
        queue(c).dismiss();
        for (var i = 0; i < 3; i++) {
          expect(queue(c).look(returned: true, typing: false), isNull);
          expect(shown(c), isNull);
        }
        scene.wait(days: 6, hours: 23);
        expect(await cardNow(scene), isNull);
        scene.wait(hours: 1);
      }
      expect(seen, [
        AttentionKind.statistics,
        AttentionKind.contacts,
        AttentionKind.design,
        AttentionKind.rating,
        AttentionKind.tip,
      ]);
    });

    test('a card stays over a restart until it is answered', () async {
      expect(await card(), lock);
      scene.wait(hours: 5);
      expect(await card(), lock);
      final (c, _) = await look();
      queue(c).dismiss();
      expect(shown(c), isNull);
      expect(await card(), isNull);
      expect(
        TipLog(scene.settings, () => scene.now).of(Tip.appLock)?.answer,
        TipAnswer.later,
      );
    });

    test('a card left alone on three days is one put off', () async {
      for (var day = 0; day < 3; day++) {
        expect(await card(), lock, reason: 'day $day');
        scene.wait(days: 1);
      }
      expect(await card(), isNull);
      expect(
        TipLog(scene.settings, () => scene.now).of(Tip.appLock)?.answer,
        TipAnswer.later,
      );
    });

    test('the same for the notes that are not tips', () async {
      scene.design = true;
      for (var day = 0; day < 3; day++) {
        expect((await card())?.kind, AttentionKind.design);
        scene.wait(days: 1);
      }
      expect(await card(), isNull);
      expect(scene.settings.getBool(WeftSettings.designNoteClosed), isTrue);
    });

    test('nothing over a call, writing, or what does not wait', () async {
      final (_, _) = await look(typing: true);
      expect(shown((await look(typing: true)).$1), isNull);
      scene.inCall = true;
      expect(await card(), isNull);
      scene
        ..inCall = false
        ..waitingForKeys = true;
      expect(await card(), isNull);
    });

    test('a messenger signed out, settings from elsewhere, chats moved, '
        'the first steps: '
        'nothing beside them, nor right after', () async {
      for (final happens in <void Function({required bool on})>[
        ({required on}) => scene.signedOut = on
            ? (
                loss: const LostSignIn(
                  network: ChatNetwork.signal,
                  loginId: '1',
                ),
                account: null,
              )
            : null,
        ({required on}) => scene.settingsOffered = on,
        ({required on}) => scene.movedToArchive = on ? 3 : 0,
        ({required on}) => scene.firstSteps = on,
      ]) {
        scene.settings.remove(WeftSettings.attentionLastMs);
        happens(on: true);
        expect(await card(), isNull);
        happens(on: false);
        expect(await card(), isNull, reason: 'just closed');
      }
      scene.wait(days: 7);
      expect(await card(), lock);
    });

    test('not at night, offline or after an error', () async {
      scene.now = DateTime(2026, 12, 1, 23);
      expect(await card(), isNull);
      scene.now = DateTime(2026, 12, 2, 6, 59);
      expect(await card(), isNull);
      scene
        ..now = DateTime(2026, 12, 2, 12)
        ..reachable = false;
      expect(await card(), isNull);
      scene.reachable = true;
      reviewSessionHadError = true;
      expect(await card(), isNull);
      reviewSessionHadError = false;
      expect(await card(), lock);
    });

    test('the quiet hours the user has set are the ones that count', () async {
      scene.settings.setJson(
        WeftSettings.notifyPolicy,
        NotificationPolicy(
          quietHours: QuietHours(
            startMinute: 11 * 60,
            endMinute: 13 * 60,
            offsetMinutes: scene.now.timeZoneOffset.inMinutes,
          ),
        ).toJson(),
      );
      expect(await card(), isNull);
      scene.now = DateTime(2026, 12, 1, 23);
      expect(await card(), lock);
    });
  });

  group('an update', () {
    test('of somebody who has everything due brings one thing', () async {
      // Months of use, every counter full, nothing ever asked.
      scene
        ..settled(days: 200, activeDays: 150, sent: 4000)
        ..design = true;
      scene.settings.setBool(WeftSettings.usageStatsAsked, value: false);

      // The first start of the new version.
      final c = await scene.launch();
      expect(queue(c).takeWhatsNew(), isTrue);
      expect(queue(c).look(returned: false, typing: false), isNull);
      expect(shown(c), isNull);
      c.dispose();

      final days = <int, String>{};
      for (var day = 0; day <= 60; day++) {
        final (c, opened) = await look(returned: true);
        final card = shown(c);
        if (opened != null) {
          days[day] = opened.name;
          // The question is answered, either way.
          scene.settings.setBool(WeftSettings.usageStatsAsked, value: true);
        }
        if (card != null) {
          days[day] = card.kind.name;
          queue(c).dismiss();
        }
        scene.wait(days: 1);
      }
      expect(days, {
        7: 'statistics',
        14: 'design',
        21: 'star',
        28: 'tip',
        // There is no second one that fits.
      });
    });

    test('without notes is quiet for the first three days', () async {
      scene.settled(days: 200, activeDays: 150, sent: 4000);
      for (var day = 0; day < 3; day++) {
        expect(await card(), isNull, reason: 'day $day');
        scene.wait(days: 1);
      }
      expect((await card())?.kind, AttentionKind.star);
    });

    test("another one a day later does not bring what's new again", () async {
      scene.settled();
      var c = await scene.launch();
      expect(queue(c).takeWhatsNew(), isTrue);
      c.dispose();
      for (var day = 1; day < 14; day++) {
        scene.wait(days: 1);
        c = await scene.launch();
        expect(queue(c).takeWhatsNew(), isFalse, reason: 'day $day');
        c.dispose();
      }
      scene.wait(days: 1);
      c = await scene.launch();
      expect(queue(c).takeWhatsNew(), isTrue);
      c.dispose();
    });
  });

  group('the rating', () {
    setUp(() {
      scene
        ..settled()
        ..open()
        ..store = ReviewStore.appStore;
    });

    test('on coming back to the chats, not at the start', () async {
      final (_, atStart) = await look();
      expect(atStart, isNull);
      scene.settings
        ..remove(WeftSettings.attentionLastMs)
        ..remove(WeftSettings.attentionCard)
        ..setBool(WeftSettings.tipsEnabled, value: false);
      final (_, back) = await look(returned: true);
      expect(back, AttentionKind.rating);
    });

    test('never in a copy no store sold, which gets the star', () async {
      scene.store = ReviewStore.none;
      final (c, opened) = await look(returned: true);
      expect(opened, isNull);
      expect(shown(c)?.kind, AttentionKind.star);
    });

    test('never the star in a store copy', () async {
      for (final store in [ReviewStore.play, ReviewStore.appStore]) {
        scene.store = store;
        final (c, _) = await look();
        expect(shown(c)?.kind, isNot(AttentionKind.star));
      }
    });
  });

  group('the star', () {
    setUp(() {
      scene
        ..settled()
        ..open();
      scene.settings.setBool(kAppLockEnabledKey, value: true);
    });

    test('"No thanks" allows one more, six months later', () async {
      final (first, _) = await look();
      expect(shown(first)?.kind, AttentionKind.star);
      queue(first).dismiss();
      scene.wait(days: 180);
      expect(await card(), isNull);
      scene.wait(days: 3);
      final (second, _) = await look();
      expect(shown(second)?.kind, AttentionKind.star);
      queue(second).dismiss();
      scene.wait(days: 2000);
      expect(await card(), isNull);
    });

    test('"Open GitHub" is the last of it', () async {
      final (c, _) = await look();
      queue(c).starOpened();
      expect(shown(c), isNull);
      scene.wait(days: 2000);
      expect(await card(), isNull);
    });

    test('opened from Settings, it never comes', () async {
      final c = await scene.launch();
      queue(c).starOpened();
      c.dispose();
      expect(await card(), isNull);
    });

    test('"No more tips" stops it as well', () async {
      scene.settings.setBool(WeftSettings.tipsEnabled, value: false);
      expect(await card(), isNull);
    });

    test('and takes away the one on screen', () async {
      final (c, _) = await look();
      expect(shown(c)?.kind, AttentionKind.star);
      queue(c).stopTips();
      expect(shown(c), isNull);
      scene.wait(days: 300);
      expect(await card(), isNull);
    });

    test('not in a browser or the demo', () async {
      scene.supported = false;
      expect(await card(), isNull);
    });
  });

  group('a feature', () {
    /// Everything there is to try, and every sign for it.
    void allFit() {
      scene
        ..settled()
        ..open()
        ..mergeable = true
        ..otherDevice = true;
      final old = scene.now.subtract(const Duration(days: 2));
      scene.chats = [
        for (final id in ['a', 'b', 'c'])
          chatOf(
            id,
            id == 'a' ? ChatNetwork.signal : ChatNetwork.whatsapp,
            last: WeftMessage(
              eventId: id,
              roomId: id,
              network: ChatNetwork.signal,
              senderId: 'them',
              senderName: 'them',
              timestamp: old,
              body: 'hi',
              kind: MessageKind.text,
              isOwn: false,
            ),
          ),
      ];
      final at = [
        for (var i = 1; i < 7; i++)
          scene.now.subtract(Duration(days: i)).millisecondsSinceEpoch,
      ];
      scene.settings
        ..setJson(WeftSettings.tipSignNights, {'at': at})
        ..setJson(WeftSettings.tipSignVoices, {'at': at})
        ..setJson(WeftSettings.tipSignArchived, {'a': 3})
        ..setJson(WeftSettings.tipSignUnread, {
          'chats': ['a', 'b', 'c'],
        })
        ..setInt(WeftSettings.tipSignSearches, 3);
    }

    Future<Map<Tip, TipCase>> cases() async {
      final c = await scene.launch();
      addTearDown(c.dispose);
      return c.read(tipCasesProvider);
    }

    test('is there on the platforms that have it', () async {
      allFit();
      for (final platform in TargetPlatform.values) {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final all = await cases();
        expect(all.keys, Tip.values, reason: platform.name);
        for (final MapEntry(:key, :value) in all.entries) {
          final phoneOnly =
              key == Tip.widgets &&
              platform != TargetPlatform.android &&
              platform != TargetPlatform.iOS;
          expect(
            value.use,
            phoneOnly ? TipUse.unavailable : TipUse.unused,
            reason: '$platform $key',
          );
          if (!phoneOnly) {
            expect(value.fits, isTrue, reason: '$platform $key');
          }
        }
      }
      debugDefaultTargetPlatformOverride = null;
    });

    test('is not there at all in a browser or the demo', () async {
      allFit();
      scene.supported = false;
      expect(await cases(), isEmpty);
      final c = await scene.launch();
      addTearDown(c.dispose);
      expect(c.read(discoverableTipsProvider), isEmpty);
      expect(await card(), isNull);
    });

    test('that is on is in use, switched off again it was declined', () async {
      allFit();
      final keys = {
        Tip.replyReminders: (
          WeftSettings.notifyReplyReminders,
          ReplyReminderSettings(enabled: true).toJson(),
        ),
      };
      for (final MapEntry(key: tip, value: (key, on)) in keys.entries) {
        scene.settings.setJson(key, on);
        expect((await cases())[tip]!.use, TipUse.used);
        scene.settings.setJson(key, {...on, 'enabled': false});
        expect((await cases())[tip]!.use, TipUse.declined);
      }
      for (final (tip, key) in [
        (Tip.keepArchived, WeftSettings.keepArchived),
        (Tip.sync, WeftSettings.syncEnabled),
        (Tip.appLock, AppLockSettings.enabled),
        (Tip.widgets, WeftSettings.snapshotWidgets),
      ]) {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        scene.settings.setBool(key, value: true);
        expect((await cases())[tip]!.use, TipUse.used, reason: tip.name);
        scene.settings.setBool(key, value: false);
        expect((await cases())[tip]!.use, TipUse.declined, reason: tip.name);
      }
      debugDefaultTargetPlatformOverride = null;
    });

    test('used once and off again is not pointed out later', () async {
      scene
        ..settled()
        ..open();
      final policy = NotificationPolicy();
      scene.settings
        ..setBool(AppLockSettings.enabled, value: true)
        ..setBool(WeftSettings.usageStatsAsked, value: true)
        ..setJson(
          WeftSettings.notifyPolicy,
          policy.copyWith(quietHours: defaultQuietHours()).toJson(),
        );
      expect((await card())?.kind, AttentionKind.star);
      scene.settings
        ..remove(WeftSettings.attentionCard)
        ..remove(WeftSettings.attentionLastMs)
        ..setJson(WeftSettings.notifyPolicy, policy.toJson())
        ..setJson(WeftSettings.tipSignNights, {
          'at': [
            for (var i = 1; i < 5; i++)
              scene.now.subtract(Duration(days: i)).millisecondsSinceEpoch,
          ],
        });
      expect((await cases())[Tip.quietHours]!.fits, isTrue);
      expect((await cases())[Tip.quietHours]!.use, TipUse.unused);
      expect(await card(), isNull);
    });

    test('with notifications off, quiet hours are nothing to offer', () async {
      allFit();
      scene.settings.setJson(
        WeftSettings.notifyPolicy,
        NotificationPolicy(enabled: false).toJson(),
      );
      expect((await cases())[Tip.quietHours]!.use, TipUse.unavailable);
    });

    test('sync needs another device and the key', () async {
      allFit();
      scene.otherDevice = false;
      expect((await cases())[Tip.sync]!.use, TipUse.unavailable);
    });

    test(
      'Pro is marked until it is bought, and only where it is sold',
      () async {
        allFit();
        const pro = [Tip.voiceAsText, Tip.searchByMeaning];
        for (final edition in SennitEdition.values) {
          scene.edition = edition;
          final all = await cases();
          for (final tip in Tip.values) {
            expect(
              all[tip]!.costsPro,
              pro.contains(tip) && edition != SennitEdition.community,
              reason: '$edition $tip',
            );
          }
        }
        scene.edition = SennitEdition.store;
        scene.settings.setJson(
          kProOwnershipSetting,
          ProOwnership(
            productId: ProProduct.lifetime.id,
            confirmedAt: DateTime.now(),
          ).toJson(),
        );
        final all = await cases();
        for (final tip in pro) {
          expect(all[tip]!.costsPro, isFalse, reason: tip.name);
          expect(all[tip]!.use, TipUse.unused, reason: tip.name);
        }
      },
    );

    test('with a model at work, or switched off under AI, is no tip', () async {
      allFit();
      scene.embeddings = _Embeddings();
      expect((await cases())[Tip.searchByMeaning]!.use, TipUse.used);
      scene.embeddings = null;
      for (final feature in [
        AiFeatureSwitch.smartSearch,
        AiFeatureSwitch.transcription,
      ]) {
        scene.settings.setBool(feature.setting, value: false);
      }
      final all = await cases();
      expect(all[Tip.searchByMeaning]!.use, TipUse.declined);
      expect(all[Tip.voiceAsText]!.use, TipUse.declined);
    });

    test('switched on while its card shows takes the card away', () async {
      scene
        ..settled()
        ..open()
        ..store = ReviewStore.play;
      scene.settings.setInt(
        WeftSettings.reviewLastPromptMs,
        scene.now.millisecondsSinceEpoch,
      );
      final (c, _) = await look();
      expect(shown(c), lock);
      scene.settings.setBool(AppLockSettings.enabled, value: true);
      c.read(settingsRevisionProvider.notifier).bump();
      await Future<void>.delayed(Duration.zero);
      expect(shown(c), isNull);
      expect(await card(), isNull);
    });

    test('put off is still on the Discover page, in use it is not', () async {
      scene
        ..settled()
        ..open();
      scene.settings.setBool(WeftSettings.keepArchived, value: true);
      TipLog(scene.settings, () => scene.now)
        ..shown(Tip.appLock, pro: false)
        ..later(Tip.appLock);
      final c = await scene.launch();
      addTearDown(c.dispose);
      final offered = c.read(discoverableTipsProvider);
      expect(offered, contains(Tip.appLock));
      expect(offered, isNot(contains(Tip.keepArchived)));
    });
  });

  group('two devices', () {
    late _Channel channel;
    late AttentionScene other;

    setUp(() {
      channel = _Channel();
      other = AttentionScene();
      for (final device in [scene, other]) {
        device
          ..settled()
          ..open();
        device.settings.setBool(WeftSettings.syncEnabled, value: true);
      }
      TipLog(scene.settings, () => scene.now).done(Tip.sync);
    });

    Future<void> sync(AttentionScene device, String id) => DeviceSync(
      channel: channel,
      local: StoreSyncLocal(
        device.stores,
        onSettingsChanged: () {},
        onMergesChanged: () {},
        now: () => device.now,
      ),
      deviceId: id,
      now: () => device.now.millisecondsSinceEpoch,
    ).run();

    Future<AttentionCard?> cardOn(AttentionScene device) async {
      final c = await device.launch();
      addTearDown(c.dispose);
      queue(c).look(returned: false, typing: false);
      return shown(c);
    }

    Future<void> exchange() async {
      await sync(scene, 'one');
      await sync(other, 'two');
      await sync(scene, 'one');
    }

    test('what one has shown, the other does not show again', () async {
      expect((await cardOn(scene))?.kind, AttentionKind.star);
      await exchange();
      expect(await cardOn(other), lock, reason: 'the star was there already');
      expect(
        (await cardOn(scene))?.kind,
        AttentionKind.star,
        reason: 'still waiting for its answer here',
      );
    });

    test('nor what was answered, and "No more tips" holds on both', () async {
      for (final device in [scene, other]) {
        device.starred();
      }
      final c = await scene.launch();
      addTearDown(c.dispose);
      queue(c).look(returned: false, typing: false);
      expect(shown(c), lock);
      queue(c).follow();
      await exchange();
      expect(await cardOn(other), isNull);

      queue(c).stopTips();
      await exchange();
      expect(TipLog(other.settings, () => other.now).enabled, isFalse);
    });

    test('an answer on the other device takes the card away', () async {
      for (final device in [scene, other]) {
        device.starred();
      }
      expect(await cardOn(scene), lock);
      scene.wait(hours: 1);
      other.now = scene.now;
      await exchange();
      TipLog(other.settings, () => other.now).done(Tip.appLock);
      await sync(other, 'two');
      await sync(scene, 'one');
      expect(await cardOn(scene), isNull);
    });

    test('without sync each has its own', () async {
      expect((await cardOn(scene))?.kind, AttentionKind.star);
      expect((await cardOn(other))?.kind, AttentionKind.star);
    });
  });
}

Future<AttentionCard?> cardNow(AttentionScene scene) async {
  final c = await scene.launch();
  c.read(attentionProvider.notifier).look(returned: true, typing: false);
  final card = c.read(attentionProvider);
  c.dispose();
  return card;
}

/// The account data both devices see.
class _Channel implements SyncChannel {
  final Map<String, Map<String, Object?>> _data = {};

  @override
  Future<String?> backupSecret() async =>
      base64.encode(List<int>.generate(32, (i) => i));
  @override
  Map<String, Object?>? read(String type) => _data[type];
  @override
  Future<Map<String, Object?>?> fetch(String type) async => _data[type];
  @override
  Future<void> write(String type, Map<String, Object?> content) async =>
      _data[type] = jsonDecode(jsonEncode(content)) as Map<String, Object?>;
}

class _Embeddings implements EmbeddingProvider {
  @override
  String get modelId => 'test';
  @override
  int get dimensions => 4;
  @override
  Future<List<Int8List>> embed(List<String> texts) async => const [];
  @override
  void dispose() {}
}
