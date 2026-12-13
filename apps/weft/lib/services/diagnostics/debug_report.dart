/// The text "Send debug log" shares: a short header that says which build on
/// which device, the platform's own record of how the app last ended, and the
/// log files.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../app/build_info.dart';
import '../backup/backup_service.dart' show kSennitVersion;
import '../billing/entitlements.dart' show SennitEdition;
import 'debug_log.dart';
import 'sysctl_native.dart' if (dart.library.js_interop) 'sysctl_web.dart';

const _channel = MethodChannel('com.bostrot.weft/diagnostics');

/// What the platform knows about this device and this build.
@immutable
class DeviceFacts {
  const DeviceFacts({
    this.model = '',
    this.os = '',
    this.build = '',
    this.exits = const [],
  });

  /// "Google Pixel 8", "iPhone16,1", "Mac14,2".
  final String model;

  /// "Android 15 (API 35)", "iOS 18.2".
  final String os;

  /// The build number: Android's versionCode, iOS's CFBundleVersion.
  final String build;

  /// How the app's last processes ended, newest first, one line or a short
  /// block each: Android's `ApplicationExitInfo` (crashes, ANRs, native
  /// crashes, the system killing it).
  final List<String> exits;
}

/// Asks the platform for [DeviceFacts]; whatever it cannot say stays empty.
Future<DeviceFacts> readDeviceFacts() async {
  if (kIsWeb) return const DeviceFacts();
  var model = '';
  var os = '';
  var build = '';
  var exits = const <String>[];
  try {
    if (Platform.isAndroid || Platform.isIOS) {
      final facts = await _channel.invokeMapMethod<String, Object?>('facts');
      model = '${facts?['model'] ?? ''}';
      os = '${facts?['os'] ?? ''}';
      build = '${facts?['build'] ?? ''}';
      exits = [
        for (final exit in (facts?['exits'] as List<Object?>?) ?? const [])
          '$exit',
      ];
    } else if (Platform.isMacOS) {
      model = sysctlString('hw.model') ?? '';
    } else if (Platform.isLinux) {
      final file = File('/sys/devices/virtual/dmi/id/product_name');
      if (file.existsSync()) model = file.readAsStringSync().trim();
    }
  } on Object catch (error) {
    debugPrint('weft: device facts: ${error.runtimeType}');
  }
  if (os.isEmpty) {
    os = '${Platform.operatingSystem} ${Platform.operatingSystemVersion}';
  }
  return DeviceFacts(model: model, os: os, build: build, exits: exits);
}

/// The header that opens the shared file. No labels are translated: it is
/// read by us, not by the person sending it.
@visibleForTesting
String debugReportHeader({
  required DeviceFacts facts,
  required String locale,
  required SennitEdition edition,
  required DateTime now,
  BuildInfo build = BuildInfo.current,
}) {
  final version = facts.build.isEmpty
      ? kSennitVersion
      : '$kSennitVersion (${facts.build})';
  return [
    'Sennit debug log',
    'Created: ${now.toUtc().toIso8601String()}',
    'App version: $version',
    if (build.summary != null) 'Build: ${build.summary}',
    'Edition: ${edition.name}',
    'OS: ${facts.os}',
    if (facts.model.isNotEmpty) 'Device: ${facts.model}',
    'Locale: $locale',
  ].join('\n');
}

/// The whole text: header, recent exits, then the logs. Every part but the
/// header has been through the scrubber.
Future<String> buildDebugReport({
  required String locale,
  required SennitEdition edition,
}) async {
  final facts = await readDeviceFacts();
  final logs = await readDebugLogs();
  final out = StringBuffer()
    ..writeln(
      debugReportHeader(
        facts: facts,
        locale: locale,
        edition: edition,
        now: DateTime.now(),
      ),
    )
    ..writeln();
  if (facts.exits.isNotEmpty) {
    out.writeln('===== recent exits (newest first) =====');
    for (final exit in facts.exits) {
      out.writeln(scrubLogLines(exit.trimRight()));
    }
    out.writeln();
  }
  out.write(logs.isEmpty ? '(no log yet)\n' : logs);
  return out.toString();
}
