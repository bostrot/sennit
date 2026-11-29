import 'package:crypto/crypto.dart' show Digest;
import 'package:flutter/foundation.dart';

/// The releases every update check reads: the same page `release.yml`
/// publishes to and Homebrew's cask follows.
const String kReleasesApi =
    'https://api.github.com/repos/bostrot/sennit/releases?per_page=20';

/// A version as Sennit's tags write it: `v1.0.27`, `1.0.28-beta.1`,
/// `1.0.27+512`.
///
/// Compared the semver way — numbers first, a pre-release before its
/// release — and then by build number, but only when both sides have one: a
/// tag carries none, and "1.0.27" must not read as older than "1.0.27+512".
@immutable
class AppVersion implements Comparable<AppVersion> {
  const AppVersion(this.numbers, {this.pre = const [], this.build});

  final List<int> numbers;

  /// The dot-separated identifiers after `-`; empty for a release.
  final List<String> pre;
  final int? build;

  bool get isPrerelease => pre.isNotEmpty;

  static final RegExp _shape = RegExp(
    r'^[vV]?(\d+(?:\.\d+)*)(?:-([0-9A-Za-z.-]+))?(?:\+(\d+))?$',
  );

  /// Null for anything that is not a version, such as the
  /// `play-prebuilt-1` drafts the release page also holds.
  static AppVersion? tryParse(String text) {
    final match = _shape.firstMatch(text.trim());
    if (match == null) return null;
    return AppVersion(
      [for (final part in match[1]!.split('.')) int.parse(part)],
      pre: match[2]?.split('.') ?? const [],
      build: match[3] == null ? null : int.parse(match[3]!),
    );
  }

  @override
  int compareTo(AppVersion other) {
    final length = numbers.length > other.numbers.length
        ? numbers.length
        : other.numbers.length;
    for (var i = 0; i < length; i++) {
      final a = i < numbers.length ? numbers[i] : 0;
      final b = i < other.numbers.length ? other.numbers[i] : 0;
      if (a != b) return a.compareTo(b);
    }
    final byPre = _comparePre(pre, other.pre);
    if (byPre != 0) return byPre;
    if (build != null && other.build != null) {
      return build!.compareTo(other.build!);
    }
    return 0;
  }

  static int _comparePre(List<String> a, List<String> b) {
    if (a.isEmpty || b.isEmpty) return b.length.compareTo(a.length).sign;
    for (var i = 0; i < a.length && i < b.length; i++) {
      final x = int.tryParse(a[i]);
      final y = int.tryParse(b[i]);
      final c = switch ((x, y)) {
        (final int x, final int y) => x.compareTo(y),
        (int(), null) => -1,
        (null, int()) => 1,
        _ => a[i].compareTo(b[i]),
      };
      if (c != 0) return c;
    }
    return a.length.compareTo(b.length);
  }

  bool operator >(AppVersion other) => compareTo(other) > 0;

  @override
  bool operator ==(Object other) =>
      other is AppVersion && compareTo(other) == 0 && build == other.build;

  @override
  int get hashCode => Object.hash(Object.hashAll(numbers), build);

  @override
  String toString() =>
      '${numbers.join('.')}'
      '${pre.isEmpty ? '' : '-${pre.join('.')}'}'
      '${build == null ? '' : '+$build'}';
}

/// Which releases count as an update.
enum UpdateChannel {
  /// Releases only.
  stable,

  /// Releases and the ones marked pre-release on GitHub.
  beta,
}

/// One file of a release.
@immutable
class UpdateAsset {
  const UpdateAsset({
    required this.name,
    required this.url,
    required this.size,
    this.sha256,
  });

  final String name;
  final Uri url;
  final int size;

  /// Lower-case hex, from the `digest` GitHub computes for every upload.
  /// Null when the release predates digests: such a file is never installed.
  final String? sha256;
}

/// One GitHub release, as far as an update cares.
@immutable
class UpdateRelease {
  const UpdateRelease({
    required this.version,
    required this.tag,
    required this.prerelease,
    required this.page,
    this.notes = const [],
    this.assets = const [],
  });

  final AppVersion version;
  final String tag;
  final bool prerelease;
  final Uri page;

  /// The release notes' topic lines, in order.
  final List<String> notes;
  final List<UpdateAsset> assets;

  /// Null for a draft, or for a tag that is not a version.
  static UpdateRelease? fromGitHub(Map<String, Object?> json) {
    if (json['draft'] == true) return null;
    final tag = json['tag_name'];
    if (tag is! String) return null;
    final version = AppVersion.tryParse(tag);
    if (version == null) return null;
    final rawAssets = json['assets'];
    return UpdateRelease(
      version: version,
      tag: tag,
      prerelease: json['prerelease'] == true || version.isPrerelease,
      page: Uri.parse(
        json['html_url'] as String? ??
            'https://github.com/bostrot/sennit/releases/tag/$tag',
      ),
      notes: releaseTopics(json['body'] as String? ?? ''),
      assets: [
        if (rawAssets is List)
          for (final asset in rawAssets.whereType<Map<String, Object?>>())
            if (asset['name'] is String &&
                asset['browser_download_url'] is String)
              UpdateAsset(
                name: asset['name']! as String,
                url: Uri.parse(asset['browser_download_url']! as String),
                size: (asset['size'] as num?)?.toInt() ?? 0,
                sha256: parseSha256Digest(asset['digest'] as String?),
              ),
      ],
    );
  }
}

/// Every usable release in a `/releases` response, newest first.
List<UpdateRelease> parseReleases(Object? json) {
  if (json is! List) return const [];
  final releases = [
    for (final entry in json.whereType<Map<String, Object?>>())
      ?UpdateRelease.fromGitHub(entry),
  ];
  releases.sort((a, b) => b.version.compareTo(a.version));
  return releases;
}

/// The newest release on [channel] that is newer than [current], or null
/// when this build is up to date.
UpdateRelease? pickUpdate(
  List<UpdateRelease> releases, {
  required AppVersion current,
  required UpdateChannel channel,
}) {
  for (final release in releases) {
    if (release.prerelease && channel == UpdateChannel.stable) continue;
    return release.version > current ? release : null;
  }
  return null;
}

/// The bullets of a release body, without their markdown: the topic lines
/// `docs/release-notes/<version>.md` is written in.
List<String> releaseTopics(String body) => [
  for (final line in body.split('\n'))
    if (RegExp(r'^\s*[-*]\s+').hasMatch(line))
      line
          .replaceFirst(RegExp(r'^\s*[-*]\s+'), '')
          .replaceAll(RegExp(r'[*_`]'), '')
          .replaceAllMapped(RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!)
          .trim(),
].where((line) => line.isNotEmpty).toList(growable: false);

/// `sha256:<hex>` to the hex, or null for anything else.
String? parseSha256Digest(String? digest) {
  if (digest == null) return null;
  final match = RegExp(r'^sha256:([0-9a-fA-F]{64})$').firstMatch(digest.trim());
  return match?[1]!.toLowerCase();
}

/// Whether [actual] is the file [asset] promised. A missing digest fails.
bool checksumMatches(UpdateAsset asset, Digest actual) =>
    asset.sha256 != null && actual.toString() == asset.sha256;

/// Where this copy of Sennit came from, which decides who updates it.
enum InstallSource {
  /// Google Play; Play updates it.
  playStore,

  /// The App Store or TestFlight; Apple updates it.
  appStore,

  /// Another Android store or updater (F-Droid, Obtainium, Aurora…), which
  /// installed it and keeps it current — and may hold a build signed with a
  /// key of its own, which an APK from GitHub could not replace.
  otherStore,

  /// The APK from the release page, installed by hand.
  githubApk,

  /// `brew install --cask bostrot/tap/sennit`.
  homebrew,

  /// The macOS zip from the release page.
  macDownload,

  /// An MSIX package, whose store or installer updates it.
  msix,

  /// The Windows zip from the release page.
  windowsZip,
  appImage,
  flatpak,
  snap,

  /// A system package (deb, rpm…): the package manager owns the files.
  linuxPackage,

  /// The Linux tarball from the release page.
  linuxTarball,

  /// Sennit Web, which is the phone's version and never updates itself.
  web,
}

extension InstallSourceUpdates on InstallSource {
  /// Whether a store updates this copy, so Sennit offers no updater of its
  /// own and hides its update settings.
  bool get storeManaged => switch (this) {
    InstallSource.playStore ||
    InstallSource.appStore ||
    InstallSource.otherStore ||
    InstallSource.msix ||
    InstallSource.web => true,
    _ => false,
  };

  /// Whether Sennit downloads the new version itself.
  bool get downloads => switch (this) {
    InstallSource.githubApk ||
    InstallSource.macDownload ||
    InstallSource.windowsZip ||
    InstallSource.appImage ||
    InstallSource.linuxTarball => true,
    _ => false,
  };
}

/// Android installers that keep their own apps current.
const Set<String> _androidStores = {
  'org.fdroid.fdroid',
  'org.fdroid.basic',
  'com.looker.droidify',
  'com.machiav3lli.fdroid',
  'dev.imranr.obtainium',
  'dev.imranr.obtainium.fdroid',
  'com.aurora.store',
  'com.amazon.venezia',
  'com.sec.android.app.samsungapps',
  'com.huawei.appmarket',
};

/// Where this copy came from, from what each platform lets an app see of
/// itself.
///
/// [store] is the `SENNIT_STORE` define the Play and App Store pipelines
/// pass. [androidInstaller] is the package that installed the app, as
/// Android reports it. [executable] is `Platform.resolvedExecutable`.
InstallSource detectInstallSource({
  required TargetPlatform platform,
  required bool isWeb,
  String store = '',
  String? androidInstaller,
  String executable = '',
  Map<String, String> environment = const {},
  bool Function(String path)? exists,
}) {
  if (isWeb) return InstallSource.web;
  final there = exists ?? (_) => false;
  switch (platform) {
    case TargetPlatform.android:
      if (store == 'play' || androidInstaller == 'com.android.vending') {
        return InstallSource.playStore;
      }
      if (_androidStores.contains(androidInstaller)) {
        return InstallSource.otherStore;
      }
      return InstallSource.githubApk;
    case TargetPlatform.iOS:
      return InstallSource.appStore;
    case TargetPlatform.macOS:
      if (store == 'appstore' || there(_masReceipt(executable))) {
        return InstallSource.appStore;
      }
      if (executable.contains('/Caskroom/') ||
          there('/opt/homebrew/Caskroom/sennit') ||
          there('/usr/local/Caskroom/sennit')) {
        return InstallSource.homebrew;
      }
      return InstallSource.macDownload;
    case TargetPlatform.windows:
      if (executable.toLowerCase().contains(r'\windowsapps\')) {
        return InstallSource.msix;
      }
      return InstallSource.windowsZip;
    case TargetPlatform.linux:
      if (environment.containsKey('FLATPAK_ID') || there('/.flatpak-info')) {
        return InstallSource.flatpak;
      }
      if (environment.containsKey('SNAP')) return InstallSource.snap;
      if ((environment['APPIMAGE'] ?? '').isNotEmpty) {
        return InstallSource.appImage;
      }
      if (executable.startsWith('/usr/')) return InstallSource.linuxPackage;
      return InstallSource.linuxTarball;
    case TargetPlatform.fuchsia:
      return InstallSource.web;
  }
}

/// `Sennit.app/Contents/_MASReceipt`, which only the Mac App Store writes.
String _masReceipt(String executable) {
  final contents = executable.indexOf('/Contents/MacOS/');
  if (contents < 0) return '/nonexistent';
  return '${executable.substring(0, contents)}/Contents/_MASReceipt/receipt';
}

/// The file of [release] that updates a copy from [source], or null when
/// the release has none for it.
///
/// [arch] is `x64` or `arm64`. [androidAbis] are the device's ABIs, most
/// preferred first; a per-ABI APK wins over the universal one when the
/// release has it.
UpdateAsset? assetFor(
  UpdateRelease release,
  InstallSource source, {
  String arch = 'x64',
  List<String> androidAbis = const [],
}) {
  UpdateAsset? ending(String suffix) {
    for (final asset in release.assets) {
      if (asset.name.toLowerCase().endsWith(suffix.toLowerCase())) return asset;
    }
    return null;
  }

  switch (source) {
    case InstallSource.githubApk:
      for (final abi in androidAbis) {
        final match = ending('-android-$abi.apk');
        if (match != null) return match;
      }
      return ending('-android.apk');
    case InstallSource.macDownload:
      return ending('-macos.zip') ?? ending('-macos.dmg');
    case InstallSource.windowsZip:
      return ending('-windows-$arch.zip');
    case InstallSource.appImage:
      return ending('-linux-$arch.AppImage');
    case InstallSource.linuxTarball:
      return ending('-linux-$arch.tar.gz');
    default:
      return null;
  }
}
