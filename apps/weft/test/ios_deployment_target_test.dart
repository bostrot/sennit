import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Which iOS the app is built for, read from the Xcode project: CI has no
/// iPhone build on a pull request.
///
/// A pod may pass its own `IPHONEOS_DEPLOYMENT_TARGET` to the app through
/// `Pods-Runner.*.xcconfig`; whisper_ggml passes 15.6. That outranks the
/// project's value, and the app then fails to import any pod built for the
/// project's iOS. Only a value on the target itself outranks the pod's.
void main() {
  final project = File(
    'ios/Runner.xcodeproj/project.pbxproj',
  ).readAsStringSync();
  final setting = RegExp(r'\bIPHONEOS_DEPLOYMENT_TARGET = ([^;]+);');

  /// The build configurations of [list], by name.
  Map<String, String> configurations(String list) {
    final body = RegExp(
      '\n\t\t$list /\\*[^\n]* = \\{\n(.*?)\n\t\t\\};',
      dotAll: true,
    ).firstMatch(project)!.group(1)!;
    final ids = RegExp(r'\t([0-9A-F]{24}) /\* \w+ \*/,').allMatches(body);
    return {
      for (final id in ids.map((m) => m.group(1)!))
        RegExp(
          '$id /\\* (\\w+) \\*/ = ',
        ).firstMatch(project)!.group(1)!: RegExp(
          '\n\t\t$id /\\*[^\n]* = \\{\n(.*?)\n\t\t\\};',
          dotAll: true,
        ).firstMatch(project)!.group(1)!,
    };
  }

  final wanted = {
    for (final MapEntry(:key, :value) in configurations(
      RegExp(
        r'isa = PBXProject;.*?buildConfigurationList = (\w+)',
        dotAll: true,
      ).firstMatch(project)!.group(1)!,
    ).entries)
      key: setting.firstMatch(value)?.group(1),
  };

  test('the project and the Podfile name one iOS', () {
    expect(wanted.keys, unorderedEquals(['Debug', 'Release', 'Profile']));
    final podfile = File('ios/Podfile').readAsStringSync();
    final platform = RegExp(
      r"^platform :ios, '([^']+)'",
      multiLine: true,
    ).firstMatch(podfile)!.group(1);
    expect(wanted.values.toSet(), {platform});
  });

  test('no pod can change the iOS a target is built for', () {
    final targets = RegExp(
      r'isa = PBXNativeTarget;\n\t\t\tbuildConfigurationList = (\w+).*?'
      r'\n\t\t\tname = (\w+);',
      dotAll: true,
    ).allMatches(project).toList();
    expect(targets.map((m) => m.group(2)), contains('Runner'));

    final wrong = [
      for (final target in targets)
        for (final MapEntry(:key, :value) in configurations(
          target.group(1)!,
        ).entries)
          if (!value.contains('SDKROOT = watchos;') &&
              setting.firstMatch(value)?.group(1) != wanted[key])
            '${target.group(2)} $key',
    ];
    expect(
      wrong,
      isEmpty,
      reason: 'set IPHONEOS_DEPLOYMENT_TARGET on these targets themselves',
    );
  });
}
