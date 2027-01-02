import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final resources = File('windows/runner/Runner.rc').readAsStringSync();
  String value(String key) =>
      RegExp('VALUE "$key", "([^"]*)"').firstMatch(resources)!.group(1)!;

  test('Windows shows Sennit', () {
    final runner = File('windows/runner/main.cpp').readAsStringSync();
    expect(runner, contains('window.Create(L"Sennit"'));
    expect(value('FileDescription'), 'Sennit');
    expect(value('InternalName'), 'Sennit');
  });

  // path_provider and the secure storage build the data folder from these two:
  // %APPDATA%\com.bostrot\weft. Changing either loses every installed chat.
  // The executable's name is what zip updates and notification links rely on.
  test('the names the data folder and updates depend on stay', () {
    expect(value('CompanyName'), 'com.bostrot');
    expect(value('ProductName'), 'weft');
    expect(value('OriginalFilename'), 'weft.exe');
  });
}
