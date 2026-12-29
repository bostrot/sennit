import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/localisation.dart';
import '../../app/stores.dart';
import '../../app/update_providers.dart';
import '../../services/backup/backup_service.dart' show kSennitVersion;
import '../../services/update/app_update.dart';
import '../../services/update/update_service.dart';
import 'settings_section.dart';

/// The command a Homebrew install updates with.
const String kBrewUpgrade = 'brew upgrade --cask sennit';

/// New versions for copies no store updates: what is out, the button that
/// installs it, and whether to be told.
class UpdatesScreen extends ConsumerWidget {
  const UpdatesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final state = ref.watch(updateControllerProvider);
    final controller = ref.read(updateControllerProvider.notifier);
    final source = ref.watch(installSourceProvider).value;
    ref.watch(settingsRevisionProvider);
    SettingsStore? settings;
    try {
      settings = ref.watch(storesProvider).settings;
    } on Object {
      settings = null;
    }

    final status = switch (state) {
      UpdateIdle(upToDate: true) => l10n.updatesUpToDate,
      UpdateIdle() => l10n.updatesNotChecked,
      UpdateChecking() => l10n.updatesChecking,
      UpdateAvailable(:final release) || UpdateReady(:final release) =>
        l10n.updateAvailableTitle('${release.version}'),
      UpdateDownloading(:final fraction) => l10n.updatesDownloading(
        ((fraction ?? 0) * 100).round(),
      ),
      UpdateFailed(:final error) => updateErrorText(l10n, error),
      UpdateInAppStore(:final version) => l10n.updatesInAppStore('$version'),
    };

    final release = switch (state) {
      UpdateAvailable(:final release) ||
      UpdateDownloading(:final release) ||
      UpdateReady(:final release) => release,
      UpdateFailed(:final release) => release,
      _ => null,
    };

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.settingsUpdatesTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            SettingsSectionHeader(
              title: l10n.updatesInstalled(kSennitVersion),
              subtitle: status,
            ),
            if (state case UpdateDownloading(:final fraction))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
                child: LinearProgressIndicator(value: fraction),
              ),
            if (state case UpdateChecking())
              const Padding(
                padding: EdgeInsets.symmetric(vertical: WeftSpace.sm),
                child: LinearProgressIndicator(),
              ),
            if (state case UpdateReady(:final error?))
              Padding(
                padding: const EdgeInsets.only(top: WeftSpace.sm),
                child: Text(
                  updateErrorText(l10n, error),
                  style: TextStyle(color: context.colors.error),
                ),
              ),
            if (release != null && release.notes.isNotEmpty) ...[
              const SizedBox(height: WeftSpace.md),
              Text(l10n.updatesWhatsNew, style: context.text.titleSmall),
              const SizedBox(height: WeftSpace.xs),
              for (final note in release.notes)
                Padding(
                  padding: const EdgeInsets.only(bottom: WeftSpace.xxs),
                  // l10n-ignore: a bullet before a release-note line, which is English on the release page.
                  child: Text('• $note', style: context.text.bodyMedium),
                ),
            ],
            const SizedBox(height: WeftSpace.md),
            if (source != null && release != null)
              _Actions(state: state, source: source, release: release),
            if (state case UpdateInAppStore(:final page))
              FilledButton.icon(
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                label: Text(l10n.updatesOpenAppStore),
                onPressed: () => unawaited(
                  launchUrl(page, mode: LaunchMode.externalApplication),
                ),
              ),
            if (source != null && !source.storeManaged) ...[
              const SizedBox(height: WeftSpace.sm),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(l10n.updatesCheckNow),
                  onPressed:
                      state is UpdateChecking || state is UpdateDownloading
                      ? null
                      : () => unawaited(controller.check(manual: true)),
                ),
              ),
              const Divider(height: WeftSpace.xl),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.updatesNotifyTitle),
                subtitle: Text(l10n.updatesNotifySubtitle),
                value:
                    settings?.getBool(
                      WeftSettings.updateNotify,
                      fallback: true,
                    ) ??
                    true,
                onChanged: settings == null
                    ? null
                    : (value) => unawaited(controller.setNotify(value: value)),
              ),
              ShowMore(l10n.updatesNotifyMore, about: l10n.updatesNotifyTitle),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.updatesBetaTitle),
                subtitle: Text(l10n.updatesBetaSubtitle),
                value: settings?.getBool(WeftSettings.updateBeta) ?? false,
                onChanged: settings == null
                    ? null
                    : (value) => unawaited(controller.setBeta(value: value)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The buttons for a found update, which depend on where Sennit came from.
class _Actions extends ConsumerWidget {
  const _Actions({
    required this.state,
    required this.source,
    required this.release,
  });

  final UpdateState state;
  final InstallSource source;
  final UpdateRelease release;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final controller = ref.read(updateControllerProvider.notifier);
    final busy = state is UpdateDownloading;

    Widget hint(String text) => Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.sm),
      child: Text(text, style: context.text.bodyMedium),
    );

    final releasePage = TextButton.icon(
      icon: const Icon(Icons.open_in_new_rounded, size: 18),
      label: Text(l10n.updatesReleasePage),
      onPressed: () => unawaited(
        launchUrl(release.page, mode: LaunchMode.externalApplication),
      ),
    );

    final brew = Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.sm),
      child: Row(
        children: [
          Expanded(
            child: SelectableText(
              kBrewUpgrade,
              style: context.text.bodyMedium?.copyWith(fontFamily: 'monospace'),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.copy_rounded, size: 18),
            tooltip: l10n.updatesCopyCommand,
            onPressed: () => unawaited(
              Clipboard.setData(const ClipboardData(text: kBrewUpgrade)),
            ),
          ),
        ],
      ),
    );

    final List<Widget> children;
    switch (source) {
      case InstallSource.homebrew:
        children = [hint(l10n.updatesHomebrewHint), brew];
      case InstallSource.flatpak:
        children = [hint(l10n.updatesFlatpakHint)];
      case InstallSource.snap:
        children = [hint(l10n.updatesSnapHint)];
      case InstallSource.linuxPackage:
        children = [hint(l10n.updatesPackageHint)];
      case InstallSource.linuxTarball when state is UpdateReady:
        final file = (state as UpdateReady).file!;
        children = [
          hint(
            l10n.updatesTarballHint(
              file.path,
              File(Platform.resolvedExecutable).parent.path,
            ),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.folder_open_rounded, size: 18),
            label: Text(l10n.updatesShowInFolder),
            onPressed: () =>
                unawaited(Process.run('xdg-open', [file.parent.path])),
          ),
        ];
      case InstallSource.macDownload
          when state is UpdateReady &&
              !ref.read(desktopUpdateInstallerProvider).ready:
        final app = (state as UpdateReady).file!;
        children = [
          hint(l10n.updatesMacMoveHint),
          FilledButton.icon(
            icon: const Icon(Icons.folder_open_rounded, size: 18),
            label: Text(l10n.updatesShowInFolder),
            onPressed: () =>
                unawaited(Process.run('/usr/bin/open', ['-R', app.path])),
          ),
        ];
      case _ when source.downloads:
        final ready = state is UpdateReady;
        children = [
          FilledButton.icon(
            icon: Icon(
              ready ? Icons.install_mobile_rounded : Icons.download_rounded,
              size: 18,
            ),
            label: Text(
              !ready
                  ? l10n.updatesDownloadInstall
                  : source == InstallSource.githubApk
                  ? l10n.updatesInstall
                  : l10n.updatesInstallRestart,
            ),
            onPressed: busy
                ? null
                : () => unawaited(
                    ready ? controller.install() : controller.download(),
                  ),
          ),
          // A sandboxed Mac cannot see whether Homebrew installed it.
          if (source == InstallSource.macDownload && !ready) ...[
            const SizedBox(height: WeftSpace.md),
            hint(l10n.updatesHomebrewMaybe),
            brew,
          ],
        ];
      default:
        children = const [];
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ...children,
        Align(alignment: AlignmentDirectional.centerStart, child: releasePage),
      ],
    );
  }
}

/// What went wrong, in words.
String updateErrorText(AppL10n l10n, UpdateError error) => switch (error) {
  UpdateError.network => l10n.updatesErrorNetwork,
  UpdateError.checksum => l10n.updatesErrorChecksum,
  UpdateError.noAsset => l10n.updatesErrorNoAsset,
  UpdateError.permission => l10n.updatesErrorPermission,
  UpdateError.notWritable => l10n.updatesErrorNotWritable,
  UpdateError.install => l10n.updatesErrorInstall,
};
