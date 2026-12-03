import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:weft_design/weft_design.dart';

import 'package:weft/app/design_strings.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/inbox/inbox_shell.dart';

import '../../test/perf/support/long_chat_repository.dart';

/// Frame times for scrolling a long chat and the chat list, held to budgets.
///
///   cd apps/weft
///   flutter drive --profile -d linux \
///     --driver test_driver/perf_driver.dart \
///     --target integration_test/perf/scroll_budget_test.dart \
///     --dart-define=WEFT_DEMO=true
///
/// (`-d macos` on a Mac.) The widget tests in `test/perf/` count the work a
/// scroll does; this is the other half, the engine's own frame timings in a
/// profile build: build and raster p90 and p99, and how many frames missed a
/// 60Hz budget, for each scenario. It prints one `PERF {…}` line per scenario
/// and the driver writes all of them to `build/perf_response_data.json`.
///
/// The budgets are generous on purpose — a shared CI runner draws through
/// software GL and shares its cores — so this fails for a stutter anyone
/// would see, not for a runner having a slow day. It runs nightly and on
/// demand from `.github/workflows/perf.yml`, never as a pull-request gate.
/// Each budget can be raised for one run with `--dart-define`, e.g.
/// `PERF_BUILD_P90_MS=24`. See `docs/testing/performance.md`.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets(
    'scrolling a long chat and the chat list within frame budgets',
    (tester) async {
      expect(
        kDemoMode,
        isTrue,
        reason: 'Run with --dart-define=WEFT_DEMO=true',
      );
      await initializeDateFormatting();
      await binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => binding.setSurfaceSize(null));

      final repository = LongChatRepository(chatCount: 1000);
      final container = ProviderContainer(
        overrides: [
          chatRepositoryProvider.overrideWithValue(repository),
          catchingUpProvider.overrideWith((ref) => Stream.value(false)),
        ],
      );
      addTearDown(container.dispose);
      await container.read(storesBootstrapProvider.future);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: const Locale('en'),
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: const WeftAppearance().themeFor(
              Brightness.light,
              surface: WeftSurface.touch,
              pointer: false,
            ),
            builder: (context, child) => WeftDesignStringsScope(
              strings: weftDesignStringsFrom(context.l10n),
              child: child ?? const SizedBox.shrink(),
            ),
            home: const InboxShell(),
          ),
        ),
      );
      await _run(tester, const Duration(seconds: 1));

      final failures = <String>[];
      Future<void> measure(String name, Future<void> Function() body) async {
        await binding.watchPerformance(body, reportKey: name);
        final summary = (binding.reportData![name]! as Map)
            .cast<String, Object?>();
        // ignore: avoid_print
        print('PERF ${jsonEncode({'scenario': name, ...summary})}');
        failures.addAll(_overBudget(name, summary));
      }

      final inbox = find
          .ancestor(
            of: find.byType(ChatTile).first,
            matching: find.byType(Scrollable),
          )
          .first;
      await measure('chat_list_scroll', () async {
        for (var i = 0; i < 6; i++) {
          await tester.fling(inbox, const Offset(0, -500), 4000);
          await _run(tester, const Duration(milliseconds: 800));
        }
        for (var i = 0; i < 3; i++) {
          await tester.fling(inbox, const Offset(0, 500), 4000);
          await _run(tester, const Duration(milliseconds: 800));
        }
      });

      await tester.fling(inbox, const Offset(0, 5000), 8000);
      await _run(tester, const Duration(seconds: 1));
      await tester.tap(find.text('Long merged chat').first);
      await _run(tester, const Duration(milliseconds: 1500));
      expect(find.byType(ChatView), findsOneWidget);

      final thread = find
          .descendant(
            of: find.byType(ChatView),
            matching: find.byType(Scrollable),
          )
          .first;
      await measure('chat_scroll_back', () async {
        for (var i = 0; i < 10; i++) {
          await tester.fling(thread, const Offset(0, 500), 5000);
          await _run(tester, const Duration(milliseconds: 800));
        }
      });

      expect(failures, isEmpty, reason: 'frame budgets');
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}

/// Lets real frames run for [duration].
Future<void> _run(WidgetTester tester, Duration duration) async {
  final end = DateTime.now().add(duration);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// The budgets, in milliseconds and as a share of frames. A phone or a Mac
/// in profile mode builds a scrolling frame of these screens in 2–6ms; the
/// numbers here leave a slow runner room and still fail a scroll that
/// stutters. The regression 3d2aa116 fixed cost 10ms per bubble on a Mac —
/// tens of milliseconds a frame while new bubbles scrolled in.
const _buildP90 = int.fromEnvironment('PERF_BUILD_P90_MS', defaultValue: 16);
const _buildP99 = int.fromEnvironment('PERF_BUILD_P99_MS', defaultValue: 40);
const _rasterP90 = int.fromEnvironment('PERF_RASTER_P90_MS', defaultValue: 40);
const _rasterP99 = int.fromEnvironment('PERF_RASTER_P99_MS', defaultValue: 100);
const _missedBuildPercent = int.fromEnvironment(
  'PERF_MISSED_BUILD_PERCENT',
  defaultValue: 10,
);

List<String> _overBudget(String name, Map<String, Object?> summary) {
  double read(String key) => (summary[key]! as num).toDouble();
  final frames = read('frame_count');
  final missed = read('missed_frame_build_budget_count');
  return [
    if (frames < 30) '$name: only ${frames.round()} frames measured',
    for (final (key, budget) in [
      ('90th_percentile_frame_build_time_millis', _buildP90),
      ('99th_percentile_frame_build_time_millis', _buildP99),
      ('90th_percentile_frame_rasterizer_time_millis', _rasterP90),
      ('99th_percentile_frame_rasterizer_time_millis', _rasterP99),
    ])
      if (read(key) > budget) '$name: $key ${read(key)} > $budget',
    if (frames > 0 && missed * 100 / frames > _missedBuildPercent)
      '$name: ${missed.round()} of ${frames.round()} frames missed the build '
          'budget (> $_missedBuildPercent%)',
  ];
}
