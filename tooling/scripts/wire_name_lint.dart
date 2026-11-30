/// Fails when the bridges' vendor prefix appears outside its one home.
///
/// Run from the workspace root:
///
/// ```
/// dart run tooling/scripts/wire_name_lint.dart
/// ```
///
/// The mautrix bridgev2 wire identifiers carry a vendor prefix that cannot be
/// renamed. It is spelled once, in
/// `packages/weft_domain/lib/src/bridge_wire_types.dart`; everything else —
/// code, tests, fixtures, docs — reads the constants there or says "the
/// bridge". This script reads the prefix from that file rather than naming it,
/// then searches every tracked text file for it, ignoring case, and exits
/// non-zero on any hit.
library;

import 'dart:convert';
import 'dart:io';

const _home = 'packages/weft_domain/lib/src/bridge_wire_types.dart';

void main() {
  final source = File(_home).readAsStringSync();
  final vendor = RegExp(
    r"const String _vendor = '([^']+)';",
  ).firstMatch(source)?.group(1);
  if (vendor == null) {
    stderr.writeln('$_home: no `_vendor` constant found');
    exit(2);
  }
  final pattern = RegExp(RegExp.escape(vendor), caseSensitive: false);

  final files = Process.runSync('git', [
    'ls-files',
    '-z',
  ]).stdout.toString().split('\x00').where((f) => f.isNotEmpty && f != _home);

  var hits = 0;
  for (final path in files) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final String text;
    try {
      text = utf8.decode(file.readAsBytesSync());
    } on FormatException {
      continue; // Binary: images, fonts, archives.
    }
    if (!pattern.hasMatch(text)) continue;
    final lines = const LineSplitter().convert(text);
    for (var i = 0; i < lines.length; i++) {
      if (pattern.hasMatch(lines[i])) {
        stdout.writeln('$path:${i + 1}: use the constants in $_home');
        hits++;
      }
    }
  }
  if (hits > 0) {
    stderr.writeln('$hits line(s) name the bridge vendor outside $_home.');
    exit(1);
  }
  stdout.writeln('Bridge vendor prefix only in $_home.');
}
