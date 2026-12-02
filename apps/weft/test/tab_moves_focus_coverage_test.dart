import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Every text field in the app carries `TabMovesFocusFormatter`.
///
/// Without it, Tab in the iPhone build on a Mac types a tab into the field
/// instead of moving to the next one, and nothing else in the suite would
/// notice a new field that forgot it.
void main() {
  test('every text field moves focus on Tab', () {
    final constructor = RegExp(
      r'\b(TextField|TextFormField|CupertinoTextField)\(',
    );
    final missing = <String>[];
    final roots = [
      Directory('lib'),
      ...Directory('../../packages').listSync().whereType<Directory>().map(
        (package) => Directory('${package.path}/lib'),
      ),
    ];
    for (final root in roots.where((root) => root.existsSync())) {
      final files = root
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'));
      for (final file in files) {
        final source = file.readAsStringSync();
        for (final match in constructor.allMatches(source)) {
          final lineStart = source.lastIndexOf('\n', match.start) + 1;
          if (source
              .substring(lineStart, match.start)
              .trimLeft()
              .startsWith('//')) {
            continue;
          }
          final call = _call(source, match.end);
          if (!call.contains('TabMovesFocusFormatter')) {
            final line =
                '\n'.allMatches(source.substring(0, match.start)).length + 1;
            missing.add('${file.path}:$line');
          }
        }
      }
    }
    expect(missing, isEmpty, reason: 'add TabMovesFocusFormatter to these');
  });
}

/// The argument list that opens just before [start], up to its closing paren.
String _call(String source, int start) {
  var depth = 1;
  var i = start;
  while (depth > 0 && i < source.length) {
    final char = source[i++];
    if (char == '(') depth++;
    if (char == ')') depth--;
  }
  return source.substring(start, i);
}
