import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Android 8.0 asks for the phone permission before it lets a text out, and
/// `SmsQuestion` holds the texts back meanwhile. That only helps while both
/// ways to send from the app go through it. Leaving one out breaks nothing
/// that compiles, and shows on no other Android version.
void main() {
  late String bridge;

  setUpAll(() {
    bridge = File(
      'android/app/src/main/kotlin/com/bostrot/weft/sms/SmsBridge.kt',
    ).readAsStringSync();
  });

  /// The text between the brace that ends [opening] and the one closing it.
  String block(String source, String opening) {
    final start = source.indexOf(opening);
    expect(start, isNonNegative, reason: 'no "$opening"');
    var open = 1;
    var at = start + opening.length;
    while (open > 0 && at < source.length) {
      open += switch (source[at]) {
        '{' => 1,
        '}' => -1,
        _ => 0,
      };
      at++;
    }
    return source.substring(start + opening.length, at - 1);
  }

  for (final (branch, send) in const [
    ('"sendMessage" -> {', 'SmsSender.send('),
    ('"resendMessage", "deleteFailedMessage" -> {', 'SmsSender.resend('),
  ]) {
    test('$send waits for the answer about the phone permission', () {
      final handler = block(bridge, branch);
      expect(send.allMatches(bridge), hasLength(1), reason: 'the only way');
      expect(block(handler, 'phoneState.before {'), contains(send));
    });
  }
}
