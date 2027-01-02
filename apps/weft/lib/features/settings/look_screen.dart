import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/advanced_settings.dart';
import '../../app/app_icon.dart';
import '../../app/localisation.dart';
import '../../app/session_providers.dart' show kRemoteClient;
import 'appearance_sheet.dart';
import 'design_picker.dart';
import 'main_screen_settings_screen.dart';
import 'settings_section.dart';
import 'surfaces_screen.dart';

/// Settings › Look: how Sennit looks, on this device and on its widgets.
///
/// The first controls are also in the quick sheet behind the palette icon
/// ([showAppearanceSheet]), which leads here for the rest.
class LookScreen extends ConsumerWidget {
  const LookScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;

    void push(Widget screen) => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));

    Widget control(Widget child) => Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.sm,
      ),
      child: Align(alignment: AlignmentDirectional.centerStart, child: child),
    );

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.settingsLookTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: EdgeInsets.only(
            bottom: WeftSpace.xxl + MediaQuery.paddingOf(context).bottom,
          ),
          children: [
            if (WeftDesign.offered.length > 1) ...[
              SettingsGroupTitle(l10n.appearanceDesign),
              control(const DesignPicker()),
            ],
            SettingsGroupTitle(l10n.appearanceThemeHeading),
            control(const ThemeModePicker()),
            SettingsGroupTitle(l10n.appearanceAccentHeading),
            control(const AccentPicker()),
            SettingsGroupTitle(l10n.appearanceTextSize),
            control(const TextSizeControl(heading: false)),
            if (appIconSupported) ...[
              SettingsGroupTitle(l10n.appearanceAppIcon),
              control(const AppIconPicker(heading: false)),
            ],
            // A browser has neither.
            if (!kRemoteClient) ...[
              const SettingsGroupBreak(),
              ListTile(
                key: const ValueKey('look-widgets'),
                leading: const Icon(Icons.widgets_outlined),
                title: Text(l10n.settingsSurfacesTitle),
                subtitle: Text(l10n.settingsSurfacesSubtitle),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => push(const SurfacesScreen()),
              ),
            ],
            SettingsAdvanced(
              area: AdvancedArea.look,
              summary: l10n.settingsAdvancedLookSummary,
              children: [
                SettingsGroupTitle(l10n.appearanceDensityHeading),
                control(const DensityControl()),
                SettingsGroupTitle(l10n.appearanceMessageTextSize),
                control(const MessageTextSizeControl(heading: false)),
                const SettingsGroupBreak(),
                // The phone and tablet header's; the Mac layout has a toolbar
                // of its own and no such header.
                if (!context.isMac)
                  ListTile(
                    key: const ValueKey('look-main-screen'),
                    title: Text(l10n.mainScreenSettingsTitle),
                    subtitle: Text(mainScreenSettingsSubtitle(context, ref)),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => push(const MainScreenSettingsScreen()),
                  ),
                const HideDeletedToggle(),
                const EmojiBubbleToggle(),
                const SeveralNetworksToggle(),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
