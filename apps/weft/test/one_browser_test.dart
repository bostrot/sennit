import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/web/one_browser.dart';
import 'package:weft_remote/weft_remote.dart';

/// A browser: the storage and the open tabs that share it.
class _Browser {
  _Browser([this.key = 'key']);
  String? key;
  String? note;
  final List<_Tab> tabs = [];
}

class _Tab {
  _Tab(this.browser, {this.canTell = true}) {
    browser.tabs.add(this);
  }
  final _Browser browser;
  final bool canTell;
  bool isAsleep = false;
  int asked = 0;

  late final BrowserNotes notes = BrowserNotes(
    hasKey: () => browser.key == 'key',
    write: (note) => browser.note = note,
    read: () => browser.note,
    tell: (note) {
      if (!canTell) return;
      for (final tab in browser.tabs) {
        if (tab != this) tab.notes.heard(note);
      }
    },
  );

  Future<Object?> ask(String method, Map<String, Object?> params) {
    asked++;
    if (isAsleep) return Completer<Object?>().future;
    return notes.handlers[method]!(params);
  }
}

void main() {
  late List<String> apart;
  late OneBrowserCheck check;

  setUp(() {
    apart = [];
    check = OneBrowserCheck(
      onApart: apart.add,
      gap: const Duration(milliseconds: 5),
      settle: const Duration(milliseconds: 1),
      patience: const Duration(milliseconds: 20),
    );
  });

  void connect(_Tab tab) => check.add('key', tab, tab.ask);
  void leave(_Tab tab) => check.remove('key', tab);

  /// Long enough for every round there is to run.
  Future<void> wait() =>
      Future<void>.delayed(const Duration(milliseconds: 400));

  test('tabs of one browser are one place', () async {
    final browser = _Browser();
    final tabs = [for (var i = 0; i < 12; i++) _Tab(browser)];
    tabs.forEach(connect);
    await wait();
    expect(apart, isEmpty);
    // Once known, nobody is asked again.
    final asked = [for (final tab in tabs) tab.asked];
    await wait();
    expect([for (final tab in tabs) tab.asked], asked);
  });

  test('either way of finding the note is enough', () async {
    final silent = _Browser();
    connect(_Tab(silent, canTell: false));
    connect(_Tab(silent, canTell: false));
    await wait();
    expect(apart, isEmpty);
  });

  test('a browser that reloads and comes back is one place', () async {
    final browser = _Browser();
    final stays = _Tab(browser);
    connect(stays);
    for (var i = 0; i < 30; i++) {
      final tab = _Tab(browser);
      connect(tab);
      await Future<void>.delayed(const Duration(milliseconds: 7));
      leave(tab);
    }
    expect(apart, isEmpty);
  });

  test('a line left behind says nothing', () async {
    final browser = _Browser();
    final old = [_Tab(browser), _Tab(browser)];
    old.forEach(connect);
    await wait();
    for (final tab in old) {
      tab.isAsleep = true;
    }
    [_Tab(browser), _Tab(browser)].forEach(connect);
    await wait();
    expect(apart, isEmpty);
  });

  test('a page that does not know the question is left alone', () async {
    var asked = 0;
    check.add('key', Object(), (_, _) async {
      asked++;
      throw const RemoteException(RemoteException.unknownMethod);
    });
    connect(_Tab(_Browser()));
    await wait();
    expect(apart, isEmpty);
    expect(asked, 1);
  });

  test('a browser whose storage was cleared does not know', () async {
    final browser = _Browser();
    connect(_Tab(browser));
    connect(_Tab(_Browser(null)));
    await wait();
    expect(apart, isEmpty);
  });

  test('one key in two places is noted, once', () async {
    final here = _Browser();
    final there = _Browser();
    connect(_Tab(here));
    connect(_Tab(here));
    connect(_Tab(there));
    await wait();
    expect(apart, ['key']);
  });

  test('two places are found when only some pages answer', () async {
    final here = _Browser();
    final there = _Browser();
    connect(_Tab(here)..isAsleep = true);
    connect(_Tab(here));
    connect(_Tab(there));
    await wait();
    expect(apart, ['key']);
  });

  test('a short meeting is not enough', () async {
    final there = _Tab(_Browser());
    connect(_Tab(_Browser()));
    connect(there);
    await Future<void>.delayed(const Duration(milliseconds: 8));
    leave(there);
    await wait();
    expect(apart, isEmpty);
  });

  test('different keys are never compared', () async {
    final one = _Tab(_Browser());
    final other = _Tab(_Browser());
    connect(one);
    check.add('another', other, other.ask);
    await wait();
    expect(one.asked + other.asked, 0);
  });
}
