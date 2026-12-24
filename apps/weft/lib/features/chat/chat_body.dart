import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import 'chat_bar.dart';
import 'composer_shell.dart';

/// How much of the thread's top and bottom lies under what floats over it,
/// for the list inside to keep its ends clear of. Zero where nothing does.
class ChatInsets extends InheritedWidget {
  const ChatInsets({super.key, required this.insets, required super.child});

  final EdgeInsets insets;

  static EdgeInsets of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatInsets>()?.insets ??
      EdgeInsets.zero;

  @override
  bool updateShouldNotify(ChatInsets old) => insets != old.insets;
}

/// A conversation under its bar: the banners, the messages, and what is over
/// the composer with the composer itself.
///
/// The three stand one below the other, or the messages run on under the
/// other two where the design floats those. Either way it is the same tree,
/// so a change of design keeps the scroll position and a recording.
///
/// For a [Scaffold] with `extendBodyBehindAppBar`: whether the messages start
/// under the bar or behind it is decided here.
class ChatBody extends StatelessWidget {
  const ChatBody({
    super.key,
    this.above = const [],
    required this.thread,
    this.below = const [],
  });

  final List<Widget> above;
  final Widget thread;
  final List<Widget> below;

  @override
  Widget build(BuildContext context) {
    final bar = MediaQuery.paddingOf(context).top;
    final barFloats = ChatBarShell.floats(context);
    final composerFloats = ComposerShell.floats(context);
    final page = context.colors.surfaceContainerLowest;
    // Under high contrast nothing shows through at all.
    final solid = MediaQuery.highContrastOf(context);
    final clear = page.withValues(alpha: solid ? 1 : 0);
    Widget fade(List<Color> colors) => DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
        ),
      ),
    );
    return MediaQuery.removePadding(
      context: context,
      // The bar has it.
      removeTop: true,
      child: CustomMultiChildLayout(
        delegate: _ChatBodyLayout(
          bar: bar,
          barFloats: barFloats,
          composerFloats: composerFloats,
        ),
        children: [
          LayoutId(
            id: _Part.thread,
            // A layer of its own: scrolling it paints neither the bar nor
            // the composer.
            child: RepaintBoundary(
              child: LayoutBuilder(
                builder: (context, constraints) => ChatInsets(
                  insets: constraints is _ThreadConstraints
                      ? constraints.insets
                      : EdgeInsets.zero,
                  child: thread,
                ),
              ),
            ),
          ),
          LayoutId(
            id: _Part.topVeil,
            // The page as far down as anything stands over the messages, so
            // that none is read between two pills, and only then the fade.
            child: IgnorePointer(
              child: LayoutBuilder(
                builder: (context, constraints) => constraints.maxHeight == 0
                    ? const SizedBox.shrink()
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: ColoredBox(color: page)),
                          SizedBox(
                            height: _ChatBodyLayout._veilEnd,
                            child: fade([page, clear]),
                          ),
                        ],
                      ),
              ),
            ),
          ),
          LayoutId(
            id: _Part.bottomVeil,
            child: composerFloats
                ? IgnorePointer(child: fade([clear, page]))
                : const SizedBox.shrink(),
          ),
          LayoutId(
            id: _Part.above,
            child: Column(mainAxisSize: MainAxisSize.min, children: above),
          ),
          LayoutId(
            id: _Part.below,
            // Solid under everything down here, so what stands on the page
            // is read against the page and not against a message.
            child: ColoredBox(
              color: composerFloats ? page : page.withValues(alpha: 0),
              child: Column(mainAxisSize: MainAxisSize.min, children: below),
            ),
          ),
        ],
      ),
    );
  }
}

enum _Part { thread, topVeil, bottomVeil, above, below }

/// The thread's box and how much of it is covered, in one pass: the insets
/// are only known once the parts over it are laid out.
class _ThreadConstraints extends BoxConstraints {
  const _ThreadConstraints({
    required double width,
    required double height,
    required this.insets,
  }) : super.tightFor(width: width, height: height);

  final EdgeInsets insets;

  @override
  bool operator ==(Object other) =>
      super == other && other is _ThreadConstraints && insets == other.insets;

  @override
  int get hashCode => Object.hash(super.hashCode, insets);
}

class _ChatBodyLayout extends MultiChildLayoutDelegate {
  _ChatBodyLayout({
    required this.bar,
    required this.barFloats,
    required this.composerFloats,
  });

  /// The bar's height with the system's inset over it.
  final double bar;
  final bool barFloats;
  final bool composerFloats;

  /// How far the messages fade out under the bar and over the composer. Not
  /// past the list's own end padding, or the newest one would never be clear.
  static const double _fade = WeftSpace.md;

  /// What the bar, a notice and the chips all leave free under themselves,
  /// where the fade can begin.
  static const double _gap = WeftSpace.xs;

  /// The height of the fade at the top.
  static const double _veilEnd = _gap + _fade;

  @override
  void performLayout(Size size) {
    final wide = BoxConstraints(
      minWidth: size.width,
      maxWidth: size.width,
      maxHeight: math.max(0, size.height - bar),
    );
    final below = layoutChild(_Part.below, wide).height;
    final above = layoutChild(_Part.above, wide).height;
    final covered = bar + above;
    final foot = size.height - below;
    final start = barFloats ? 0.0 : covered;
    final end = composerFloats ? size.height : foot;
    layoutChild(
      _Part.thread,
      _ThreadConstraints(
        width: size.width,
        height: math.max(0, end - start),
        insets: EdgeInsets.only(
          top: barFloats ? covered : 0,
          bottom: composerFloats ? below : 0,
        ),
      ),
    );
    layoutChild(
      _Part.topVeil,
      BoxConstraints.tightFor(
        width: size.width,
        // Under a bar with a ground of its own, only where a notice stands
        // between it and the messages.
        height: barFloats
            ? covered + _fade
            : above > 0
            ? _veilEnd
            : 0,
      ),
    );
    layoutChild(
      _Part.bottomVeil,
      BoxConstraints.tightFor(
        width: size.width,
        height: composerFloats ? _fade : 0,
      ),
    );
    positionChild(_Part.thread, Offset(0, start));
    positionChild(_Part.topVeil, Offset(0, barFloats ? 0 : covered - _gap));
    positionChild(_Part.above, Offset(0, bar));
    positionChild(_Part.below, Offset(0, foot));
    positionChild(
      _Part.bottomVeil,
      Offset(0, composerFloats ? foot - _fade : foot),
    );
  }

  @override
  bool shouldRelayout(_ChatBodyLayout old) =>
      bar != old.bar ||
      barFloats != old.barFloats ||
      composerFloats != old.composerFloats;
}
