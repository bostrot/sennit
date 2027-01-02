import 'dart:async';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../services/attachments/chat_prefetch.dart' show activeNetworkMetered;
import '../services/background/background_work.dart';
import '../services/models/model_installer.dart';

const _channel = MethodChannel('com.bostrot.weft/long_tasks_run');

/// The `--long-tasks` entrypoint: Android's `LongTaskEngine` starts it when
/// the app was closed or ended with a download still wanted.
///
/// Only what needs neither the app's stores nor its Matrix client, so it can
/// never get in the way of either.
Future<void> runLongTasksInBackground() async {
  DartPluginRegistrant.ensureInitialized();
  final work = BackgroundWork(
    host: AndroidBackgroundWorkHost(),
    inFront: ValueNotifier(false),
  );
  final installer = ModelInstaller(work: work, metered: activeNetworkMetered);
  _channel.setMethodCallHandler((call) async {
    if (call.method == 'suspend') installer.suspend();
  });
  try {
    await installer.resumeWanted();
    // What it had to say last reaches the notification before the engine goes.
    await work.settled;
  } on Object catch (error) {
    debugPrint('weft: background download: ${error.runtimeType}');
  } finally {
    try {
      await _channel.invokeMethod<void>('done');
    } on Object {
      // The engine is on its way out already.
    }
  }
}
