import 'package:flutter_test/flutter_test.dart';
import 'package:weft_store/weft_store.dart';

void main() {
  late SettingsStore settings;
  setUp(() {
    final db = WeftDatabase.openAt(':memory:');
    addTearDown(db.dispose);
    settings = SettingsStore(db);
  });

  test('of two that replace the same value only the first does', () {
    settings.setString('a', 'one');
    expect(settings.replace('a', 'one', 'two'), isTrue);
    expect(settings.replace('a', 'one', 'three'), isFalse);
    expect(settings.getString('a'), 'two');
    expect(settings.replace('a', 'two', null), isTrue);
    expect(settings.replace('a', 'two', null), isFalse);
    expect(settings.getString('a'), isNull);
  });

  test('what is changed together is changed whole or not at all', () {
    settings.setString('a', 'one');
    expect(
      () => settings.together(() {
        settings.replace('a', 'one', null);
        throw StateError('ended');
      }),
      throwsStateError,
    );
    expect(settings.getString('a'), 'one');
  });
}
