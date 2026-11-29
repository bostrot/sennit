import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:weft_store/weft_store.dart';

import '../services/backup/backup_service.dart' show kSennitVersion;
import '../services/update/android_updates.dart';
import '../services/update/app_update.dart';
import '../services/update/update_service.dart';
import 'localisation.dart';
import 'session_providers.dart' show kDemoMode;
import 'stores.dart';

/// Where this copy came from. Overridden by tests.
final installSourceProvider = FutureProvider<InstallSource>((ref) async {
  if (kDemoMode) return InstallSource.web;
  final android = defaultTargetPlatform == TargetPlatform.android && !kIsWeb;
  return detectInstallSource(
    platform: defaultTargetPlatform,
    isWeb: kIsWeb,
    store: const String.fromEnvironment('SENNIT_STORE'),
    androidInstaller: android
        ? await ref.read(androidUpdatesProvider).installer()
        : null,
    executable: kIsWeb ? '' : Platform.resolvedExecutable,
    environment: kIsWeb ? const {} : Platform.environment,
    exists: (path) =>
        FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound,
  );
});

final androidUpdatesProvider = Provider<AndroidUpdates>(
  (ref) => const AndroidUpdates(),
);
final updateCheckerProvider = Provider<UpdateChecker>((ref) => UpdateChecker());
final updateDownloaderProvider = Provider<UpdateDownloader>(
  (ref) => UpdateDownloader(),
);
final desktopUpdateInstallerProvider = Provider<DesktopUpdateInstaller>(
  (ref) => DesktopUpdateInstaller(),
);

/// Posts the desktop "Sennit x is available" notification. Android's is
/// posted natively, by the same code the background job uses.
final updateNotificationProvider =
    Provider<Future<void> Function(String title, String body)>(
      (ref) => (title, body) async {
        const thread = DarwinNotificationDetails(threadIdentifier: 'updates');
        await FlutterLocalNotificationsPlugin().show(
          id: kUpdateNotificationId,
          title: title,
          body: body,
          notificationDetails: const NotificationDetails(
            macOS: thread,
            linux: LinuxNotificationDetails(),
            windows: WindowsNotificationDetails(),
          ),
          payload: kUpdatesLink,
        );
      },
    );

/// The notification id of the update notice, far from the message ids.
const int kUpdateNotificationId = 0x5e1717;

/// Opens the update screen, from a notification or a link.
const String kUpdatesLink = 'weft://updates';

/// Where an update stands.
@immutable
sealed class UpdateState {
  const UpdateState();
}

/// Nothing to offer: not checked yet, or [upToDate].
class UpdateIdle extends UpdateState {
  const UpdateIdle({this.upToDate = false});
  final bool upToDate;
}

class UpdateChecking extends UpdateState {
  const UpdateChecking();
}

class UpdateAvailable extends UpdateState {
  const UpdateAvailable(this.release);
  final UpdateRelease release;
}

class UpdateDownloading extends UpdateState {
  const UpdateDownloading(this.release, this.received, this.total);
  final UpdateRelease release;
  final int received;
  final int total;

  /// Null while the size is unknown.
  double? get fraction => total > 0 ? received / total : null;
}

/// Downloaded and verified, waiting for the tap that installs it. [file] is
/// the download, or the unpacked app a sandboxed Mac shows in Finder.
class UpdateReady extends UpdateState {
  const UpdateReady(this.release, {this.file, this.error});
  final UpdateRelease release;
  final File? file;

  /// Why the last install tap did not go through, when it can be retried.
  final UpdateError? error;
}

class UpdateFailed extends UpdateState {
  const UpdateFailed(this.error, {this.release});
  final UpdateError error;
  final UpdateRelease? release;
}

/// The App Store has a newer version than this one.
class UpdateInAppStore extends UpdateState {
  const UpdateInAppStore(this.version, this.page);
  final AppVersion version;
  final Uri page;
}

/// Checks the release page for copies no store updates, announces a new
/// version once, and downloads, verifies and installs it on the user's tap.
///
/// Checks at start (at most hourly, for an app restarted often) and every
/// 12 hours while running; on Android a WorkManager job also checks while
/// Sennit is closed. Never installs on its own: each step past the
/// notification is a tap, and Android's installer asks once more itself.
class UpdateController extends Notifier<UpdateState> {
  Timer? _timer;
  InstallSource? _source;

  static const Duration _interval = Duration(hours: 12);

  @override
  UpdateState build() {
    ref.onDispose(() => _timer?.cancel());
    return const UpdateIdle();
  }

  /// The running version, as release tags write it.
  @visibleForTesting
  static AppVersion current = AppVersion.tryParse(kSennitVersion)!;

  /// Starts the checks. Called once at launch.
  Future<void> start() async {
    final source = await ref.read(installSourceProvider.future);
    _source = source;
    if (source == InstallSource.appStore) {
      unawaited(_lookUpAppStore());
      return;
    }
    if (source.storeManaged) return;
    final settings = (await ref.read(storesBootstrapProvider.future)).settings;
    await _schedule(settings);
    await _checkIfDue(const Duration(hours: 1));
    _timer ??= Timer.periodic(
      const Duration(hours: 1),
      (_) => unawaited(_checkIfDue(_interval)),
    );
  }

  Future<void> _checkIfDue(Duration interval) async {
    final settings = storesOrNull(ref)?.settings;
    if (settings == null) return;
    if (!checkDue(
      settings.getInt(WeftSettings.updateLastCheckMs),
      DateTime.now(),
      interval,
    )) {
      return;
    }
    await check();
  }

  /// Reads the release page. [manual] is the "Check now" button, which
  /// shows its progress and its failure; a background check keeps quiet.
  Future<void> check({bool manual = false}) async {
    final before = state;
    if (before is UpdateDownloading || before is UpdateChecking) return;
    if (!manual && before is UpdateReady) return;
    final settings = storesOrNull(ref)?.settings;
    if (manual) state = const UpdateChecking();
    try {
      final releases = await ref.read(updateCheckerProvider).releases();
      settings?.setInt(
        WeftSettings.updateLastCheckMs,
        DateTime.now().millisecondsSinceEpoch,
      );
      final beta = settings?.getBool(WeftSettings.updateBeta) ?? false;
      final release = pickUpdate(
        releases,
        current: current,
        channel: beta ? UpdateChannel.beta : UpdateChannel.stable,
      );
      if (release == null) {
        state = const UpdateIdle(upToDate: true);
        return;
      }
      state = UpdateAvailable(release);
      if (settings != null) await _announce(release, settings);
    } on Object catch (error) {
      debugPrint('weft: update check failed: $error');
      state = manual ? const UpdateFailed(UpdateError.network) : before;
    }
  }

  Future<void> _announce(UpdateRelease release, SettingsStore settings) async {
    if (!settings.getBool(WeftSettings.updateNotify, fallback: true)) return;
    final version = release.version.toString();
    final notes = release.notes.take(5).join(' · ');
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        await ref.read(androidUpdatesProvider).notify(version, notes);
        return;
      }
      if (settings.getString(WeftSettings.updateNotifiedVersion) == version) {
        return;
      }
      final l10n = weftPlatformL10n();
      await ref.read(updateNotificationProvider)(
        l10n.updateAvailableTitle(version),
        notes.isEmpty ? l10n.updateAvailableBody : notes,
      );
      settings.setString(WeftSettings.updateNotifiedVersion, version);
    } on Object catch (error) {
      // Before sign-in the desktop plugin is not set up yet; the banner in
      // Settings still says it.
      debugPrint('weft: update notification failed: $error');
    }
  }

  Future<void> _lookUpAppStore() async {
    try {
      final store = await ref.read(updateCheckerProvider).appStoreVersion();
      if (store != null && store.version > current) {
        state = UpdateInAppStore(store.version, store.page);
      }
    } on Object catch (error) {
      debugPrint('weft: App Store lookup failed: $error');
    }
  }

  UpdateRelease? get _release => switch (state) {
    UpdateAvailable(:final release) => release,
    UpdateFailed(:final release) => release,
    UpdateReady(:final release) => release,
    _ => null,
  };

  /// Downloads and verifies the new version, then prepares it: Android's
  /// installer opens at once, a desktop waits for [install].
  Future<void> download() async {
    final release = _release;
    final source = _source;
    if (release == null || source == null || state is UpdateDownloading) {
      return;
    }
    final asset = assetFor(
      release,
      source,
      arch: releaseArch(),
      androidAbis: source == InstallSource.githubApk
          ? await ref.read(androidUpdatesProvider).abis()
          : const [],
    );
    if (asset == null) {
      state = UpdateFailed(UpdateError.noAsset, release: release);
      return;
    }
    state = UpdateDownloading(release, 0, asset.size);
    try {
      final dir = Directory(
        p.join(
          (await getTemporaryDirectory()).path,
          'sennit-update',
          '${release.version}',
        ),
      );
      var shown = -1;
      final file = await ref
          .read(updateDownloaderProvider)
          .download(
            asset,
            dir,
            onProgress: (received, total) {
              final percent = total > 0 ? received * 100 ~/ total : 0;
              if (percent == shown) return;
              shown = percent;
              state = UpdateDownloading(release, received, total);
            },
          );
      final installer = ref.read(desktopUpdateInstallerProvider);
      var kept = file;
      switch (source) {
        case InstallSource.macDownload:
          await installer.prepareMac(file);
          if (!installer.ready) kept = File(installer.stagedApp!);
        case InstallSource.windowsZip:
          await installer.prepareWindows(file);
        case InstallSource.appImage:
          await installer.prepareAppImage(
            file,
            Platform.environment['APPIMAGE']!,
          );
        case InstallSource.linuxTarball:
          final downloads =
              await getDownloadsDirectory() ?? await getTemporaryDirectory();
          kept = await file.copy(p.join(downloads.path, asset.name));
        default:
          break;
      }
      state = UpdateReady(release, file: kept);
      if (source == InstallSource.githubApk) await install();
    } on UpdateException catch (error) {
      debugPrint('weft: update failed: $error');
      state = UpdateFailed(error.error, release: release);
    } on Object catch (error) {
      debugPrint('weft: update failed: $error');
      state = UpdateFailed(UpdateError.install, release: release);
    }
  }

  /// Installs what [download] prepared: the system installer on Android, a
  /// restart into the new copy on a desktop.
  Future<void> install() async {
    final ready = state;
    if (ready is! UpdateReady) return;
    try {
      if (_source == InstallSource.githubApk) {
        await ref.read(androidUpdatesProvider).install(ready.file!.path);
      } else {
        await ref.read(desktopUpdateInstallerProvider).restart();
      }
    } on UpdateException catch (error) {
      // Granting the permission comes back to the same download.
      state = error.error == UpdateError.permission
          ? UpdateReady(ready.release, file: ready.file, error: error.error)
          : UpdateFailed(error.error, release: ready.release);
    }
  }

  /// "Notify about updates".
  Future<void> setNotify({required bool value}) async {
    final settings = storesOrNull(ref)?.settings;
    if (settings == null) return;
    settings.setBool(WeftSettings.updateNotify, value: value);
    ref.read(settingsRevisionProvider.notifier).bump();
    await _schedule(settings);
  }

  /// "Include pre-releases"; checks again, since the answer changed.
  Future<void> setBeta({required bool value}) async {
    final settings = storesOrNull(ref)?.settings;
    if (settings == null) return;
    settings.setBool(WeftSettings.updateBeta, value: value);
    ref.read(settingsRevisionProvider.notifier).bump();
    await _schedule(settings);
    if (state is! UpdateDownloading) state = const UpdateIdle();
    await check(manual: true);
  }

  Future<void> _schedule(SettingsStore settings) async {
    if (_source != InstallSource.githubApk) return;
    await ref
        .read(androidUpdatesProvider)
        .schedule(
          enabled: settings.getBool(WeftSettings.updateNotify, fallback: true),
          beta: settings.getBool(WeftSettings.updateBeta),
        );
  }
}

final updateControllerProvider =
    NotifierProvider<UpdateController, UpdateState>(UpdateController.new);
