import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_gamification_providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/app/todo_providers.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft/services/todo/todo_marks.dart';
import 'package:weft/services/todo/todo_order.dart';
import 'package:weft_design/weft_design.dart';

import '../support/golden_harness.dart';
import '../support/todo_fixtures.dart';

/// The to-do list as coloured cards: phone in both themes, the states of the
/// points card, the accessibility conditions, and a wide window.
void main() {
  setUpAll(loadGoldenFonts);

  /// A drawn face, so one row shows a picture and the others initials.
  Future<String> picture(WidgetTester tester) async {
    final bytes = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..drawColor(const Color(0xFF7FB7BE), BlendMode.src)
        ..drawCircle(
          const Offset(30, 24),
          12,
          Paint()..color = const Color(0xFFF3D9B1),
        )
        ..drawCircle(
          const Offset(30, 62),
          24,
          Paint()..color = const Color(0xFF3D405B),
        );
      final image = await recorder.endRecording().toImage(60, 60);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    });
    final url = 'data:image/png;base64,${base64Encode(bytes!)}';
    await primeImage(
      tester,
      ResizeImage.resizeIfNeeded(60, null, weftAvatarImage(url)),
    );
    return url;
  }

  Future<void> shoot(
    WidgetTester tester,
    String name, {
    WeftStores? stores,
    WeftThemeMode mode = WeftThemeMode.light,
    Size size = const Size(393, 1000),
    WeftGoldenVariant variant = weftGoldenBaseline,
    WeftSurface surface = WeftSurface.touch,
  }) async {
    final s = stores ?? todoStores();
    addTearDown(s.dispose);
    final demo = DemoChatRepository();
    addTearDown(demo.dispose);
    await pumpWeft(
      tester,
      const TodoScreen(),
      size: size,
      mode: mode,
      surface: surface,
      variant: variant,
      stores: s,
      repository: TodoChatRepository(demo, avatarUrl: await picture(tester)),
    );
    await expectLater(
      find.byType(TodoScreen),
      matchesGoldenFile('todo_$name.png'),
    );
  }

  for (final (name, mode) in [
    ('light', WeftThemeMode.light),
    ('dark', WeftThemeMode.dark),
  ]) {
    testWidgets('phone, $name', (tester) async {
      await shoot(tester, 'phone_$name', mode: mode);
    });

    testWidgets('goal reached, $name', (tester) async {
      await shoot(
        tester,
        'goal_reached_$name',
        mode: mode,
        size: const Size(393, 420),
        stores: todoStores(streak: 5),
      );
    });

    testWidgets('high contrast, $name', (tester) async {
      await shoot(
        tester,
        'high_contrast_$name',
        mode: mode,
        variant: const WeftGoldenVariant(
          name: 'high_contrast',
          highContrast: true,
        ),
      );
    });
  }

  testWidgets('no streak yet', (tester) async {
    await shoot(
      tester,
      'no_streak',
      size: const Size(393, 420),
      stores: todoStores(streak: 0),
    );
  });

  testWidgets('points off', (tester) async {
    final stores = todoStores();
    stores.settings.setBool(TodoGamificationSettings.enabled, value: false);
    await shoot(tester, 'points_off', stores: stores);
  });

  testWidgets('right to left', (tester) async {
    await shoot(
      tester,
      'rtl',
      variant: const WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
    );
  });

  testWidgets('large text', (tester) async {
    await shoot(
      tester,
      'large_text',
      size: const Size(393, 1800),
      variant: const WeftGoldenVariant(name: 'large_text', textScale: 2),
    );
  });

  testWidgets('tablet', (tester) async {
    await shoot(tester, 'tablet', size: const Size(1100, 1000));
  });

  testWidgets('mac', (tester) async {
    await shoot(
      tester,
      'mac_dark',
      mode: WeftThemeMode.dark,
      size: const Size(1100, 900),
      surface: WeftSurface.mac,
    );
  });

  /// High, low and one dragged to its place, in the smart order; the handles
  /// in the user's own.
  for (final (name, order, mode) in [
    ('priority_light', TodoOrder.smart, WeftThemeMode.light),
    ('priority_dark', TodoOrder.smart, WeftThemeMode.dark),
    ('my_order', TodoOrder.mine, WeftThemeMode.light),
  ]) {
    testWidgets(name, (tester) async {
      TodoMarks set(TodoImportance level) =>
          const TodoMarks().withLevel(level, at: todoNow);
      final scene = {for (final item in todoScene()) item.id: item};
      final marks = {
        'songs': set(TodoImportance.high),
        'attic': set(TodoImportance.low),
        'bulbs': TodoMarks(
          pin: pinBetween(
            scene['bulbs']!,
            above: null,
            below: scene['voucher'],
            levelOf: (_) => TodoImportance.normal,
          ),
        ),
      };
      final stores = todoStores(
        items: [
          for (final item in scene.values)
            item.copyWith(marks: marks[item.id] ?? const TodoMarks()),
        ],
      );
      stores.settings.setString(TodoSettings.order, order.name);
      await shoot(tester, name, mode: mode, stores: stores);
    });
  }
}
