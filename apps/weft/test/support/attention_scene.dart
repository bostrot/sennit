import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/attention_providers.dart';
import 'package:weft/app/billing_providers.dart';
import 'package:weft/app/call_providers.dart';
import 'package:weft/app/device_unlock_providers.dart';
import 'package:weft/app/first_steps.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/lost_sign_in_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/review_providers.dart';
import 'package:weft/app/search_providers.dart';
import 'package:weft/app/settings.dart' show WeftAppearance;
import 'package:weft/app/stores.dart';
import 'package:weft/app/sync_providers.dart';
import 'package:weft/app/tip_providers.dart';
import 'package:weft/app/usage_stats_providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/services/analytics/usage_stats.dart';
import 'package:weft/services/billing/entitlements.dart';
import 'package:weft/services/bridges/lost_sign_ins.dart';
import 'package:weft/services/call/call_service.dart';
import 'package:weft/services/review/review_prompt.dart';
import 'package:weft/features/inbox/inbox_notes.dart';
import 'package:weft/features/tips/tip_actions.dart';
import 'package:weft/features/tips/tip_card.dart';
import 'package:weft_search/weft_search.dart' show EmbeddingProvider;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart' show IdentityGraph;
import 'package:weft_store/weft_store.dart';
import 'package:weft_transcribe/weft_transcribe.dart'
    show TranscriptionProvider;

import 'call_fixtures.dart' show ringingSession;
import 'golden_harness.dart';

/// One device of somebody who has used Sennit for a while, with everything
/// around the queue of notes in the test's hands.
class AttentionScene {
  AttentionScene({DateTime? now, WeftStores? stores})
    : now = now ?? DateTime(2026, 12, 1, 12),
      stores = stores ?? WeftStores.inMemory() {
    settings.setBool(WeftSettings.onboardingDone, value: true);
  }

  DateTime now;
  final WeftStores stores;
  SettingsStore get settings => stores.settings;

  /// One messenger, so that nothing speaks for a widget yet.
  List<Chat> chats = [
    chatOf('a', ChatNetwork.whatsapp),
    chatOf('b', ChatNetwork.whatsapp),
  ];

  /// What the platform and the build are.
  bool supported = true;
  ReviewStore store = ReviewStore.none;
  SennitEdition edition = SennitEdition.community;
  EmbeddingProvider? embeddings;
  TranscriptionProvider? transcription;

  /// Another Sennit in use, and a key to share the settings with.
  bool otherDevice = false;

  /// Two chats that look like the same person.
  bool mergeable = false;

  /// What is going on.
  bool contacts = false;
  bool design = false;
  bool inCall = false;
  bool reachable = true;
  bool waitingForKeys = false;
  bool settingsOffered = false;
  int movedToArchive = 0;
  bool firstSteps = false;
  ({LostSignIn loss, String? account})? signedOut;

  /// What was asked.
  int ratings = 0;
  int statistics = 0;

  /// Puts the real question instead of only counting it.
  Future<void> Function(BuildContext context, Ref ref)? asks;

  /// Android 16, once the device has said so.
  Future<String> Function() system = () async => 'Android 16';

  void wait({int days = 0, int hours = 0}) =>
      now = now.add(Duration(days: days, hours: hours));

  /// Somebody who has been here for [days], and uses it.
  void settled({int days = 60, int activeDays = 30, int sent = 100}) => settings
    ..setInt(
      WeftSettings.reviewFirstSeenMs,
      now.subtract(Duration(days: days)).millisecondsSinceEpoch,
    )
    ..setInt(WeftSettings.reviewActiveDays, activeDays)
    ..setInt(WeftSettings.reviewMessagesSent, sent)
    ..setBool(WeftSettings.usageStatsAsked, value: true);

  /// Has been to look at the star, so that it is no longer in the queue.
  void starred() => settings.setJson(WeftSettings.starNote, {
    'opened': true,
    'at': 0,
    'times': 1,
  });

  /// The queue has run for longer than the first days.
  void open() => settings.setInt(
    WeftSettings.attentionStartedMs,
    now.subtract(const Duration(days: 30)).millisecondsSinceEpoch,
  );

  /// Riverpod's `Override` has no name to give this list's type.
  // ignore: always_declare_return_types, strict_top_level_inference, type_annotate_public_apis
  get overrides => [
    storesProvider.overrideWithValue(stores),
    storesBootstrapProvider.overrideWith((ref) async => stores),
    clockProvider.overrideWithValue(() => now),
    chatRepositoryProvider.overrideWithValue(_Repository(mergeable)),
    chatsProvider.overrideWith((ref) => Stream.value(chats)),
    tipsSupportedProvider.overrideWithValue(supported),
    sennitEditionProvider.overrideWithValue(edition),
    storeBillingPlatformProvider.overrideWithValue(true),
    embeddingProviderProvider.overrideWithValue(embeddings),
    transcriptionProviderProvider.overrideWith((ref) async => transcription),
    syncWorthwhileProvider.overrideWith((ref) async => otherDevice),
    usageStatsProvider.overrideWithValue(
      UsageStats(
        allowed: () => false,
        countAllowed: () => false,
        send: ({required name, required page, required props}) async {},
      ),
    ),
    reviewPrompterProvider.overrideWithValue(
      ReviewPrompter(
        settings,
        store: store,
        version: '1.0.50',
        clock: () => now,
        request: () async => ratings++,
      ),
    ),
    currentCallProvider.overrideWithValue(
      CallServiceState(session: inCall ? ringingSession() : null),
    ),
    homeserverReachableProvider.overrideWith((ref) => Stream.value(reachable)),
    unlockWaitingProvider.overrideWith(() => _Waiting(waitingForKeys)),
    settingsOfferProvider.overrideWithValue(settingsOffered),
    archiveNoteCountProvider.overrideWithValue(movedToArchive),
    firstStepsProvider.overrideWithValue(
      firstSteps
          ? (
              steps: const {FirstStep.connect: true, FirstStep.next: false},
              connected: const [ChatNetwork.whatsapp],
              quiet: null,
            )
          : null,
    ),
    signInNoteProvider.overrideWithValue(signedOut),
    contactsNoteProvider.overrideWith((ref) {
      ref.watch(settingsRevisionProvider);
      return contacts && settings.getBool(WeftSettings.contactsOffered);
    }),
    designNoteProvider.overrideWith((ref) {
      ref.watch(settingsRevisionProvider);
      return design && !settings.getBool(WeftSettings.designNoteClosed);
    }),
    systemLabelProvider.overrideWith((ref) => system()),
    attentionPartsProvider.overrideWith(
      (ref) => AttentionParts(
        contactsDue: (ref) => ref.read(contactsNoteProvider),
        designDue: (ref) => ref.read(designNoteProvider),
        askStatistics: (context) async {
          statistics++;
          if (asks case final asks?) return asks(context, ref);
          settings.setBool(WeftSettings.usageStatsAsked, value: true);
        },
        card: attentionCardFor,
      ),
    ),
    tipPagesProvider.overrideWithValue(
      TipPages(
        mergedChats: (_) => const _Page('merge'),
        widgets: (_) => const _Page('widgets'),
        appLock: (_) => const _Page('lock'),
        models: (_) => const _Page('models'),
        pro: (_) => const _Page('pro'),
      ),
    ),
  ];

  /// The same start, on screen. Any earlier one is gone with it.
  Future<ProviderContainer> pump(
    WidgetTester tester,
    Widget child, {
    Size size = const Size(390, 844),
    WeftDesign design = WeftDesign.clean,
    WeftThemeMode mode = WeftThemeMode.light,
    WeftSurface surface = WeftSurface.touch,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await applyGoldenLocale(variant.locale);
    addTearDown(() => applyClockFormat(use24Hour: true));
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: variant.locale,
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftAppearance(mode: mode, design: design).themeFor(
            Brightness.light,
            highContrast: variant.highContrast,
            surface: surface,
          ),
          builder: (context, app) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(variant.textScale),
              highContrast: variant.highContrast,
            ),
            child: app!,
          ),
          home: child,
        ),
      ),
    );
    // Not until it settles: that would run the clock past the chat list's
    // moment of rest.
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    return ProviderScope.containerOf(tester.element(find.byWidget(child)));
  }

  /// A start of the app: nothing in memory, the stores as they are.
  Future<ProviderContainer> launch() async {
    final container = ProviderContainer(overrides: overrides);
    // Only what the chat list watches; the rest is the queue's to keep alive.
    container
      ..listen(chatsProvider, (_, _) {})
      ..listen(attentionProvider, (_, _) {});
    await container.read(chatsProvider.future);
    await container.read(transcriptionProviderProvider.future);
    await container.read(syncWorthwhileProvider.future);
    await container.read(homeserverReachableProvider.future);
    await container.read(systemLabelProvider.future);
    return container;
  }
}

Chat chatOf(String id, ChatNetwork network, {WeftMessage? last}) => Chat(
  id: id,
  title: id,
  sources: [ChatSource(roomId: id, network: network)],
  lastMessage: last,
);

class _Repository extends DemoChatRepository {
  _Repository(this._mergeable);

  final bool _mergeable;
  final IdentityGraph _nobody = IdentityGraph(handles: const []);

  @override
  IdentityGraph get identityGraph => _mergeable ? super.identityGraph : _nobody;
}

class _Waiting extends UnlockWaiting {
  _Waiting(this._value);
  final bool _value;
  @override
  bool build() => _value;
}

class _Page extends StatelessWidget {
  const _Page(this.name);
  final String name;
  @override
  Widget build(BuildContext context) => Scaffold(body: Text('page: $name'));
}
