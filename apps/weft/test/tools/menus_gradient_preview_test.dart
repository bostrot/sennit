@Tags(['preview'])
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/companion_avatar.dart';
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
import 'package:weft_store/weft_store.dart';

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

  // `null` is the gradient as it was: the violet's turn from any accent.
  Widget gradient(WeftAccentGradient gradient, Widget child) => Builder(
    builder: (context) {
      final theme = Theme.of(context);
      return Theme(
        data: theme.copyWith(
          extensions: [
            ...theme.extensions.values.where((e) => e is! WeftTodoColors),
            WeftTodoColors.from(theme.colorScheme, gradient: gradient),
          ],
        ),
        child: child,
      );
    },
  );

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
    WeftAccentGradient? look,
    WeftMenuShape? menu,
    bool long = false,
    Size size = phone,
    WeftSurface surface = WeftSurface.touch,
  }) async {
    final stores = todoStores();
    addTearDown(stores.dispose);
    if (long) {
      stores.settings.setJson(WeftSettings.inboxShortcuts, {
        'ids': ['archived', 'search', 'saved', 'scheduled', 'appearance'],
      });
    }
    const child = InboxShell();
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
        child: lettered(look == null ? child : gradient(look, child)),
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
    if (menu != null) {
      final more = find.byType(InboxMoreMenu);
      final button = tester.widget<InboxMoreMenu>(more);
      final at = tester.element(more);
      // The other shape, from the button's own entries.
      final built = tester.widget<WeftMenuButton<String>>(
        find.descendant(
          of: more,
          matching: find.byWidgetPredicate((w) => w is WeftMenuButton<String>),
        ),
      );
      assert(button.doors.isNotEmpty);
      showWeftMenu<String>(
        at,
        groups: built.groups(at),
        anchor: weftMenuAnchor(at),
        shape: menu,
      ).ignore();
      await tester.pumpAndSettle();
    }
  }

  for (final design in WeftDesign.values) {
    for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
      for (final shape in [WeftMenuShape.popup, WeftMenuShape.sheet]) {
        scene('more_${design.id}_${mode.name}_${shape.name}', (tester) async {
          await inbox(tester, design: design, mode: mode, menu: shape);
        });
      }
    }
  }

  for (final shape in [WeftMenuShape.popup, WeftMenuShape.sheet]) {
    scene('more_long_${shape.name}', (tester) async {
      await inbox(tester, menu: shape, long: true);
    });
    scene('more_360_large_text_${shape.name}', (tester) async {
      await inbox(
        tester,
        menu: shape,
        size: const Size(360, 740),
        variant: const WeftGoldenVariant(
          name: 'large',
          locale: Locale('de'),
          textScale: 2,
        ),
      );
    });
    scene('more_rtl_${shape.name}', (tester) async {
      await inbox(
        tester,
        menu: shape,
        variant: const WeftGoldenVariant(name: 'ar', locale: Locale('ar')),
      );
    });
    scene('more_high_contrast_${shape.name}', (tester) async {
      await inbox(
        tester,
        menu: shape,
        variant: const WeftGoldenVariant(
          name: 'contrast',
          locale: Locale('de'),
          highContrast: true,
        ),
      );
    });
  }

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

  const looks = <String, WeftAccentGradient>{
    'today': WeftAccentGradient(signature: true),
    '1_family': WeftAccentGradient(),
    '2_neighbour': WeftAccentGradient(form: WeftGradientForm.neighbour),
    '3_plain': WeftAccentGradient(form: WeftGradientForm.plain),
  };
  for (final MapEntry(key: name, value: look) in looks.entries) {
    for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
      for (final (accent, color) in const [
        ('green', green),
        ('ember', Color(0xFFE8590C)),
        ('rose', Color(0xFFD6336C)),
        ('slate', Color(0xFF4C6EF5)),
      ]) {
        scene('gradient_${accent}_${mode.name}_$name', (tester) async {
          await inbox(tester, mode: mode, seed: color, look: look);
        });
      }
    }
  }
  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    scene('gradient_violet_${mode.name}_unchanged', (tester) async {
      await inbox(tester, mode: mode, seed: WeftTheme.defaultSeed);
    });
  }

  // Every accent beside every version, with all that wears it.
  const system = [
    (name: 'Android green', color: Color(0xFF386A20)),
    (name: 'Android blue', color: Color(0xFF0B57D0)),
    (name: 'Android sand', color: Color(0xFF7D5700)),
    (name: 'Android pink', color: Color(0xFF984061)),
    (name: 'Android grey', color: Color(0xFF5F6162)),
  ];
  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    scene('gradient_matrix_${mode.name}', (tester) async {
      final accents = [...weftAccentPresets, ...system];
      await pumpWeft(
        tester,
        Scaffold(
          body: Column(
            children: [
              Row(
                children: [
                  for (final head in ['', ...looks.keys])
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text(head),
                      ),
                    ),
                ],
              ),
              for (final accent in accents)
                Expanded(
                  child: Row(
                    children: [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text(accent.name),
                        ),
                      ),
                      for (final MapEntry(key: name, value: look)
                          in looks.entries)
                        Expanded(
                          child: Theme(
                            data: WeftTheme.build(
                              seed: accent.color,
                              design: WeftDesign.now,
                              brightness: mode == WeftThemeMode.light
                                  ? Brightness.light
                                  : Brightness.dark,
                            ),
                            child:
                                accent.color == WeftTheme.defaultSeed &&
                                    name != 'today'
                                ? const Center(child: Text('stays'))
                                : gradient(look, const _Wearers()),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        size: const Size(1500, 1320),
        mode: mode,
        design: WeftDesign.now,
      );
    });
  }
}

/// The header card, the button for something new, the AI's picture, the bar's
/// active place, the user's own bubble and a badge.
class _Wearers extends StatelessWidget {
  const _Wearers();

  @override
  Widget build(BuildContext context) {
    final hero = context.todoColors;
    final palette = context.palette;
    final sweep = LinearGradient(
      begin: AlignmentDirectional.topStart,
      end: AlignmentDirectional.bottomEnd,
      colors: hero.heroGradient,
    );
    Widget pill(String text) => DecoratedBox(
      decoration: BoxDecoration(
        color: palette.ownBubble,
        borderRadius: WeftRadius.pill,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(text, style: TextStyle(color: palette.ownBubbleText)),
      ),
    );
    return ColoredBox(
      color: context.colors.surface,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: sweep,
                  borderRadius: WeftRadius.allLg,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      'Guten Morgen',
                      style: context.text.titleMedium?.copyWith(
                        color: hero.onHero,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: sweep,
                  ),
                  child: Icon(Icons.add_rounded, color: hero.onHero),
                ),
                const SizedBox(width: 10),
                const CompanionAvatar(name: 'AI', size: 40),
                const SizedBox(width: 14),
                pill('Chats'),
                const Spacer(),
                WeftUnreadBadge(
                  count: 3,
                  color: palette.unreadDot,
                  ink: palette.onUnreadDot,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
