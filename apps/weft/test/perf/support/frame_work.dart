import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Counts what the framework does per frame: widget builds, render object
/// layouts and paints.
///
/// Counted rather than timed, so the numbers are the same on a laptop and on a
/// shared CI runner. Built from the framework's own debug hooks —
/// [debugOnRebuildDirtyWidget], [debugPrintLayouts] and [debugOnProfilePaint]
/// — which is also why it only works in a debug run, which `flutter test` is.
///
/// Layouts are read off [debugPrintLayouts]' log lines, which stringify every
/// render object laid out: a scroll counted with [layouts] on is slower than
/// one without, so a test that also times something counts in a separate pass.
class FrameWork {
  FrameWork({this.layouts = true});

  /// Whether to count layouts as well.
  final bool layouts;

  /// Builds per widget type, by `runtimeType` name: private widgets like the
  /// chat's `_MessageBubble` have no type a test can name otherwise.
  final Map<String, int> builds = {};

  /// Rebuilds — builds of an element that had been built before — per
  /// widget type. A bubble scrolled into view for the first time builds
  /// once; one that rebuilds while it sits still is doing work for nothing.
  final Map<String, int> rebuilds = {};

  int layoutCount = 0;
  int paintCount = 0;

  int get totalBuilds => builds.values.fold(0, (a, b) => a + b);
  int get totalRebuilds => rebuilds.values.fold(0, (a, b) => a + b);

  int buildsOf(String type) => builds[type] ?? 0;
  int rebuildsOf(String type) => rebuilds[type] ?? 0;

  DebugPrintCallback? _print;

  /// Starts counting, and stops at the end of the test.
  void start() {
    reset();
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      final type = element.widget.runtimeType.toString();
      builds[type] = (builds[type] ?? 0) + 1;
      if (builtOnce) rebuilds[type] = (rebuilds[type] ?? 0) + 1;
    };
    debugOnProfilePaint = (_) => paintCount++;
    if (layouts) {
      _print = debugPrint;
      debugPrintLayouts = true;
      debugPrint = (message, {wrapWidth}) {
        if (message != null && message.startsWith('Laying out')) {
          layoutCount++;
        } else {
          _print!(message, wrapWidth: wrapWidth);
        }
      };
    }
    addTearDown(stop);
  }

  /// Puts the framework's hooks back the way they were; the counts stay.
  void stop() {
    debugOnRebuildDirtyWidget = null;
    debugOnProfilePaint = null;
    if (_print != null) {
      debugPrintLayouts = false;
      debugPrint = _print!;
      _print = null;
    }
  }

  void reset() {
    builds.clear();
    rebuilds.clear();
    layoutCount = 0;
    paintCount = 0;
  }

  /// The counts, for a test's `PERF {…}` line.
  Map<String, Object> summary() => {
    'builds': totalBuilds,
    'rebuilds': totalRebuilds,
    if (layouts) 'layouts': layoutCount,
    'paints': paintCount,
  };
}
