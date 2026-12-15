import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/features/notifications/call_apps_screen.dart';
import 'package:weft/services/notifications/call_apps.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

/// What the platform says, without one: which apps are installed and which
/// settings were asked for.
class FakeCallAppSettings implements CallAppSettings {
  FakeCallAppSettings({this.canOpen = true, this.installedPackages = const {}});

  @override
  final bool canOpen;

  /// Package names on this pretend device.
  final Set<String> installedPackages;

  final opened = <String>[];

  @override
  Future<List<InstalledCallApp>> installed(Set<ChatNetwork> networks) async => [
    for (final app in kCallApps)
      if (networks.contains(app.network))
        if (app.packages.where(installedPackages.contains).firstOrNull
            case final package?)
          (app: app, package: canOpen ? package : null),
  ];

  @override
  Future<bool> open(String package) async {
    opened.add(package);
    return true;
  }
}

/// The page that recommends keeping the other messengers for calls.
///
/// What has to hold: only networks that are both connected and installed are
/// listed, each says where its switch is, and on a platform that can open
/// another app's settings the button opens that app's and no other.
void main() {
  Future<void> pump(
    WidgetTester tester, {
    required FakeCallAppSettings settings,
    required List<ChatNetwork> connected,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          callAppSettingsProvider.overrideWithValue(settings),
          availableNetworksProvider.overrideWithValue([
            for (final network in connected) InboxNetwork(network),
          ]),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home: const CallAppsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('lists connected networks whose app is installed', (
    tester,
  ) async {
    await pump(
      tester,
      settings: FakeCallAppSettings(
        // Discord is installed but not connected; Telegram connected but not
        // installed. Neither belongs on the page.
        installedPackages: {
          'com.whatsapp',
          'org.thoughtcrime.securesms',
          'com.discord',
        },
      ),
      connected: [
        ChatNetwork.whatsapp,
        ChatNetwork.signal,
        ChatNetwork.telegram,
        ChatNetwork.slack,
      ],
    );

    expect(find.text('Calls in other apps'), findsOneWidget);
    expect(find.text('WhatsApp'), findsOneWidget);
    expect(find.text('Signal'), findsOneWidget);
    expect(find.text('Telegram'), findsNothing);
    expect(find.text('Discord'), findsNothing);
    expect(
      find.textContaining('turn off “Show notifications” for messages'),
      findsOneWidget,
    );
    expect(find.text('Settings'), findsNWidgets(2));
  });

  testWidgets('the button opens that app’s notification settings', (
    tester,
  ) async {
    final settings = FakeCallAppSettings(
      installedPackages: {'com.whatsapp.w4b'},
    );
    await pump(tester, settings: settings, connected: [ChatNetwork.whatsapp]);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(settings.opened, ['com.whatsapp.w4b']);
  });

  testWidgets('where no settings can be opened, the steps are text only', (
    tester,
  ) async {
    await pump(
      tester,
      settings: FakeCallAppSettings(
        canOpen: false,
        installedPackages: {'org.telegram.messenger'},
      ),
      connected: [ChatNetwork.telegram],
    );

    expect(find.text('Telegram'), findsOneWidget);
    expect(find.textContaining('Notifications and Sounds'), findsOneWidget);
    expect(find.byType(TextButton), findsNothing);
  });

  testWidgets('says so when there is nothing to set up', (tester) async {
    await pump(
      tester,
      settings: FakeCallAppSettings(),
      connected: [ChatNetwork.whatsapp],
    );
    expect(
      find.text(
        'None of your connected messengers with calls has its app on this '
        'device.',
      ),
      findsOneWidget,
    );
  });
}
