import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A design is a set of values, so no screen asks which one is on: it reads
/// `context.design`. One `if (design == bold)` in a widget and every later
/// design has to visit that widget too.
void main() {
  /// The files that may name a design, from the repository's root.
  const allowed = {
    // The appearance: stored, and handed to the theme.
    'apps/weft/lib/app/settings.dart',
    // Which arrangement of the inbox each design uses.
    'apps/weft/lib/features/inbox/layouts/layouts.dart',
    // The picker.
    'apps/weft/lib/features/settings/appearance_sheet.dart',
    'apps/weft/lib/features/settings/design_picker.dart',
    // The same choice at the first start: what a new user begins with, the
    // names, the page and the chat list drawn in each.
    'apps/weft/lib/features/settings/look_screen.dart',
    'apps/weft/lib/app/first_start.dart',
    'apps/weft/lib/app/design_words.dart',
    'apps/weft/lib/features/auth/first_start_screen.dart',
    'apps/weft/lib/features/inbox/inbox_preview.dart',
    // The chats to try before an account, in the design it will begin with.
    'apps/weft/lib/features/inbox/sample_chats.dart',
    // The picture of a design, and the theme that asks it for its colours.
    'packages/weft_design/lib/src/components/design_preview.dart',
    'packages/weft_design/lib/src/theme.dart',
  };

  test('only the designs, the setting and the picker name a design', () {
    final root = Directory.current.path.endsWith('apps/weft')
        ? Directory.current.parent.parent
        : Directory.current;
    final name = RegExp(r'\bWeftDesign\b');
    final offenders = <String>[];
    for (final lib in ['apps/weft/lib', 'packages/weft_design/lib']) {
      final files = Directory('${root.path}/$lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'));
      for (final file in files) {
        final path = file.path
            .substring(root.path.length + 1)
            .replaceAll(r'\', '/');
        if (path.startsWith('packages/weft_design/lib/src/designs/')) continue;
        if (allowed.contains(path)) continue;
        if (name.hasMatch(file.readAsStringSync())) offenders.add(path);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'read context.design instead, see docs/decisions/adr-008',
    );
  });
}
