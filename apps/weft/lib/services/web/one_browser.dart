import 'dart:async';
import 'dart:math';

import 'package:weft_remote/weft_remote.dart';

import '../remote/remote_protocol.dart';

/// Asks a page one of the calls in [BrowserNotes.handlers].
typedef AskPage =
    Future<Object?> Function(String method, Map<String, Object?> params);

/// Tells the tabs of one browser from the same browser key in two places.
///
/// A browser keeps its key in its storage, which all its tabs share. So the
/// phone hands one page a random note to leave there and asks the others
/// whether they find it. The tabs of one browser do, whatever network they
/// came over and however often they reload; a page elsewhere does not.
///
/// Only an answer counts. A page that is asleep, gone, or from an earlier
/// version says nothing, and nothing is concluded from that. A page has to
/// answer [enough] times, over about half a minute, without the note.
class OneBrowserCheck {
  OneBrowserCheck({
    required this.onApart,
    this.gap = const Duration(seconds: 10),
    this.settle = const Duration(seconds: 1),
    this.patience = const Duration(seconds: 5),
    Random? random,
  }) : _random = random ?? Random.secure();

  /// The key of a browser that is connected from two places. Once for each
  /// connection that turns out to be elsewhere.
  final void Function(String browserKey) onApart;

  /// Between two rounds, between the note and the question, and for a page to
  /// answer.
  final Duration gap;
  final Duration settle;
  final Duration patience;
  final Random _random;

  static const int enough = 3;

  /// Rounds at [gap] before the phone asks less often.
  static const int _eager = 6;
  static const int _patientFactor = 30;

  final Map<String, _Pages> _browsers = {};

  /// A page connected with [browserKey]. [id] is what [remove] takes.
  void add(String browserKey, Object id, AskPage ask) {
    final pages = _browsers.putIfAbsent(browserKey, _Pages.new);
    pages.all.add(_Page(id, ask));
    pages.rounds = 0;
    _next(browserKey, pages);
  }

  void remove(String browserKey, Object id) {
    final pages = _browsers[browserKey];
    if (pages == null) return;
    pages.all.removeWhere((page) => identical(page.id, id));
    if (pages.all.isEmpty) {
      pages.timer?.cancel();
      _browsers.remove(browserKey);
    }
  }

  void _next(String browserKey, _Pages pages) {
    if (pages.isAsking) return;
    pages.timer?.cancel();
    if (!pages.isOpen) return;
    pages.timer = Timer(
      pages.rounds < _eager ? gap : gap * _patientFactor,
      () => unawaited(_round(browserKey, pages)),
    );
  }

  Future<void> _round(String browserKey, _Pages pages) async {
    pages
      ..rounds += 1
      ..isAsking = true;
    try {
      final note = [
        for (var i = 0; i < 4; i++)
          _random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'),
      ].join();
      final writer = await _leave(pages, note);
      if (writer == null) return;
      await Future<void>.delayed(settle);
      await Future.wait([
        for (final page in [...pages.all])
          if (page.standing == _Standing.open)
            _look(browserKey, pages, page, note),
      ]);
    } finally {
      pages.isAsking = false;
      if (identical(_browsers[browserKey], pages)) _next(browserKey, pages);
    }
  }

  /// Has one page leave [note], best one that is known to be with the others.
  Future<_Page?> _leave(_Pages pages, String note) async {
    for (final standing in [_Standing.together, _Standing.open]) {
      for (final page in [...pages.all]) {
        if (page.standing != standing) continue;
        final left = await _ask(page, RemoteMethods.noteLeave, {'note': note});
        if (left != true || !pages.all.contains(page)) continue;
        if (standing == _Standing.open) {
          // Those that were together do not answer; start from this one.
          for (final other in pages.all) {
            if (other.standing == _Standing.together) {
              other.standing = _Standing.open;
            }
          }
          page.standing = _Standing.together;
        }
        return page;
      }
    }
    return null;
  }

  Future<void> _look(
    String browserKey,
    _Pages pages,
    _Page page,
    String note,
  ) async {
    final found = await _ask(page, RemoteMethods.noteFind, {'note': note});
    if (found is! bool || !pages.all.contains(page)) return;
    if (found) {
      page
        ..standing = _Standing.together
        ..without = 0;
    } else if (++page.without >= enough) {
      page.standing = _Standing.apart;
      onApart(browserKey);
    }
  }

  /// The page's answer, or null when it gives none.
  Future<Object?> _ask(
    _Page page,
    String method,
    Map<String, Object?> params,
  ) async {
    try {
      return await page.ask(method, params).timeout(patience);
    } on RemoteException catch (e) {
      // A page from before this question: it will never answer.
      if (e.code == RemoteException.unknownMethod) {
        page.standing = _Standing.silent;
      }
      return null;
    } on Object {
      return null;
    }
  }
}

enum _Standing {
  /// Not known yet.
  open,

  /// In the browser that leaves the notes.
  together,

  /// Somewhere else.
  apart,

  /// Cannot be asked.
  silent,
}

class _Page {
  _Page(this.id, this.ask);
  final Object id;
  final AskPage ask;
  _Standing standing = _Standing.open;

  /// How often it answered without the note.
  int without = 0;
}

class _Pages {
  final List<_Page> all = [];
  Timer? timer;
  int rounds = 0;
  bool isAsking = false;

  /// Whether there is anything to find out.
  bool get isOpen =>
      all.any((page) => page.standing == _Standing.open) &&
      all
              .where(
                (page) =>
                    page.standing == _Standing.open ||
                    page.standing == _Standing.together,
              )
              .length >
          1;
}

/// The page's side: leaves the phone's notes where every tab of this browser
/// finds them, and looks for them.
///
/// Twice over: in the storage that holds the key, and by telling the open
/// tabs. When that storage no longer holds this page's key — cleared, or
/// closed to the page — it says it does not know.
class BrowserNotes {
  BrowserNotes({
    required this.hasKey,
    required this.write,
    required this.read,
    required this.tell,
  });

  final bool Function() hasKey;
  final void Function(String note) write;
  final String? Function() read;
  final void Function(String note) tell;

  final List<String> _heard = [];

  /// Another tab told of [note].
  void heard(String note) {
    _heard.add(note);
    if (_heard.length > 8) _heard.removeAt(0);
  }

  Map<String, RpcHandler> get handlers => {
    RemoteMethods.noteLeave: (p) async => _orUnknown(() {
      final note = p['note']! as String;
      tell(note);
      write(note);
      return hasKey() && read() == note;
    }),
    RemoteMethods.noteFind: (p) async => _orUnknown(() {
      final note = p['note'];
      if (_heard.contains(note)) return true;
      return hasKey() ? read() == note : null;
    }),
  };

  static bool? _orUnknown(bool? Function() look) {
    try {
      return look();
    } on Object {
      return null;
    }
  }
}
