import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// `weft_ai`'s port is bound in one place: `services/ai/ai_binding.dart`.
/// An AI feature that builds its own transport skips the on-device model and
/// the connect timeout, and cannot be handed a fake in a test.
void main() {
  test('only the AI binding builds an LlmClient transport', () {
    final pattern = RegExp(r'\b(HttpLlmClient|OnDeviceLlmClient)\(');
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll(r'\', '/');
      if (path.endsWith('services/ai/ai_binding.dart') ||
          path.endsWith('services/ai/on_device/on_device_client.dart')) {
        continue;
      }
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trimLeft();
        if (line.startsWith('//')) continue;
        if (pattern.hasMatch(line)) offenders.add('$path:${i + 1}');
      }
    }
    expect(offenders, isEmpty, reason: 'use openLlmClient() instead');
  });
}
