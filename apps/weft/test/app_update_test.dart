import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/app/intents.dart';
import 'package:weft/services/update/app_update.dart';
import 'package:weft/services/update/update_service.dart';

AppVersion v(String text) => AppVersion.tryParse(text)!;

Map<String, Object?> release(
  String tag, {
  bool prerelease = false,
  bool draft = false,
  List<String> assets = const [],
  String body = '',
}) => {
  'tag_name': tag,
  'prerelease': prerelease,
  'draft': draft,
  'html_url': 'https://github.com/bostrot/sennit/releases/tag/$tag',
  'body': body,
  'assets': [
    for (final name in assets)
      {
        'name': name,
        'browser_download_url': 'https://example.org/$name',
        'size': 3,
        'digest': 'sha256:${sha256.convert(utf8.encode(name))}',
      },
  ],
};

void main() {
  group('AppVersion', () {
    test('reads tags with and without v, pre-release and build', () {
      expect(v('v1.0.27').numbers, [1, 0, 27]);
      expect(v('1.0.28-beta.1').pre, ['beta', '1']);
      expect(v('1.0.27+512').build, 512);
      expect(AppVersion.tryParse('play-prebuilt-1'), isNull);
      expect(AppVersion.tryParse(''), isNull);
    });

    test('orders numerically, not as text', () {
      expect(v('1.0.10') > v('1.0.9'), isTrue);
      expect(v('1.1.0') > v('1.0.99'), isTrue);
      expect(v('2.0') > v('1.9.9'), isTrue);
      expect(v('1.0.0').compareTo(v('1.0')), 0);
    });

    test('puts a pre-release before its release', () {
      expect(v('1.0.28') > v('1.0.28-beta.2'), isTrue);
      expect(v('1.0.28-beta.2') > v('1.0.28-beta.1'), isTrue);
      expect(v('1.0.28-beta.10') > v('1.0.28-beta.9'), isTrue);
      expect(v('1.0.28-rc.1') > v('1.0.28-beta.5'), isTrue);
      expect(v('1.0.28-beta.1') > v('1.0.27'), isTrue);
    });

    test('compares builds only when both have one', () {
      expect(v('1.0.27+513') > v('1.0.27+512'), isTrue);
      expect(v('1.0.27').compareTo(v('1.0.27+512')), 0);
      expect(v('1.0.28') > v('1.0.27+999'), isTrue);
    });
  });

  group('channel selection', () {
    final releases = parseReleases([
      release('v1.0.27'),
      release('v1.0.29-beta.1', prerelease: true),
      release('v1.0.28'),
      release('v1.0.30', draft: true),
      release('play-prebuilt-1'),
    ]);

    test('drops drafts and tags that are not versions, newest first', () {
      expect(
        [for (final r in releases) r.tag],
        ['v1.0.29-beta.1', 'v1.0.28', 'v1.0.27'],
      );
    });

    test('stable skips pre-releases', () {
      final pick = pickUpdate(
        releases,
        current: v('1.0.27'),
        channel: UpdateChannel.stable,
      );
      expect(pick?.tag, 'v1.0.28');
    });

    test('beta takes the newest, pre-release or not', () {
      final pick = pickUpdate(
        releases,
        current: v('1.0.27'),
        channel: UpdateChannel.beta,
      );
      expect(pick?.tag, 'v1.0.29-beta.1');
    });

    test('nothing when up to date or ahead', () {
      expect(
        pickUpdate(
          releases,
          current: v('1.0.28'),
          channel: UpdateChannel.stable,
        ),
        isNull,
      );
      expect(
        pickUpdate(releases, current: v('1.0.31'), channel: UpdateChannel.beta),
        isNull,
      );
    });

    test('a pre-release tag counts as one even if GitHub says otherwise', () {
      final only = parseReleases([release('v1.0.29-rc.1')]);
      expect(only.single.prerelease, isTrue);
      expect(
        pickUpdate(only, current: v('1.0.28'), channel: UpdateChannel.stable),
        isNull,
      );
    });
  });

  test('release topics are the bullets without markdown', () {
    expect(
      releaseTopics(
        '## Highlights\n- **Polls**\n* React with `any` emoji\n'
        'Some prose.\n- [Sennit Web](https://x) copy & paste\n',
      ),
      ['Polls', 'React with any emoji', 'Sennit Web copy & paste'],
    );
  });

  group('install source', () {
    InstallSource detect(
      TargetPlatform platform, {
      String store = '',
      String? installer,
      String executable = '',
      Map<String, String> env = const {},
      Set<String> files = const {},
    }) => detectInstallSource(
      platform: platform,
      isWeb: false,
      store: store,
      androidInstaller: installer,
      executable: executable,
      environment: env,
      exists: files.contains,
    );

    test('Android', () {
      expect(
        detect(TargetPlatform.android, store: 'play'),
        InstallSource.playStore,
      );
      expect(
        detect(TargetPlatform.android, installer: 'com.android.vending'),
        InstallSource.playStore,
      );
      expect(
        detect(TargetPlatform.android, installer: 'org.fdroid.fdroid'),
        InstallSource.otherStore,
      );
      expect(
        detect(TargetPlatform.android, installer: 'dev.imranr.obtainium'),
        InstallSource.otherStore,
      );
      expect(detect(TargetPlatform.android), InstallSource.githubApk);
      expect(
        detect(
          TargetPlatform.android,
          installer: 'com.google.android.packageinstaller',
        ),
        InstallSource.githubApk,
      );
    });

    test('Apple', () {
      expect(detect(TargetPlatform.iOS), InstallSource.appStore);
      const exe = '/Applications/Sennit.app/Contents/MacOS/Sennit';
      expect(
        detect(TargetPlatform.macOS, store: 'appstore', executable: exe),
        InstallSource.appStore,
      );
      expect(
        detect(
          TargetPlatform.macOS,
          executable: exe,
          files: {'/Applications/Sennit.app/Contents/_MASReceipt/receipt'},
        ),
        InstallSource.appStore,
      );
      expect(
        detect(
          TargetPlatform.macOS,
          executable: exe,
          files: {'/opt/homebrew/Caskroom/sennit'},
        ),
        InstallSource.homebrew,
      );
      expect(
        detect(TargetPlatform.macOS, executable: exe),
        InstallSource.macDownload,
      );
    });

    test('Windows', () {
      expect(
        detect(
          TargetPlatform.windows,
          executable: r'C:\Program Files\WindowsApps\Sennit_1.0\weft.exe',
        ),
        InstallSource.msix,
      );
      expect(
        detect(TargetPlatform.windows, executable: r'C:\Tools\Sennit\weft.exe'),
        InstallSource.windowsZip,
      );
    });

    test('Linux', () {
      expect(
        detect(TargetPlatform.linux, env: {'FLATPAK_ID': 'com.bostrot.weft'}),
        InstallSource.flatpak,
      );
      expect(
        detect(TargetPlatform.linux, files: {'/.flatpak-info'}),
        InstallSource.flatpak,
      );
      expect(
        detect(TargetPlatform.linux, env: {'SNAP': '/snap/sennit/1'}),
        InstallSource.snap,
      );
      expect(
        detect(
          TargetPlatform.linux,
          env: {'APPIMAGE': '/home/me/Sennit.AppImage'},
        ),
        InstallSource.appImage,
      );
      expect(
        detect(TargetPlatform.linux, executable: '/usr/lib/sennit/weft'),
        InstallSource.linuxPackage,
      );
      expect(
        detect(TargetPlatform.linux, executable: '/home/me/sennit/weft'),
        InstallSource.linuxTarball,
      );
    });

    test('web', () {
      expect(
        detectInstallSource(platform: TargetPlatform.android, isWeb: true),
        InstallSource.web,
      );
    });

    test('stores own the update; only downloads are fetched', () {
      expect(InstallSource.playStore.storeManaged, isTrue);
      expect(InstallSource.otherStore.storeManaged, isTrue);
      expect(InstallSource.msix.storeManaged, isTrue);
      expect(InstallSource.msix.downloads, isFalse);
      expect(InstallSource.githubApk.storeManaged, isFalse);
      expect(InstallSource.homebrew.storeManaged, isFalse);
      expect(InstallSource.homebrew.downloads, isFalse);
      expect(InstallSource.flatpak.downloads, isFalse);
      expect(InstallSource.windowsZip.downloads, isTrue);
    });
  });

  group('asset for', () {
    final r = UpdateRelease.fromGitHub(
      release(
        'v1.0.28',
        assets: [
          'Sennit-1.0.28-android.aab',
          'Sennit-1.0.28-android.apk',
          'Sennit-1.0.28-android-arm64-v8a.apk',
          'Sennit-1.0.28-linux-x64.tar.gz',
          'Sennit-1.0.28-macos.zip',
          'Sennit-1.0.28-windows-x64.zip',
        ],
      ),
    )!;

    test('picks the per-ABI APK, else the universal one, never the AAB', () {
      expect(
        assetFor(
          r,
          InstallSource.githubApk,
          androidAbis: ['arm64-v8a', 'armeabi-v7a'],
        )?.name,
        'Sennit-1.0.28-android-arm64-v8a.apk',
      );
      expect(
        assetFor(r, InstallSource.githubApk, androidAbis: ['x86_64'])?.name,
        'Sennit-1.0.28-android.apk',
      );
    });

    test('desktop files by platform and architecture', () {
      expect(
        assetFor(r, InstallSource.windowsZip)?.name,
        'Sennit-1.0.28-windows-x64.zip',
      );
      expect(assetFor(r, InstallSource.windowsZip, arch: 'arm64'), isNull);
      expect(
        assetFor(r, InstallSource.macDownload)?.name,
        'Sennit-1.0.28-macos.zip',
      );
      expect(
        assetFor(r, InstallSource.linuxTarball)?.name,
        'Sennit-1.0.28-linux-x64.tar.gz',
      );
      expect(assetFor(r, InstallSource.appImage), isNull);
      expect(assetFor(r, InstallSource.homebrew), isNull);
      expect(assetFor(r, InstallSource.playStore), isNull);
    });
  });

  group('checksum', () {
    test('reads GitHub digests', () {
      expect(parseSha256Digest('sha256:${'A' * 64}'), 'a' * 64);
      expect(parseSha256Digest('sha1:abc'), isNull);
      expect(parseSha256Digest(null), isNull);
    });

    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('update_test'));
    tearDown(() => dir.deleteSync(recursive: true));

    UpdateDownloader serving(List<int> bytes) => UpdateDownloader(
      client: MockClient.streaming(
        (request, _) async => http.StreamedResponse(Stream.value(bytes), 200),
      ),
    );

    test('keeps a file whose SHA-256 matches', () async {
      final bytes = utf8.encode('the new sennit');
      final asset = UpdateAsset(
        name: 'Sennit.zip',
        url: Uri.parse('https://example.org/Sennit.zip'),
        size: bytes.length,
        sha256: '${sha256.convert(bytes)}',
      );
      final progress = <int>[];
      final file = await serving(
        bytes,
      ).download(asset, dir, onProgress: (r, _) => progress.add(r));
      expect(file.readAsBytesSync(), bytes);
      expect(progress.last, bytes.length);
    });

    test('deletes a file whose SHA-256 does not match', () async {
      final asset = UpdateAsset(
        name: 'Sennit.zip',
        url: Uri.parse('https://example.org/Sennit.zip'),
        size: 3,
        sha256: '${sha256.convert(utf8.encode('expected'))}',
      );
      await expectLater(
        serving(utf8.encode('tampered')).download(asset, dir),
        throwsA(
          isA<UpdateException>().having(
            (e) => e.error,
            'error',
            UpdateError.checksum,
          ),
        ),
      );
      expect(dir.listSync(), isEmpty);
    });

    test('refuses a file with no digest at all', () async {
      final asset = UpdateAsset(
        name: 'Sennit.zip',
        url: Uri.parse('https://example.org/Sennit.zip'),
        size: 3,
      );
      await expectLater(
        serving([1, 2, 3]).download(asset, dir),
        throwsA(isA<UpdateException>()),
      );
    });
  });

  test('check timing', () {
    final now = DateTime(2026, 11, 29, 12);
    const twelve = Duration(hours: 12);
    expect(checkDue(null, now, twelve), isTrue);
    expect(
      checkDue(
        now.subtract(const Duration(hours: 11)).millisecondsSinceEpoch,
        now,
        twelve,
      ),
      isFalse,
    );
    expect(
      checkDue(now.subtract(twelve).millisecondsSinceEpoch, now, twelve),
      isTrue,
    );
  });

  test('the notification opens the update screen', () {
    expect(WeftLink.parse('weft://updates'), isA<OpenUpdatesLink>());
  });

  // A dry run against the real release page: `SENNIT_LIVE_RELEASES=1 flutter
  // test test/app_update_test.dart`. Off by default; CI has no business
  // depending on GitHub's rate limit.
  test(
    'live release page parses and offers files for every platform',
    () async {
      final releases = await UpdateChecker().releases();
      final stable = pickUpdate(
        releases,
        current: v('0.0.1'),
        channel: UpdateChannel.stable,
      )!;
      debugPrint('newest stable: ${stable.tag}, notes: ${stable.notes}');
      for (final source in [
        InstallSource.githubApk,
        InstallSource.macDownload,
        InstallSource.windowsZip,
        InstallSource.linuxTarball,
      ]) {
        final asset = assetFor(stable, source, androidAbis: ['arm64-v8a']);
        debugPrint('$source → ${asset?.name} sha256=${asset?.sha256}');
        expect(asset?.sha256, isNotNull, reason: '$source');
      }
    },
    skip: Platform.environment['SENNIT_LIVE_RELEASES'] != '1',
  );
}
