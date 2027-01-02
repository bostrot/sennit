/// Keeps the Android process running while a notification's button works.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// One hold on the process, from [start] until [stop]. Several at once, from
/// different engines too, share one service, which goes with the last.
class KeepAlive {
  static const _channel = MethodChannel('com.bostrot.weft/keep_alive');
  static int _made = 0;

  final String _token =
      '${DateTime.now().microsecondsSinceEpoch}-'
      '${identityHashCode(_channel)}-${_made++}';

  /// Whether Android keeps the process running from now on. It does for about
  /// three minutes; a refusal is false, never a crash.
  ///
  /// [channelId] is a notification channel that exists. The notification with
  /// [title] is only shown when it takes longer than ten seconds.
  Future<bool> start({required String channelId, required String title}) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      final held = await _channel
          .invokeMethod<bool>('start', {
            'token': _token,
            'channelId': channelId,
            'title': title,
          })
          .timeout(const Duration(seconds: 5), onTimeout: () => false);
      return held ?? false;
    } on PlatformException catch (error) {
      debugPrint('weft: not kept running: ${error.code}');
    } on MissingPluginException {
      debugPrint('weft: not kept running: no plugin');
    }
    return false;
  }

  /// Also after [start] gave false: it may have been too slow an answer.
  Future<void> stop() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('stop', {'token': _token});
    } on PlatformException catch (error) {
      debugPrint('weft: the service did not stop: ${error.code}');
    } on MissingPluginException {
      // Nothing was started.
    }
  }
}
