import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Every menu goes through the shared one, so it has the design's look, icons,
/// groups and sizes without its screen thinking of them.
void main() {
  test('no screen builds a menu of its own', () {
    final root = Directory.current.path.endsWith('apps/weft')
        ? Directory.current
        : Directory('${Directory.current.path}/apps/weft');
    final own = RegExp(
      r'\b(showMenu|PopupMenuButton|PopupMenuItem|DropdownButtonFormField)\b',
    );
    final offenders = [
      for (final file
          in Directory('${root.path}/lib')
              .listSync(recursive: true)
              .whereType<File>()
              .where((file) => file.path.endsWith('.dart')))
        if (file.readAsLinesSync().any(
          (line) => !line.trimLeft().startsWith('//') && own.hasMatch(line),
        ))
          file.path.substring(root.path.length + 1),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          'use showWeftMenu, WeftMenuButton or WeftDropdownField '
          'from weft_design',
    );
  });
}
