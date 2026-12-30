import 'package:flutter/material.dart';

import '../ground.dart';
import '../theme.dart';
import '../tokens.dart';

/// The card in front, on the edges of the ones behind it. A new one takes its
/// place as the old one leaves to the side.
class WeftDeck extends StatelessWidget {
  const WeftDeck({
    super.key,
    required this.behind,
    required this.child,
    this.inset = WeftSpace.lg,
  });

  /// How many more there are. Two at most are drawn.
  final int behind;

  /// The card in front, keyed by what it is about.
  final Widget child;

  /// From the sides of what the deck is in.
  final double inset;

  static const double _peek = 9;

  @override
  Widget build(BuildContext context) {
    final leaves = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        inset,
        WeftSpace.lg + 2 * _peek,
        inset,
        0,
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (var i = behind.clamp(0, 2); i > 0; i--)
            Positioned.fill(
              child: Transform.translate(
                offset: Offset(0, -_peek * i),
                child: Transform.scale(
                  scale: 1 - 0.05 * i,
                  alignment: Alignment.topCenter,
                  child: Opacity(
                    opacity: 1 - 0.25 * i,
                    child: const WeftDeckCard(child: SizedBox.expand()),
                  ),
                ),
              ),
            ),
          AnimatedSwitcher(
            duration: context.motion.slow,
            switchInCurve: context.motion.standard,
            switchOutCurve: context.motion.standard.flipped,
            transitionBuilder: (card, animation) => card.key == child.key
                ? FadeTransition(opacity: animation, child: card)
                : SlideTransition(
                    position: Tween(
                      begin: Offset(1.2 * leaves, 0),
                      end: Offset.zero,
                    ).animate(animation),
                    child: RotationTransition(
                      turns: Tween(
                        begin: 0.025 * leaves,
                        end: 0.0,
                      ).animate(animation),
                      child: card,
                    ),
                  ),
            // The new card has the place and its own height from the start, and
            // is under the one leaving, which can no longer be touched.
            layoutBuilder: (current, leaving) => Stack(
              clipBehavior: Clip.none,
              children: [
                if (current != null)
                  SizedBox(width: double.infinity, child: current),
                for (final card in leaving)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(child: ExcludeSemantics(child: card)),
                  ),
              ],
            ),
            child: child,
          ),
        ],
      ),
    );
  }
}

/// What a card of a [WeftDeck] is drawn on, and what lies under one.
class WeftDeckCard extends StatelessWidget {
  const WeftDeckCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.highContrastOf(context);
    final fill = context.colors.surfaceContainerLowest;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: WeftRadius.allXl,
        boxShadow: highContrast
            ? null
            : WeftShadow.medium(context.colors.shadow),
      ),
      child: Material(
        color: fill,
        shape: RoundedRectangleBorder(
          borderRadius: WeftRadius.allXl,
          side: BorderSide(
            color: highContrast
                ? context.colors.onSurface
                : context.colors.outlineVariant,
            width: highContrast ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: WeftGround(color: fill, child: child),
      ),
    );
  }
}
