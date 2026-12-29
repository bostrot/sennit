import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/remote_chat_repository.dart';
import 'package:weft/services/web/page_move.dart';

/// When a page may leave its line to the phone for the one at the phone's new
/// address.
void main() {
  late _Line current;
  late _Line next;
  late bool isInUse;
  late int letGone;
  void Function() onLetGo = () {};

  setUp(() {
    current = _Line();
    next = _Line();
    isInUse = false;
    letGone = 0;
    onLetGo = () {};
  });

  Future<bool> ask() => mayLeave(
    current,
    next,
    isInUse: () => isInUse,
    letGo: () async {
      letGone++;
      onLetGo();
    },
    gap: const Duration(milliseconds: 5),
  );

  Future<void> aWhile() =>
      Future<void>.delayed(const Duration(milliseconds: 40));

  test('at once when nothing is going on', () async {
    expect(await ask(), isTrue);
    expect(letGone, 1);
  });

  test('waits for typing and for what is on its way', () async {
    isInUse = true;
    bool? answer;
    final asking = ask().then((may) => answer = may);
    await aWhile();
    expect(answer, isNull);
    current.isWaiting = true;
    isInUse = false;
    await aWhile();
    expect(answer, isNull);
    expect(letGone, 0);
    current.isWaiting = false;
    expect(await asking, isTrue);
  });

  test('stays when the new line dropped while somebody typed', () async {
    isInUse = true;
    final asking = ask();
    await aWhile();
    next.isOver = true;
    await aWhile();
    isInUse = false;
    expect(await asking, isFalse);
    expect(letGone, 0);
  });

  test('stays when the new line is dead without a word', () async {
    next.answers = false;
    expect(await ask(), isFalse);
    expect(letGone, 0);
  });

  test('stays when the new line drops in the last moment', () async {
    onLetGo = () => next.isOver = true;
    expect(await ask(), isFalse);
  });

  test('looks again at what was sent or typed in the last moment', () async {
    onLetGo = () {
      if (letGone == 1) current.isWaiting = true;
      if (letGone == 2) isInUse = true;
    };
    bool? answer;
    final asking = ask().then((may) => answer = may);
    await aWhile();
    expect(answer, isNull);
    current.isWaiting = false;
    await aWhile();
    expect(answer, isNull);
    isInUse = false;
    expect(await asking, isTrue);
    expect(letGone, 3);
  });

  test('over when its own line is over', () async {
    isInUse = true;
    final asking = ask();
    current.isOver = true;
    expect(await asking, isFalse);
  });
}

class _Line extends Fake implements RemoteChatRepository {
  @override
  bool isOver = false;
  @override
  bool isWaiting = false;
  bool answers = true;

  @override
  Future<bool> isPhoneThere() async => answers && !isOver;
}
