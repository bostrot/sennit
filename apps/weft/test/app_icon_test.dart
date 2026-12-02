import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

import 'package:weft/app/app_icon.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/appearance_sheet.dart';

/// Settings → Appearance → App icon: the picker, the controller behind it,
/// and the platform files each variant needs to exist at all.
void main() {
  group('AppIconVariant', () {
    test('reads the platforms\' names, and the default for anything else', () {
      expect(AppIconVariant.fromWire('dark'), AppIconVariant.dark);
      expect(AppIconVariant.fromWire('default'), AppIconVariant.standard);
      expect(AppIconVariant.fromWire(null), AppIconVariant.standard);
      expect(AppIconVariant.fromWire('neon'), AppIconVariant.standard);
    });

    test('has a preview picture for every variant', () {
      for (final variant in AppIconVariant.values) {
        expect(File(variant.asset).existsSync(), isTrue, reason: variant.asset);
      }
    });
  });

  group('platform files', () {
    final alternates = AppIconVariant.values.where(
      (v) => v != AppIconVariant.standard,
    );
    String capitalised(String name) =>
        name[0].toUpperCase() + name.substring(1);

    test('Android has one alias per variant, only the default enabled', () {
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      final aliases = RegExp(
        r'<activity-alias\s+android:name="\.Launcher(\w+)"[^>]*?'
        r'android:icon="@mipmap/(\w+)"\s+android:enabled="(\w+)"',
      ).allMatches(manifest).toList();
      expect(aliases, hasLength(AppIconVariant.values.length));
      for (final variant in AppIconVariant.values) {
        final name = variant == AppIconVariant.standard
            ? 'Default'
            : capitalised(variant.wireName);
        final alias = aliases.singleWhere((m) => m[1] == name);
        expect(
          alias[2],
          variant == AppIconVariant.standard
              ? 'ic_launcher'
              : 'ic_launcher_${variant.wireName}',
        );
        expect(alias[3], '${variant == AppIconVariant.standard}');
      }
      // The launcher entry is the alias's; MainActivity has none of its own,
      // or the drawer would always show the default icon beside the chosen one.
      final main = manifest.substring(
        manifest.indexOf('android:name=".MainActivity"'),
        manifest.indexOf('</activity>'),
      );
      expect(main, isNot(contains('android.intent.category.LAUNCHER')));

      final kotlin = File(
        'android/app/src/main/kotlin/com/bostrot/weft/AppIcon.kt',
      ).readAsStringSync();
      for (final variant in AppIconVariant.values) {
        expect(kotlin, contains('"${variant.wireName}" to ".Launcher'));
      }
    });

    test('Android has an adaptive and a legacy icon for each alternate', () {
      for (final variant in alternates) {
        final name = 'ic_launcher_${variant.wireName}';
        final res = 'android/app/src/main/res';
        expect(File('$res/mipmap-anydpi-v26/$name.xml').existsSync(), isTrue);
        expect(
          File('$res/drawable/${name}_background.xml').existsSync(),
          isTrue,
        );
        for (final density in ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
          expect(File('$res/mipmap-$density/$name.png').existsSync(), isTrue);
          expect(
            File('$res/drawable-$density/${name}_foreground.png').existsSync(),
            isTrue,
          );
        }
      }
    });

    test('iOS has an icon set for each alternate, and builds all of them', () {
      final project = File(
        'ios/Runner.xcodeproj/project.pbxproj',
      ).readAsStringSync();
      final listed = RegExp(
        r'ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES = "([^"]+)"',
      ).allMatches(project).map((m) => m[1]!.split(' ').toSet()).toList();
      // Debug, Release and Profile of the Runner target.
      expect(listed, hasLength(3));
      for (final variant in alternates) {
        final set = 'AppIcon-${capitalised(variant.wireName)}';
        expect(
          File(
            'ios/Runner/Assets.xcassets/$set.appiconset/icon.png',
          ).existsSync(),
          isTrue,
          reason: set,
        );
        for (final names in listed) {
          expect(names, contains(set));
        }
      }
    });
  });

  group('AppIconController', () {
    test('starts from what the OS shows', () async {
      final platform = _FakePlatform(current: 'sunset');
      final container = _container(platform);
      expect(
        await container.read(appIconProvider.future),
        AppIconVariant.sunset,
      );
    });

    test('is the default when the platform cannot say', () async {
      final container = _container(_FakePlatform(throws: true));
      expect(
        await container.read(appIconProvider.future),
        AppIconVariant.standard,
      );
    });

    test('switches, and asks the OS by wire name', () async {
      final platform = _FakePlatform();
      final container = _container(platform);
      await container.read(appIconProvider.future);
      final ok = await container
          .read(appIconProvider.notifier)
          .select(AppIconVariant.grape);
      expect(ok, isTrue);
      expect(platform.sets, ['grape']);
      expect(container.read(appIconProvider).value, AppIconVariant.grape);
    });

    test('keeps the previous icon when the OS refuses', () async {
      final platform = _FakePlatform(current: 'dark', accept: false);
      final container = _container(platform);
      await container.read(appIconProvider.future);
      final ok = await container
          .read(appIconProvider.notifier)
          .select(AppIconVariant.light);
      expect(ok, isFalse);
      expect(container.read(appIconProvider).value, AppIconVariant.dark);
    });

    test('does not ask again for the icon already showing', () async {
      final platform = _FakePlatform(current: 'mono');
      final container = _container(platform);
      await container.read(appIconProvider.future);
      await container
          .read(appIconProvider.notifier)
          .select(AppIconVariant.mono);
      expect(platform.sets, isEmpty);
    });
  });

  group('AppIconPicker', () {
    testWidgets('shows every icon, marks the current one, and switches', (
      tester,
    ) async {
      final platform = _FakePlatform(current: 'forest');
      await _pumpPicker(tester, platform);

      for (final variant in AppIconVariant.values) {
        expect(
          find.byKey(ValueKey('app-icon-${variant.wireName}')),
          findsOneWidget,
        );
      }
      expect(find.text('App icon'), findsOneWidget);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Forest')),
        matchesSemantics(
          label: 'Forest',
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
          hasTapAction: true,
          isFocusable: true,
        ),
      );

      await tester.tap(find.byKey(const ValueKey('app-icon-dark')));
      await tester.pumpAndSettle();
      expect(platform.sets, ['dark']);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('says so when the OS refuses', (tester) async {
      final platform = _FakePlatform(accept: false);
      await _pumpPicker(tester, platform);
      await tester.tap(find.byKey(const ValueKey('app-icon-light')));
      await tester.pumpAndSettle();
      expect(find.text('Couldn’t change the app icon.'), findsOneWidget);
    });

    testWidgets('tells Android users the launcher can lag', (tester) async {
      await _pumpPicker(tester, _FakePlatform());
      expect(
        find.text('Your launcher may take a moment to show the new icon.'),
        findsOneWidget,
      );
    });

    testWidgets('is offered in the appearance sheet', (tester) async {
      await _pumpPicker(
        tester,
        _FakePlatform(),
        child: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => showAppearanceSheet(context),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(AppIconPicker), findsOneWidget);
    });
  });
}

ProviderContainer _container(AppIconPlatform platform) {
  final container = ProviderContainer(
    overrides: [appIconPlatformProvider.overrideWithValue(platform)],
  );
  addTearDown(container.dispose);
  return container;
}

Future<void> _pumpPicker(
  WidgetTester tester,
  AppIconPlatform platform, {
  Widget child = const AppIconPicker(),
}) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  // The rest of the appearance sheet reads settings.
  final stores = WeftStores.inMemory();
  addTearDown(stores.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appIconPlatformProvider.overrideWithValue(platform),
        storesProvider.overrideWithValue(stores),
        storesBootstrapProvider.overrideWith((ref) async => stores),
      ],
      child: MaterialApp(
        localizationsDelegates: weftLocalizationsDelegates,
        supportedLocales: weftSupportedLocales,
        theme: WeftTheme.build(brightness: Brightness.light),
        home: Scaffold(body: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _FakePlatform implements AppIconPlatform {
  _FakePlatform({
    String current = 'default',
    this.accept = true,
    this.throws = false,
  }) : showing = current;

  @override
  Future<String?> current() async {
    if (throws) throw Exception('no channel');
    return showing;
  }

  final String showing;
  final bool accept;
  final bool throws;
  final List<String> sets = [];

  @override
  Future<bool> set(String wireName) async {
    sets.add(wireName);
    return accept;
  }
}
