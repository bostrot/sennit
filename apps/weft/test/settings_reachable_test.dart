/// Every setting that existed before the settings were rearranged is still
/// there: by going to it, with "Show advanced settings" on and off, and by
/// searching for the name it had.
///
/// The lists below were written down from the settings as they were in 1.0.48
/// and are not derived from the code, so a row that gets lost fails here. A
/// setting that moves again changes its line.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/advanced_settings.dart';
import 'package:weft/app/camera_photos.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/settings/link_previews_screen.dart';
import 'package:weft/features/settings/look_screen.dart';
import 'package:weft/features/settings/notifications_screen.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/features/settings/settings_search.dart';
import 'package:weft/features/settings/settings_section.dart';
import 'package:weft/features/settings/storage_screen.dart';
import 'package:weft/features/settings/surfaces_screen.dart';
import 'package:weft/services/agenda/native_calendar.dart';
import 'package:weft/services/audio/voice_earpiece.dart';
import 'package:weft/services/links/link_preview_service.dart'
    show LinkPreviewSettings;
import 'package:weft/services/snapshot/snapshot_writer.dart'
    show SnapshotSettings;
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import 'support/fake_native_calendar.dart';
import 'support/golden_harness.dart';
import 'support/session_fakes.dart';
import 'support/settings_pages.dart';

final _en = lookupAppL10n(const Locale('en'));

/// A row of the old settings page: what it was called, where it is now and,
/// where it changed, what it is called now.
typedef _Moved = (
  String was,
  SettingsPage page,
  AdvancedArea? fold,
  String is_,
);

_Moved _row(String was, SettingsPage page, {AdvancedArea? fold, String? now}) =>
    (was, page, fold, now ?? was);

final _oldStartPage = <_Moved>[
  // Chats.
  _row(_en.settingsMergedChatsTitle, SettingsPage.chats),
  _row(_en.labelsTitle, SettingsPage.chats, fold: AdvancedArea.chats),
  _row(_en.settingsSmsTitle, SettingsPage.messengers),
  _row(_en.settingsStickersTitle, SettingsPage.chats, fold: AdvancedArea.chats),
  _row(_en.settingsStorageTitle, SettingsPage.chats),
  _row(_en.settingsStatusesTitle, SettingsPage.chats),
  // Look & feel; Appearance, Notifications and AI are entries now.
  _row(_en.mainScreenSettingsTitle, SettingsPage.look, fold: AdvancedArea.look),
  _row(_en.settingsKeepArchivedTitle, SettingsPage.chats),
  _row(_en.settingsShortcutsTitle, SettingsPage.help),
  // Search & intelligence.
  _row(_en.aiComposerButtonTitle, SettingsPage.chats),
  _row(_en.settingsAgendaTitle, SettingsPage.chats),
  _row(
    _en.settingsSendWithReturnTitle,
    SettingsPage.chats,
    fold: AdvancedArea.chats,
  ),
  _row(
    _en.settingsSendOnEnterHardwareTitle,
    SettingsPage.chats,
    fold: AdvancedArea.chats,
  ),
  _row(_en.settingsMediaQualityTitle, SettingsPage.chats),
  _row(
    _en.settingsHiddenNetworksTitle,
    SettingsPage.messengers,
    fold: AdvancedArea.messengers,
  ),
  // Privacy & security.
  _row(_en.settingsReadReceiptsTitle, SettingsPage.privacy),
  _row(_en.settingsSharePresenceTitle, SettingsPage.privacy),
  _row(_en.settingsContactNamesTitle, SettingsPage.privacy),
  _row(_en.settingsScreenShieldTitle, SettingsPage.privacy),
  _row(_en.settingsLinkPreviewsTitle, SettingsPage.privacy),
  _row(_en.settingsDeviceSyncTitle, SettingsPage.account),
  _row(_en.settingsDevicesTitle, SettingsPage.account),
  _row(_en.settingsAppLockTitle, SettingsPage.privacy),
  _row(
    _en.settingsEncryptionTitle,
    SettingsPage.privacy,
    now: _en.settingsRecoveryKeyTitle,
  ),
  _row(_en.settingsBackupTitle, SettingsPage.privacy),
  // Connections.
  _row(_en.settingsSurfacesTitle, SettingsPage.look),
  _row(_en.deviceCalendarTitle, SettingsPage.chats),
  _row(_en.settingsIntegrationsTitle, SettingsPage.tools),
  _row(_en.settingsSennitWebTitle, SettingsPage.tools),
  _row(_en.settingsMcpTitle, SettingsPage.tools),
  // Account and About. Sennit Pro is in sennit_pro_test, Updates in
  // update_test: both need a build that has them.
  _row(_en.profilePictureTitle, SettingsPage.account),
  _row(_en.settingsDeleteAccountTitle, SettingsPage.account),
  _row(_en.settingsAboutTitle, SettingsPage.help),
  _row(_en.debugLogTitle, SettingsPage.help, now: _en.settingsReportTitle),
  _row(_en.settingsStarTitle, SettingsPage.help),
  _row(_en.settingsUsageStatsTitle, SettingsPage.privacy),
];

/// The rows that are pages of their own on the start page now.
final _oldEntries = <(String, SettingsPage)>[
  (_en.settingsBridgesTitle, SettingsPage.messengers),
  (_en.settingsAppearanceTitle, SettingsPage.look),
  (_en.settingsNotificationsTitle, SettingsPage.notifications),
  (_en.settingsAiTitle, SettingsPage.ai),
];

/// The settings on the pages below, by page: what stands in the open, and
/// what in the folded part.
final _oldPages = <(Widget, AdvancedArea, List<String>, List<String>)>[
  (
    const NotificationsScreen(),
    AdvancedArea.notifications,
    [
      _en.notificationsTitle,
      _en.settingsNetworksSectionTitle,
      _en.callAppsTitle,
      _en.chatSoundTitle,
      _en.notificationsShowPreviewsTitle,
      _en.notificationsSmartRepliesTitle,
      _en.replyRemindersTitle,
      _en.occasionsTitle,
      _en.notificationsQuietHoursTitle,
      _en.notificationsQuietFrom,
      _en.notificationsQuietUntil,
      _en.notificationsMutedChatsTitle,
    ],
    [
      _en.notificationsMentionsOnlyTitle,
      _en.notificationsMentionsBypassTitle,
      _en.notificationsReactionsTitle,
      _en.notificationsReactionsSoundTitle,
      _en.notificationsLetMentionsThrough,
      _en.notificationsDeliverSilentlyTitle,
      _en.notificationsStayConnectedTitle,
      _en.notificationsUnifiedPushTitle,
      _en.notificationsPushTitle,
      _en.notificationsPushModeSennit,
      _en.notificationsPushModeCustom,
      _en.notificationsTestTitle,
    ],
  ),
  (
    const LookScreen(),
    AdvancedArea.look,
    [
      _en.appearanceDesign,
      _en.appearanceThemeHeading,
      _en.appearanceAccentHeading,
      _en.appearanceTextSize,
      _en.appearanceAppIcon,
      _en.settingsSurfacesTitle,
    ],
    [
      _en.appearanceDensityHeading,
      _en.appearanceMessageTextSize,
      _en.mainScreenSettingsTitle,
      _en.appearanceHideDeletedTitle,
      _en.appearanceEmojiBubbleTitle,
      _en.appearanceRailMultiSelectTitle,
    ],
  ),
  (
    const StorageScreen(),
    AdvancedArea.storage,
    [
      _en.storageAutoDownloadTitle,
      // Was under Appearance.
      _en.appearanceAutoplayTitle,
      _en.storageSpaceTitle,
      _en.storageLimitTitle,
      _en.storageClear,
    ],
    [_en.storagePrefetchTitle],
  ),
  (
    const LinkPreviewsScreen(),
    AdvancedArea.previews,
    [_en.linkPreviewsShowTitle],
    [
      _en.linkPreviewsEncryptedTitle,
      _en.settingsNetworksSectionTitle,
      _en.linkPreviewsCacheTitle,
    ],
  ),
  (
    const SurfacesScreen(),
    AdvancedArea.widgets,
    [_en.surfacesWidgetsTitle, _en.surfacesWatchTitle],
    [
      _en.surfacesPreviewsTitle,
      _en.surfacesNamesTitle,
      _en.settingsNetworksSectionTitle,
    ],
  ),
];

/// Settings that existed and that search did not find before it was made to
/// find everything are in here as well as those it did.
final _oldNamesElsewhere = <String>[
  // Lists rather than settings: in the menu and in "New chat".
  _en.broadcastListsTitle,
  _en.settingsScheduledTitle,
  // A second door to the switch in Notifications.
  _en.settingsScreenShieldNotificationsTitle,
  _en.settingsEndpointsTitle,
  _en.settingsModelsTitle,
  _en.settingsAutoReplyTitle,
  _en.personMemorySettingsTitle,
  _en.aiAdvancedTitle,
  _en.aiFeaturesTitle,
  _en.aiPrivacyTitle,
  _en.aiPromptsSectionTitle,
  _en.endpointsLlmTitle,
  _en.endpointsThinkingTitle,
  _en.endpointsLimitsTitle,
  _en.endpointsEmbeddingsTitle,
  _en.endpointsTranscriptionTitle,
  _en.endpointsTranscriptionLanguageField,
  _en.endpointsAutoTranscribeTitle,
  _en.appLockBiometricsTitle,
  _en.appLockAfterTitle,
  _en.mainScreenTitleHeading,
  _en.mainScreenShortcutsHeading,
  // The feature tour became Discover, with an entry on the start page.
  _en.discoverTitle,
  _en.discoverTipsSwitch,
  _en.deviceSyncEnableTitle,
  _en.deviceSyncSecretsTitle,
  _en.securityRecoveryTitle,
  _en.securityRestoreTitle,
  _en.securityReplaceKeyButton,
  _en.backupExportSectionTitle,
  _en.backupIncludeMediaTitle,
  _en.backupRestoreSectionTitle,
  _en.integrationsCalendarTitle,
  _en.integrationsCalendarForAiTitle,
  _en.integrationsHomeAssistantTitle,
  _en.integrationsPaperlessTitle,
  _en.sennitWebServeTitle,
  _en.sennitWebRelayTitle,
  _en.mcpRunServerTitle,
  _en.mcpTunnelTitle,
  _en.mcpApiKeysTitle,
  _en.notificationsBatteryToggleTitle,
  _en.smsRoleTitle,
  _en.smsRcsTitle,
];

void main() {
  const tall = Size(700, 9000);

  Future<WeftStores> pump(
    WidgetTester tester,
    Widget page, {
    required bool advanced,
    WeftStores? stores,
  }) async {
    final used = stores ?? WeftStores.inMemory();
    used.settings.setBool(WeftSettings.showAdvanced, value: advanced);
    await pumpWeft(
      tester,
      page,
      size: tall,
      stores: used,
      ownUserId: '@alex:example.org',
      keyBackup: FakeKeyBackup(
        status0: const KeyBackupStatus(
          state: KeyBackupState.upToDate,
          crossSigningEnabled: true,
          version: '3',
          keyCount: 4,
        ),
      ),
      deviceManager: FakeDeviceManager(const []),
      nativeCalendar: FakeNativeCalendar(accessNow: CalendarAccess.full),
      settle: false,
    );
    await tester.pumpAndSettle();
    return used;
  }

  /// Runs [body] as on a phone with Android, which has the most settings.
  void onAndroid(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          await body(tester);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });

  for (final advanced in [false, true]) {
    final state = advanced ? 'advanced on' : 'advanced off';

    onAndroid('every row of the old settings page has a place, $state', (
      tester,
    ) async {
      for (final page in SettingsPage.values) {
        final rows = _oldStartPage.where((row) => row.$2 == page).toList();
        if (rows.isEmpty) continue;
        await pump(tester, const SettingsScreen(), advanced: advanced);
        if (page == SettingsPage.tools && !advanced) {
          // Not listed until it is used; search leads there, below.
          expect(
            find.byKey(const ValueKey('settings-entry-tools')),
            findsNothing,
          );
          continue;
        }
        await openSettingsPage(tester, page);
        for (final (_, _, fold, title) in rows) {
          if (fold != null && !advanced) {
            expect(find.text(title), findsNothing, reason: title);
          } else {
            expect(find.text(title), findsOneWidget, reason: title);
          }
        }
        final folds = {for (final row in rows) ?row.$3};
        if (!advanced && folds.isNotEmpty) {
          await unfold(tester, folds.single);
          for (final row in rows) {
            expect(find.text(row.$4), findsOneWidget, reason: row.$4);
          }
        }
        await tester.pumpWidget(const SizedBox());
      }
    });

    onAndroid('every setting on the pages below has a place, $state', (
      tester,
    ) async {
      for (final (page, fold, open, folded) in _oldPages) {
        final stores = WeftStores.inMemory();
        // Everything on that other rows wait for.
        stores.settings.setJson(
          WeftSettings.notifyPolicy,
          NotificationPolicy(
            quietHours: QuietHours(
              startMinute: 1320,
              endMinute: 420,
              offsetMinutes: 0,
            ),
          ).toJson(),
        );
        const LinkPreviewSettings(enabled: true).writeTo(stores.settings);
        const SnapshotSettings(widgets: true).writeTo(stores.settings);
        await pump(tester, page, advanced: advanced, stores: stores);
        for (final title in open) {
          expect(find.text(title), findsWidgets, reason: '$page: $title');
        }
        if (!advanced) {
          for (final title in folded.toSet().difference(open.toSet())) {
            expect(find.text(title), findsNothing, reason: '$page: $title');
          }
          await unfold(tester, fold);
        }
        for (final title in [...open, ...folded]) {
          expect(find.text(title), findsWidgets, reason: '$page: $title');
        }
        await tester.pumpWidget(const SizedBox());
      }
      // One more page down, and not folded there.
      await pump(tester, const MainScreenSettingsScreen(), advanced: advanced);
      expect(find.text(_en.mainScreenTitleHeading), findsOneWidget);
      expect(find.text(_en.mainScreenShortcutsHeading), findsOneWidget);
    });

    onAndroid('search knows every name a setting had, $state', (tester) async {
      await pump(tester, const SettingsScreen(), advanced: advanced);
      final all = _all(tester);
      final names =
          {
              for (final row in _oldStartPage) ...[row.$1, row.$4],
              for (final (was, _) in _oldEntries) was,
              for (final (_, _, open, folded) in _oldPages) ...[
                ...open,
                ...folded,
              ],
              ..._oldNamesElsewhere,
            }
            // Parts of a row that is there itself.
            ..removeAll([
              _en.notificationsQuietFrom,
              _en.notificationsQuietUntil,
              _en.notificationsPushModeSennit,
              _en.notificationsPushModeCustom,
            ]);
      final lost = [
        for (final name in names)
          if (!searchSettings(
            all,
            name,
          ).any((e) => e.title == name || e.keywords.contains(name)))
            name,
      ];
      expect(lost, isEmpty);

      // And the page an old entry became comes first.
      for (final (was, page) in _oldEntries) {
        expect(searchSettings(all, was).first.title, page.title(_en));
      }
    });
  }

  onAndroid('a phone with a camera and the sensor has both rows', (
    tester,
  ) async {
    for (final page in <Widget>[
      const StorageScreen(),
      const SettingsScreen(),
    ]) {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(WeftStores.inMemory()),
            chatRepositoryProvider.overrideWithValue(DemoChatRepository()),
            canKeepCameraPhotosProvider.overrideWith((_) async => true),
            raiseToListenSupportedProvider.overrideWith((_) async => true),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            home: page,
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final title in [_en.keepPhotosTitle, _en.raiseToListenTitle]) {
        if (page is StorageScreen) {
          expect(find.text(title), findsOneWidget);
        } else {
          // Known once the phone has answered.
          _all(tester);
          await tester.pumpAndSettle();
          expect(searchSettings(_all(tester), title).first.trail, [
            _en.settingsSectionChats,
            _en.settingsStorageTitle,
          ]);
        }
      }
      await tester.pumpWidget(const SizedBox());
    }
  });

  onAndroid('every search result leads to its row, unfolded and marked', (
    tester,
  ) async {
    await pump(tester, const SettingsScreen(), advanced: false);
    final count = _all(tester).length;
    await tester.pumpWidget(const SizedBox());
    final astray = <String>[];
    for (var i = 0; i < count; i++) {
      final stores = await pump(
        tester,
        const SettingsScreen(),
        advanced: false,
      );
      const LinkPreviewSettings(enabled: true).writeTo(stores.settings);
      final entry = _all(tester)[i];
      entry.open!(tester.element(find.byType(SettingsScreen)));
      // Some pages keep asking and never settle.
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 400));
      }
      final marked = find.byKey(const ValueKey('settings-target-mark'));
      // A door is gone through; everything else is shown where it stands.
      final targets = find.byType(SettingsTarget).evaluate().isNotEmpty;
      // This device has no text messages, and the main screen's page, a list to
      // sort, and Discover are no lists of settings.
      final short =
          entry.trail.contains(_en.settingsSmsTitle) ||
          entry.trail.contains(_en.mainScreenSettingsTitle) ||
          entry.trail.contains(_en.discoverTitle);
      if (targets && !short && marked.evaluate().isEmpty) {
        astray.add([...entry.trail, entry.title].join(' › '));
      }
      final failure = tester.takeException();
      if (failure is Error) debugPrintStack(stackTrace: failure.stackTrace);
      expect(failure, isNull, reason: entry.title);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }
    expect(astray.join('\n'), isEmpty);
  });
}

List<SettingsSearchEntry> _all(WidgetTester tester) => allSettings(
  tester.element(find.byType(SettingsScreen)),
  tester.element(find.byType(SettingsScreen)) as WidgetRef,
);
