import 'package:flutter/services.dart';

import 'update_service.dart';

/// The Android end of the updater: `UpdateChannel.kt`.
///
/// The background check is Android's own WorkManager job, written in Kotlin,
/// so it runs every 12 hours with no Flutter engine at all; this only turns it
/// on and off and shares the one record of what was announced.
class AndroidUpdates {
  const AndroidUpdates();

  static const MethodChannel _channel = MethodChannel(
    'com.bostrot.weft/update',
  );

  /// The package that installed Sennit, or null when it was installed by
  /// hand (or by adb).
  Future<String?> installer() async {
    try {
      return await _channel.invokeMethod<String>('installer');
    } on Object {
      return null;
    }
  }

  /// The device's ABIs, most preferred first.
  Future<List<String>> abis() async {
    try {
      return (await _channel.invokeListMethod<String>('abis')) ?? const [];
    } on Object {
      return const [];
    }
  }

  /// Turns the background check on or off.
  Future<void> schedule({required bool enabled, required bool beta}) async {
    try {
      await _channel.invokeMethod<void>('schedule', {
        'enabled': enabled,
        'beta': beta,
      });
    } on MissingPluginException {
      // A build without the channel: the foreground check still runs.
    }
  }

  /// Posts "Sennit [version] is available" unless it was already posted for
  /// [version], by this or by the background job.
  Future<void> notify(String version, String notes) async {
    try {
      await _channel.invokeMethod<void>('notify', {
        'version': version,
        'notes': notes,
      });
    } on MissingPluginException {
      // Nothing to post with.
    }
  }

  /// Checks the APK is Sennit, newer and signed with this install's key, and
  /// opens the system installer for it.
  Future<void> install(String path) async {
    final String? outcome;
    try {
      outcome = await _channel.invokeMethod<String>('installApk', {
        'path': path,
      });
    } on PlatformException catch (error) {
      throw UpdateException(UpdateError.install, error.message ?? error.code);
    }
    switch (outcome) {
      case 'started':
        return;
      case 'needs_permission':
        throw const UpdateException(UpdateError.permission);
      case 'rejected':
        throw const UpdateException(UpdateError.checksum, 'signature');
      default:
        throw UpdateException(UpdateError.install, outcome ?? '');
    }
  }
}
