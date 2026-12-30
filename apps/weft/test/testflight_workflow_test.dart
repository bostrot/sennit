import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Guards on `.github/workflows/deploy_testflight.yml`, the TestFlight upload.
///
/// The same reasoning as `play_deploy_workflow_test.dart`: it is wired by
/// string in a file nothing else opens, and the ways it breaks are quiet.
File _repoFile(String relative) {
  for (final prefix in const ['', '../../']) {
    final file = File('$prefix$relative');
    if (file.existsSync()) return file;
  }
  throw StateError(
    '$relative not found — run from apps/weft or from the workspace root',
  );
}

void main() {
  late String workflow;
  late String play;

  setUpAll(() {
    workflow = _repoFile(
      '.github/workflows/deploy_testflight.yml',
    ).readAsStringSync();
    play = _repoFile(
      '.github/workflows/deploy_internal.yml',
    ).readAsStringSync();
  });

  test('both stores number a commit the same way', () {
    const scheme = r'$(../../tooling/scripts/build_number.sh)';
    expect(
      workflow,
      contains('--build-number="\${{ inputs.test_build || \'$scheme\' }}"'),
    );
    expect(play, contains('--build-number="$scheme"'));
    // A shallow clone counts one commit, every time.
    expect(workflow, contains('fetch-depth: 0'));
  });

  test('only main uploads, but for an internal test build on TestFlight', () {
    for (final (file, more) in [
      (workflow, ' && !inputs.test_build'),
      (play, ''),
    ]) {
      expect(file, contains('- name: Only main uploads'));
      expect(
        file,
        contains(
          "if: \${{ github.ref != 'refs/heads/main' && !inputs.dry_run$more }}",
        ),
      );
    }
  });

  test('a missing secret fails the run instead of skipping the upload', () {
    for (final secret in const [
      'APP_STORE_CONNECT_KEY_ID',
      'APP_STORE_CONNECT_ISSUER_ID',
      'APP_STORE_CONNECT_KEY_P8_BASE64',
      'APPLE_TEAM_ID',
      'IOS_DISTRIBUTION_P12_BASE64',
      'IOS_DISTRIBUTION_P12_PASSWORD',
    ]) {
      expect(workflow, contains('secrets.$secret'), reason: secret);
    }
    expect(workflow, contains('exit 1'));
  });

  test('the build stays internal unless asked, or promotion is on', () {
    // promote_to_stores.yml can only submit a build that is not
    // internal-only, so turning it on makes every upload eligible.
    expect(
      workflow,
      contains(
        '<key>testFlightInternalTestingOnly</key>'
        "<\${{ (!inputs.test_build && (inputs.app_store || "
        "vars.STORE_PROMOTION_ENABLED == 'true')) && 'false' || 'true' }}/>",
      ),
    );
    expect(workflow, contains('default: false'));
    // A dry run exports to the runner; anything else is an upload.
    expect(
      workflow,
      contains(
        '<key>destination</key>'
        "<string>\${{ inputs.dry_run && 'export' || 'upload' }}</string>",
      ),
    );
  });

  test('it runs on a hosted Mac', () {
    expect(workflow, contains('    runs-on: xcode-27\n'));
    expect(workflow, isNot(contains('TESTFLIGHT_RUNS_ON')));
  });

  test('it archives with Xcode 27, or not at all', () {
    // App Store Connect refuses an upload built with an SDK older than the
    // current one, and does so only after the whole archive: build 342 was
    // the proof for iOS 26, and 1753 drew ITMS-90725 for iOS 27.
    final select = workflow.indexOf('      - name: Select Xcode 27.2');
    expect(select, isNot(-1));
    expect(select, lessThan(workflow.indexOf('      - name: Archive')));
    expect(workflow, contains('xcode=/Applications/Xcode_27.2.app'));
    expect(workflow, contains('sudo xcode-select -s'));
    expect(workflow, contains(r'if [ "${sdk%%.*}" -lt 27 ]; then'));
  });

  test('an upload that went through is not failed by a missing IPA', () {
    // With `destination: upload` Xcode 26+ writes no export directory; an
    // unconditional `ls` of it failed 1.0.13 after the upload and skipped
    // the notes. Only a dry run leaves something there to list.
    expect(
      workflow,
      isNot(contains('\n          ls -l "\$RUNNER_TEMP/export"\n')),
    );
    expect(
      workflow,
      contains(
        'if [ -d "\$RUNNER_TEMP/export" ]; then ls -l "\$RUNNER_TEMP/export"; fi',
      ),
    );
  });

  test('a cached Pods directory is never restored into the archive', () {
    // Restoring apps/weft/ios/Pods broke 1.0.15's archive; only the
    // download caches are kept between runs.
    final cache = workflow.substring(
      workflow.indexOf('      - name: Restore the CocoaPods and Cargo caches'),
      workflow.indexOf('      - name: Write the release notes'),
    );
    expect(cache, isNot(contains('\n            apps/weft/ios/Pods\n')));
    expect(cache, contains('~/Library/Caches/CocoaPods'));
    expect(cache, contains('key: ios-downloads-'));
  });

  test('the key does not outlive the job', () {
    final cleanup = workflow.substring(
      workflow.indexOf('      - name: Remove the key from the runner'),
    );
    expect(cleanup, contains('if: always()'));
    expect(cleanup, contains(r'rm -rf "$RUNNER_TEMP/asc"'));
  });

  test('it signs with the stored certificate and makes none', () {
    // Automatic signing made a certificate on every hosted runner and had to
    // revoke it again, and Apple mails the owner about each revocation.
    expect(workflow, isNot(contains('-allowProvisioningUpdates')));
    expect(workflow, isNot(contains('CODE_SIGN_STYLE=Automatic')));
    expect(workflow, isNot(contains('revoke_keychain_certificates')));
    expect(
      workflow,
      contains('<key>signingStyle</key><string>manual</string>'),
    );
    expect(
      workflow,
      contains(r'$(python3 tooling/store/ios_signing.py export-profiles)'),
    );
    final install = workflow.indexOf(
      '      - name: Install the profiles and sign manually',
    );
    expect(install, isNot(-1));
    expect(install, lessThan(workflow.indexOf('      - name: Archive')));
    expect(workflow, contains('ios_signing.py configure-project'));
  });

  test('it warns a month before the certificate runs out', () {
    expect(workflow, contains(r'elif [ "$left" -lt 30 ]; then'));
    expect(
      workflow,
      contains('::warning::The distribution certificate expires'),
    );
  });

  test('it builds with the Flutter the other workflows build with', () {
    String pin(String text) =>
        RegExp(r"FLUTTER_VERSION: '([^']+)'").firstMatch(text)!.group(1)!;
    expect(pin(workflow), pin(play));
  });
}
