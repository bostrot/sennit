import 'package:flutter/material.dart';

import '../theme.dart';
import '../tokens.dart';

/// Someone on the other side is writing.
///
/// In the thread rather than only in the header, which is where the app used to
/// put it: a line of small print above a conversation is not where anyone is
/// looking while they wait for a reply, and it is the one piece of state whose
/// whole value is being noticed. A bubble in the place the reply itself will
/// appear is what every messenger does, and it is the same shape the reply will
/// take, so nothing jumps when the words arrive.
class WeftTypingBubble extends StatefulWidget {
  const WeftTypingBubble({super.key, required this.semanticsLabel, this.who});

  /// What a screen reader says, once, when the bubble appears.
  final String semanticsLabel;

  /// The name in front of the dots; null where it can only be one person.
  final String? who;

  @override
  State<WeftTypingBubble> createState() => _WeftTypingBubbleState();
}

class _WeftTypingBubbleState extends State<WeftTypingBubble>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Not merely drawn static under reduced motion — not *running*. A
    // repeating controller schedules a frame forever, which costs a phone
    // battery and costs a widget test its `pumpAndSettle`.
    final still = MediaQuery.disableAnimationsOf(context);
    if (still && _controller.isAnimating) {
      _controller.stop();
    } else if (!still && !_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final who = widget.who;

    // One live node: a screen reader is told someone is writing, and told once
    // — the dots themselves are decoration and would otherwise announce three
    // times a second.
    return Semantics(
      liveRegion: true,
      label: widget.semanticsLabel,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.only(top: WeftSpace.sm),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: WeftSpace.md,
                vertical: WeftSpace.sm + 2,
              ),
              decoration: BoxDecoration(
                color: palette.peerBubble,
                borderRadius: WeftRadius.allLg,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (who != null) ...[
                    Text(
                      who,
                      style: context.text.labelSmall?.copyWith(
                        color: palette.mutedOnBubble(false),
                      ),
                    ),
                    const SizedBox(width: WeftSpace.sm),
                  ],
                  for (var i = 0; i < 3; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    _TypingDot(controller: _controller, index: i),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One dot of the three, lifting and fading a third of a cycle after the last.
class _TypingDot extends StatelessWidget {
  const _TypingDot({required this.controller, required this.index});

  final AnimationController controller;
  final int index;

  @override
  Widget build(BuildContext context) {
    final colour = context.palette.mutedOnBubble(false, alpha: 0.75);
    // Reduced motion means no motion: three dots pulsing forever is exactly
    // the kind of small perpetual movement the setting exists to stop.
    if (MediaQuery.disableAnimationsOf(context)) {
      return _dot(colour, 1);
    }
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final phase = (controller.value + index / 3) % 1;
        // A short rise and a long rest, so the row reads as a wave rather than
        // as three lights blinking.
        final lift = phase < 0.5 ? Curves.easeInOut.transform(phase * 2) : 0.0;
        return Transform.translate(
          offset: Offset(0, -2 * lift),
          child: _dot(colour, 0.45 + 0.55 * lift),
        );
      },
    );
  }

  Widget _dot(Color colour, double opacity) => Container(
    width: 6,
    height: 6,
    decoration: BoxDecoration(
      color: colour.withValues(alpha: colour.a * opacity),
      shape: BoxShape.circle,
    ),
  );
}
