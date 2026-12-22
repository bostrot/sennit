import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/chat/copied_formatting.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? clipboard;
  setUp(() {
    resetCopiedFormatting();
    clipboard = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.getData') {
            return clipboard == null ? null : {'text': clipboard};
          }
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
  });

  test('gives the markdown back for exactly what was copied', () {
    rememberCopiedFormatting('meet at six', 'meet at **six**');
    expect(copiedFormattingFor('meet at six'), 'meet at **six**');
    expect(copiedFormattingFor('meet at seven'), isNull);
  });

  test('forgets when the copy had nothing to keep', () {
    rememberCopiedFormatting('meet at six', 'meet at **six**');
    rememberCopiedFormatting('meet at six', null);
    expect(copiedFormattingFor('meet at six'), isNull);
  });

  test('pastes the markdown over the selection', () async {
    rememberCopiedFormatting('six', '**six**');
    clipboard = 'six';
    TextEditingValue? applied;
    final restored = await pasteCopiedFormatting(
      const TextEditingValue(
        text: 'meet at X!',
        selection: TextSelection(baseOffset: 8, extentOffset: 9),
      ),
      (value) => applied = value,
    );
    expect(restored, isTrue);
    expect(applied!.text, 'meet at **six**!');
    expect(applied!.selection, const TextSelection.collapsed(offset: 15));
  });

  test('leaves something copied elsewhere to the ordinary paste', () async {
    rememberCopiedFormatting('six', '**six**');
    clipboard = 'copied in another app';
    var applied = false;
    final restored = await pasteCopiedFormatting(
      TextEditingValue.empty,
      (_) => applied = true,
    );
    expect(restored, isFalse);
    expect(applied, isFalse);
  });
}
