import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/chat_target.dart';
import 'package:weft/app/companion_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/chat_repository.dart';
import 'package:weft/features/chat/chat_composer.dart';
import 'package:weft/features/chat/target_chat_view.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/companion/companion_notices.dart';
import 'package:weft/services/companion/companion_prompt.dart';
import 'package:weft/services/companion/companion_service.dart';
import 'package:weft_design/weft_design.dart';

/// Notifications that only count.
class SilentNotices implements CompanionNotices {
  final scheduled = <CompanionNotice>[];

  @override
  Future<void> show(CompanionNotice notice) async => scheduled.add(notice);
  @override
  Future<void> schedule(CompanionNotice notice) async => scheduled.add(notice);
  @override
  Future<void> cancel() async => scheduled.clear();
}

/// The catalogue's words in one language, as `companionServiceProvider`
/// hands them over.
CompanionWords companionWordsIn(AppL10n l10n) => (
  defaultName: l10n.companionDefaultName,
  intro: l10n.companionIntro,
  noticeTitle: l10n.companionNoticeTitle,
  hiddenBody: l10n.companionNoticeHidden,
);

CompanionResult companionSaid(String text, {bool crisis = false}) => (
  answer: (
    text: text,
    remember: const <String>[],
    crisis: crisis,
    fromSennit: false,
    fromOthers: false,
  ),
  failure: null,
);

/// A model that answers when the test says so, one [Completer] per request.
class SlowModel {
  final asked = <Completer<CompanionResult>>[];
  final conversations = <List<CompanionMessage>>[];

  Future<CompanionResult> write(
    List<CompanionMessage> conversation, {
    String? task,
    bool background = false,
  }) {
    conversations.add(conversation);
    asked.add(Completer());
    return asked.last.future;
  }
}

CompanionService companionService(
  WeftStores stores, {
  required AppL10n l10n,
  required CompanionWriter write,
  CompanionNotices? notices,
  bool Function()? enabled,
  bool reachOut = false,

  /// False leaves out writing first, and the timer it keeps.
  bool active = true,
}) => CompanionService(
  store: stores.settings,
  enabled: enabled ?? () => true,
  write: write,
  notices: notices ?? SilentNotices(),
  words: () => companionWordsIn(l10n),
  mayReachOut: () => reachOut,
  active: active,
);

/// The user's chats, which the companion's conversation must never reach:
/// any use of it fails, and is counted in case something swallows the error.
class UntouchedRepository implements ChatRepository {
  final List<Symbol> touched = [];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    touched.add(invocation.memberName);
    throw StateError('the companion used the chats: ${invocation.memberName}');
  }
}

/// The companion's chat, opened from a button, with a model that answers when
/// the test says so.
class CompanionScene {
  CompanionScene._(this.tester, this.stores, this.l10n);

  final WidgetTester tester;
  final WeftStores stores;
  final AppL10n l10n;
  final model = SlowModel();
  final repository = UntouchedRepository();
  late final CompanionService service;
  bool on = true;

  static Future<CompanionScene> open(
    WidgetTester tester, {
    WeftStores? stores,
    Locale locale = const Locale('en'),
    WeftThemeMode mode = WeftThemeMode.light,
    WeftSurface surface = WeftSurface.touch,
    double textScale = 1,
    bool still = false,
    Size? size,
  }) async {
    if (size != null) {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }
    final kept = stores ?? WeftStores.inMemory();
    if (stores == null) addTearDown(kept.dispose);
    final scene = CompanionScene._(tester, kept, lookupAppL10n(locale));
    scene.service = companionService(
      kept,
      l10n: scene.l10n,
      write: scene.model.write,
      enabled: () => scene.on,
      active: false,
    );
    addTearDown(scene.service.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storesProvider.overrideWithValue(kept),
          chatRepositoryProvider.overrideWithValue(scene.repository),
          companionServiceProvider.overrideWithValue(scene.service),
          companionOnProvider.overrideWithValue(true),
          chatTargetViewProvider.overrideWithValue(
            (target) => TargetChatView(target: target),
          ),
        ],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftAppearance(
            mode: mode,
          ).themeFor(Brightness.light, surface: surface),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: still,
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => openCompanionChat(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await scene.reopen();
    return scene;
  }

  Future<void> reopen() async {
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  static Finder get field => find.descendant(
    of: find.byType(ChatComposer),
    matching: find.byType(TextField),
  );

  static Finder get send => find.descendant(
    of: find.byType(ChatComposer),
    matching: find.byIcon(Icons.send_rounded),
  );

  Future<void> say(String text) async {
    await tester.enterText(field, text);
    await tester.tap(send);
    await tester.pump();
    await tester.pump();
  }

  Future<void> answer(CompanionResult result, {int request = 0}) async {
    model.asked[request].complete(result);
    await tester.pump();
    await tester.pump();
  }

  /// Past the time an answer is held back.
  Future<void> shown() async {
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
  }
}

/// A conversation stored by an earlier run of the app.
void storeCompanionConversation(
  WeftStores stores,
  List<CompanionMessage> messages,
) => stores.settings.setJson(kCompanionConversationKey, {
  'messages': [for (final m in messages) m.toJson()],
});
