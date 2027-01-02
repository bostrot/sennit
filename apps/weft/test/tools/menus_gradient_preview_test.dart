@Tags(['preview'])
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/inbox_shortcuts.dart' show kChatsTab;
import 'package:weft/app/settings.dart' show weftAccentPresets;
import 'package:weft/features/chat/message_actions_sheet.dart';
import 'package:weft/features/inbox/home_tabs.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_menu_badges.dart';
import 'package:weft/features/inbox/inbox_more_menu.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../support/golden_harness.dart';
import '../support/todo_fixtures.dart';

/// The menus in every design and the gradient for every accent, drawn to disk
/// to be looked at:
///
///   WEFT_PREVIEW_DIR=/somewhere flutter test --tags preview --run-skipped \
///     test/tools/menus_gradient_preview_test.dart
///
/// Asserts nothing and writes outside the repository.
void main() {
  final out = Platform.environment['WEFT_PREVIEW_DIR'];
  const phone = Size(390, 844);
  const green = Color(0xFF0CA678);
  const de = WeftGoldenVariant(name: 'de', locale: Locale('de'));

  setUpAll(() async {
    await loadGoldenFonts();
    // A NotoColorEmoji.ttf and a font with Arabic, by path; without them those
    // letters are boxes.
    for (final family in ['EMOJI', 'ARABIC']) {
      final font = File(Platform.environment['WEFT_PREVIEW_$family'] ?? '');
      if (!font.existsSync()) continue;
      final bytes = font.readAsBytesSync().buffer.asByteData();
      await (FontLoader(family)..addFont(Future.value(bytes))).load();
    }
  });

  Future<void> save(WidgetTester tester, String name) async {
    final view = tester.binding.renderViews.first;
    await tester.runAsync(() async {
      final image = await (view.debugLayer! as OffsetLayer).toImage(
        Offset.zero & view.size,
        pixelRatio: 2,
      );
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  void scene(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        if (out == null) return;
        debugDisableShadows = false;
        try {
          await body(tester);
          await save(tester, name);
        } finally {
          debugDisableShadows = true;
        }
      });

  // Menus take the theme of what opened them along.
  Widget lettered(Widget child) => Builder(
    builder: (context) {
      final theme = Theme.of(context);
      return Theme(
        data: theme.copyWith(
          textTheme: theme.textTheme.apply(
            fontFamilyFallback: const ['EMOJI', 'ARABIC'],
          ),
        ),
        child: child,
      );
    },
  );

  Future<void> inbox(
    WidgetTester tester, {
    WeftDesign design = WeftDesign.now,
    WeftThemeMode mode = WeftThemeMode.light,
    Color seed = green,
    WeftGoldenVariant variant = de,
    bool more = false,
    Size size = phone,
    WeftSurface surface = WeftSurface.touch,
  }) async {
    final stores = todoStores();
    addTearDown(stores.dispose);
    await pumpWeft(
      tester,
      ProviderScope(
        overrides: [
          inboxLayoutProvider.overrideWithValue(inboxLayoutOf(design)),
          homeTabProvider.overrideWith(HomeTabNotifier.new),
          inboxMenuBadgesProvider.overrideWithValue(const {
            'archived': 2,
            'todo': 4,
            'calendar': 3,
            'merge': 1,
            'bridges': 1,
          }),
        ],
        child: lettered(const InboxShell()),
      ),
      size: size,
      mode: mode,
      seed: seed,
      design: design,
      variant: variant,
      stores: stores,
      surface: surface,
    );
    if (surface == WeftSurface.touch && inboxLayoutOf(design).tabs) {
      ProviderScope.containerOf(
        tester.element(find.byType(InboxShell)),
      ).read(homeTabProvider.notifier).select(kChatsTab);
      await tester.pumpAndSettle();
    }
    if (more) {
      await tester.tap(find.byType(InboxMoreMenu));
      await tester.pumpAndSettle();
    }
  }

  for (final design in WeftDesign.values) {
    for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
      scene('more_${design.id}_${mode.name}', (tester) async {
        await inbox(tester, design: design, mode: mode, more: true);
      });
    }
  }
  scene('more_360_large_text', (tester) async {
    await inbox(
      tester,
      more: true,
      size: const Size(360, 740),
      variant: const WeftGoldenVariant(
        name: 'large',
        locale: Locale('de'),
        textScale: 2,
      ),
    );
  });
  scene('more_rtl', (tester) async {
    await inbox(
      tester,
      more: true,
      variant: const WeftGoldenVariant(name: 'ar', locale: Locale('ar')),
    );
  });
  scene('more_high_contrast', (tester) async {
    await inbox(
      tester,
      more: true,
      variant: const WeftGoldenVariant(
        name: 'contrast',
        locale: Locale('de'),
        highContrast: true,
      ),
    );
  });

  final message = WeftMessage(
    eventId: r'$m1',
    roomId: '!r:example.org',
    network: ChatNetwork.whatsapp,
    senderId: '@me:example.org',
    senderName: 'Mira',
    body: 'Bis morgen um acht',
    timestamp: DateTime.utc(2026, 11, 28, 9),
    isOwn: true,
    kind: MessageKind.text,
  );
  for (final design in WeftDesign.values) {
    for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
      for (final desktop in [false, true]) {
        scene('message_${design.id}_${mode.name}${desktop ? '_desktop' : ''}', (
          tester,
        ) async {
          await pumpWeft(
            tester,
            lettered(
              Scaffold(
                body: Builder(
                  builder: (context) => Align(
                    alignment: const Alignment(0, -0.8),
                    child: TextButton(
                      onPressed: () => desktop
                          ? showDesktopMessageMenu(
                              context,
                              position: const Offset(60, 120),
                              message: message,
                              canTranslate: true,
                            )
                          : showMessageActionsSheet(
                              context,
                              message: message,
                              canTranslate: true,
                            ),
                      child: const Text('Bis morgen um acht'),
                    ),
                  ),
                ),
              ),
            ),
            size: desktop ? const Size(420, 520) : phone,
            seed: green,
            mode: mode,
            design: design,
            variant: de,
            surface: desktop ? WeftSurface.mac : WeftSurface.touch,
          );
          await tester.tap(find.byType(TextButton));
          await tester.pumpAndSettle();
        });
      }
    }
  }

  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    for (final accent in weftAccentPresets) {
      scene('gradient_${accent.name.toLowerCase()}_${mode.name}', (
        tester,
      ) async {
        await inbox(tester, mode: mode, seed: accent.color);
      });
    }
  }
}
