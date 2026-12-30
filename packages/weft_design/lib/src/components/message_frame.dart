import 'package:flutter/material.dart';

import '../designs/design_tokens.dart';
import '../theme.dart';
import '../tokens.dart';

/// What a message's content sits in: a bubble, or nothing but its place.
///
/// The one widget that turns [WeftMessageStyle] into pixels, so the bubble's
/// content — text, media, polls, replies, the time — is written once and
/// never asks how it is framed.
class WeftMessageFrame extends StatelessWidget {
  const WeftMessageFrame({
    super.key,
    required this.own,
    required this.child,
    this.bare = false,
    this.joinsAbove = false,
    this.joinsBelow = false,
    this.networkEdge,
    this.outline,
    this.minHeight = 0,
    this.maxWidth = 520,
  });

  final bool own;

  /// No fill, whatever the design: a few large emoji on the page.
  final bool bare;

  /// Whether the message above, and the one below, is from the same sender
  /// and close enough to read as one run.
  final bool joinsAbove;
  final bool joinsBelow;

  /// The network's colour in a merged conversation, drawn on the leading edge
  /// where the design marks the network on the bubble.
  final Color? networkEdge;

  final double minHeight;
  final double maxWidth;

  /// A line all around, for the one message that is marked.
  final Color? outline;
  final Widget child;

  /// Whether a message from someone else has no fill of its own, so its ink
  /// has to be chosen for the page.
  static bool isPlain(BuildContext context, {required bool own}) =>
      !own && context.design.message.incoming == WeftIncomingFrame.plain;

  @override
  Widget build(BuildContext context) {
    final style = context.design.message;
    final palette = context.palette;
    final plain = isPlain(context, own: own);
    final edge = networkEdge;
    final marked = edge != null && style.networkMark == WeftNetworkMark.bubble;
    return Container(
      constraints: BoxConstraints(maxWidth: maxWidth, minHeight: minHeight),
      padding: plain
          ? EdgeInsets.zero
          : bare
          ? EdgeInsets.symmetric(
              horizontal: WeftSpace.xs,
              vertical: style.padding.top,
            )
          : style.padding,
      decoration: BoxDecoration(
        color: bare || plain
            ? Colors.transparent
            : own
            ? palette.ownBubble
            : palette.peerBubble,
        borderRadius: style.cornersFor(
          own: own,
          joinsAbove: joinsAbove,
          joinsBelow: joinsBelow,
        ),
        border: outline != null
            ? Border.all(color: outline!, width: 2)
            : marked
            ? BorderDirectional(start: BorderSide(color: edge, width: 3))
            : null,
      ),
      child: child,
    );
  }
}
