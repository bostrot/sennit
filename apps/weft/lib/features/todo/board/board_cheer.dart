import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../../app/localisation.dart';
import '../../../services/todo/todo_board.dart';
import 'board_look.dart';

/// What there is to be glad about, on top of the page for as long as it is
/// open.
class BoardCheer extends StatelessWidget {
  const BoardCheer({super.key, required this.kind, required this.seen});

  final TodoCheerKind kind;
  final TodoSeen seen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tone = boardTone(context, BoardHue.sun);
    return Semantics(
      container: true,
      liveRegion: true,
      child: BoardGrow(
        curve: Curves.easeOutBack,
        builder: (context, share) => Transform.scale(
          scale: 0.8 + 0.2 * share,
          child: BoardPanel(
            hue: BoardHue.sun,
            builder: (context, _) => Row(
              children: [
                BoardMark(icon: Icons.celebration_rounded, tone: tone),
                const SizedBox(width: WeftSpace.md),
                Expanded(
                  child: Text(switch (kind) {
                    TodoCheerKind.goal => l10n.todoCheerGoal,
                    TodoCheerKind.level => l10n.todoCheerLevel(seen.level),
                    TodoCheerKind.place => l10n.todoCheerPlace(seen.place!),
                  }, style: context.boardLoud(tone.ink)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Paper that falls over the page once. Nothing where the system asks for
/// less motion.
class BoardConfetti extends StatefulWidget {
  const BoardConfetti({super.key});

  @override
  State<BoardConfetti> createState() => _BoardConfettiState();
}

class _BoardConfettiState extends State<BoardConfetti>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fall = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!context.motion.reduced) _fall.forward();
  }

  @override
  void dispose() {
    _fall.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _Paper(_fall, [
            for (final hue in [
              BoardHue.sun,
              BoardHue.leaf,
              BoardHue.coral,
              BoardHue.accent,
              BoardHue.sky,
            ])
              // A loud block's own colour is its fill, a tint's its mark.
              context.design.board == WeftBoardForm.blocks
                  ? boardTone(context, hue).card
                  : boardTone(context, hue).strong,
          ]),
        ),
      ),
    ),
  );
}

class _Paper extends CustomPainter {
  _Paper(this.fall, this.colors) : super(repaint: fall);

  static const int _pieces = 44;

  final Animation<double> fall;
  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    final t = fall.value;
    if (t == 0 || t == 1) return;
    // The same fall each time.
    final random = math.Random(7);
    final paint = Paint();
    for (var i = 0; i < _pieces; i++) {
      final from = random.nextDouble();
      final late = random.nextDouble();
      final drift = (random.nextDouble() - 0.5) * 90;
      final speed = 0.7 + 0.5 * random.nextDouble();
      final turns = (random.nextDouble() - 0.5) * 12;
      final wide = 6 + 5 * random.nextDouble();
      paint.color = colors[i % colors.length].withValues(
        alpha: (1 - t) < 0.25 ? (1 - t) * 4 : 1,
      );
      canvas
        ..save()
        ..translate(
          from * size.width + drift * t,
          -20 + ((0.5 * t + 0.9 * t * t) * speed - 0.4 * late) * size.height,
        )
        ..rotate(turns * t);
      final piece = Rect.fromCenter(
        center: Offset.zero,
        width: wide,
        height: wide * 0.6,
      );
      if (i.isEven) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(piece, const Radius.circular(2)),
          paint,
        );
      } else {
        canvas.drawOval(piece, paint);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_Paper old) => old.colors != colors;
}
