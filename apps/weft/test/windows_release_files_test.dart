import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the linker files go before the zip and the package are made', () {
    final workflow = File(
      '../../.github/workflows/release.yml',
    ).readAsStringSync();
    final removed = workflow.indexOf('-Include *.exp, *.lib');
    expect(removed, isNonNegative);
    expect(removed, lessThan(workflow.indexOf('windows-x64.zip')));
    expect(removed, lessThan(workflow.indexOf('msix:create')));
  });
}
