import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/remote_chat_repository.dart';
import 'package:weft/services/remote/remote_chat_host.dart';
import 'package:weft/services/web/phone_watch.dart';
import 'package:weft_remote/weft_remote.dart';

/// A page's line that can go dead: nothing comes or goes, and nobody says so.
class _Line implements RemoteLink {
  _Line(this._link);
  final RemoteLink _link;
  bool isDead = false;
  int sent = 0;

  @override
  Stream<Map<String, Object?>> get incoming =>
      _link.incoming.where((_) => !isDead);

  @override
  void send(Map<String, Object?> frame) {
    sent++;
    if (!isDead) _link.send(frame);
  }

  @override
  Future<void> close() => _link.close();
}

void main() {
  late StreamController<void> wakes;
  late RemoteChatHost phone;
  late _Line line;
  late RemoteChatRepository page;
  late bool isOver;

  /// A page that is connected.
  Future<void> connect(WidgetTester tester) async {
    wakes = StreamController<void>.broadcast();
    final (:a, :b) = linkedPair();
    phone = RemoteChatHost(DemoChatRepository(uploadTick: Duration.zero), a);
    line = _Line(b);
    page = RemoteChatRepository(line);
    isOver = false;
    unawaited(page.done.then((_) => isOver = true));
    var isIn = false;
    unawaited(page.connect().then((_) => isIn = true));
    await tester.pump(const Duration(seconds: 1));
    expect(isIn, isTrue);
    watchPhone(page, wakes.stream);
  }

  Future<void> leave(WidgetTester tester) async {
    phone.dispose();
    unawaited(page.dispose());
    unawaited(wakes.close());
    await tester.pump(const Duration(minutes: 1));
  }

  testWidgets('a phone that answers stays connected', (tester) async {
    await connect(tester);
    for (var i = 0; i < 5; i++) {
      wakes.add(null);
      await tester.pump(const Duration(minutes: 1));
    }
    expect(isOver, isFalse);
    await leave(tester);
  });

  testWidgets('a line that died while the page slept is given up', (
    tester,
  ) async {
    await connect(tester);
    line.isDead = true;
    // Nothing is asked while nothing happens.
    final before = line.sent;
    await tester.pump(const Duration(hours: 1));
    expect(line.sent, before);
    expect(isOver, isFalse);

    // Several signs of waking at once are one question.
    wakes
      ..add(null)
      ..add(null);
    await tester.pump(const Duration(seconds: 9));
    expect(line.sent, before + 1);
    expect(isOver, isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(isOver, isTrue);
    await leave(tester);
  });

  testWidgets('an answer has longer behind something large', (tester) async {
    await connect(tester);
    line.isDead = true;
    page.fetchMedia('mxc://example.org/large').ignore();
    wakes.add(null);
    await tester.pump(const Duration(seconds: 29));
    expect(isOver, isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(isOver, isTrue);
    await leave(tester);
  });
}
