import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';

/// What a part of the page is coloured with. What it comes out as is the
/// design's: a tint, a loud block, or one bright mark on a plain sheet.
enum BoardHue { sun, leaf, coral, accent, sky, plain }

/// The colours of a part in [hue].
WeftTodoTone boardTone(BuildContext context, BoardHue hue) {
  final colors = context.todoColors;
  final scheme = context.colors;
  final tint = switch (hue) {
    BoardHue.sun => colors.medium,
    BoardHue.leaf => colors.easy,
    BoardHue.coral => colors.hard,
    BoardHue.accent => cardTone(context, scheme.primary),
    BoardHue.sky => cardTone(context, const Color(0xFF2E8BD8)),
    BoardHue.plain => _on(
      context,
      context.design.board == WeftBoardForm.steps
          ? scheme.surfaceContainerLow
          : scheme.surfaceContainer,
      scheme.primary,
    ),
  };
  return switch (context.design.board) {
    WeftBoardForm.steps => tint,
    WeftBoardForm.blocks => switch (hue) {
      BoardHue.leaf => loudTone(context),
      BoardHue.coral => loudTone(context, 1),
      BoardHue.sky => loudTone(context, 2),
      BoardHue.accent => loudTone(context, 3),
      BoardHue.sun => loudTone(context, 4),
      BoardHue.plain => tint,
    },
    WeftBoardForm.rings || WeftBoardForm.deck => _on(
      context,
      scheme.surfaceContainerLowest,
      hue == BoardHue.plain ? scheme.primary : tint.strong,
    ),
  };
}

/// [strong] and the page's inks on [card].
WeftTodoTone _on(BuildContext context, Color card, Color strong) {
  final scheme = context.colors;
  final highContrast = MediaQuery.highContrastOf(context);
  final fill = highContrast ? scheme.surface : card;
  final mark = WeftContrast.ensure(strong, fill);
  return WeftTodoTone(
    card: fill,
    ink: WeftContrast.ensure(scheme.onSurface, fill),
    mutedInk: WeftContrast.ensure(
      highContrast ? scheme.onSurface : scheme.onSurfaceVariant,
      fill,
    ),
    strong: mark,
    onStrong: WeftContrast.inkOn(mark),
    outline: highContrast ? scheme.onSurface : Colors.transparent,
  );
}

/// [mark] as bright as a fill can be that has an edge in [mark] around it or
/// writing on it, which are what meets the contrast.
Color boardVivid(BuildContext context, Color mark) {
  if (MediaQuery.highContrastOf(context)) return mark;
  final hsl = HSLColor.fromColor(mark);
  if (hsl.saturation < 0.08) return mark;
  return hsl.withSaturation(0.7).withLightness(0.6).toColor();
}

/// The empty part of a bar or a ring on [tone].
Color boardTrack(WeftTodoTone tone) => tone.strong.withValues(alpha: 0.16);

/// Numbers and headings in the type of the design.
extension BoardType on BuildContext {
  bool get _blocks => design.board == WeftBoardForm.blocks;

  TextStyle? boardHeading(Color ink) =>
      (_blocks ? text.headlineSmall : text.titleMedium)?.copyWith(
        color: ink,
        fontWeight: _blocks ? FontWeight.w800 : FontWeight.w700,
        letterSpacing: _blocks ? -0.6 : null,
        height: 1.15,
      );

  /// A sentence or a number that is the point of its card.
  TextStyle? boardLoud(Color ink) =>
      (_blocks ? text.headlineSmall : text.titleLarge)?.copyWith(
        color: ink,
        fontWeight: _blocks ? FontWeight.w800 : FontWeight.w700,
        letterSpacing: _blocks ? -0.6 : -0.3,
        height: 1.15,
      );

  /// Whether the text is so large that what stands side by side should not.
  bool get boardLargeText => MediaQuery.textScalerOf(this).scale(10) > 13;

  /// [value] in the reader's own digits.
  String boardNumber(int value) => NumberFormat.decimalPattern(
    Localizations.localeOf(this).toLanguageTag(),
  ).format(value);

  /// [name] inside a sentence: not longer than fits, and one that is written
  /// the other way round kept from turning the rest of it.
  String boardName(String name) {
    final letters = name.characters;
    final short = letters.length > 24 ? '${letters.take(23)}…' : name;
    final own = textDirectionOf(short);
    return own == null || own == Directionality.of(this)
        ? short
        : '\u2068$short\u2069';
  }
}

/// A part of the page on the design's kind of card.
class BoardPanel extends StatelessWidget {
  const BoardPanel({
    super.key,
    this.hue = BoardHue.plain,
    this.title,
    required this.builder,
  });

  final BoardHue hue;
  final String? title;
  final Widget Function(BuildContext context, WeftTodoTone tone) builder;

  @override
  Widget build(BuildContext context) {
    final form = context.design.board;
    final tone = boardTone(context, hue);
    final roomy = form != WeftBoardForm.steps;
    final content = Padding(
      padding: EdgeInsets.all(roomy ? 20 : WeftSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title case final title?) ...[
            BoardHeading(title, ink: tone.ink),
            const SizedBox(height: WeftSpace.md),
          ],
          builder(context, tone),
        ],
      ),
    );
    if (form == WeftBoardForm.deck) return WeftDeckCard(child: content);
    return Material(
      color: tone.card,
      shape: RoundedRectangleBorder(
        borderRadius: switch (form) {
          WeftBoardForm.blocks => WeftRadius.allXl,
          WeftBoardForm.rings => context.design.hero.radius,
          _ => context.design.card.radius,
        },
        side: BorderSide(
          color: tone.outline,
          width: 1.5,
          style: tone.outline.a == 0 ? BorderStyle.none : BorderStyle.solid,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: WeftGround(color: tone.card, child: content),
    );
  }
}

class BoardHeading extends StatelessWidget {
  const BoardHeading(this.title, {super.key, required this.ink});

  final String title;
  final Color ink;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(title, style: context.boardHeading(ink)),
  );
}

/// Grows from nothing to its full size once, the [index]th a little after the
/// one before. At once where the system asks for less motion.
class BoardGrow extends StatelessWidget {
  const BoardGrow({
    super.key,
    this.index = 0,
    this.curve = Curves.easeOutCubic,
    required this.builder,
  });

  final int index;
  final Curve curve;
  final Widget Function(BuildContext context, double share) builder;

  static const Duration _length = Duration(milliseconds: 460);

  @override
  Widget build(BuildContext context) {
    final wait = WeftMotion.stagger * 2 * index;
    final all = _length + wait;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: context.motion.reduced ? Duration.zero : all,
      curve: Interval(
        wait.inMilliseconds / all.inMilliseconds,
        1,
        curve: curve,
      ),
      builder: (context, share, _) => builder(context, share),
    );
  }
}

/// A bar filled to [value].
class BoardBar extends StatelessWidget {
  const BoardBar({
    super.key,
    required this.value,
    required this.tone,
    this.height = 10,
  });

  final double value;
  final WeftTodoTone tone;
  final double height;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: BoardGrow(
      builder: (context, share) => LinearProgressIndicator(
        value: value * share,
        minHeight: height,
        borderRadius: WeftRadius.pill,
        color: tone.strong,
        backgroundColor: boardTrack(tone),
      ),
    ),
  );
}

/// An icon in a filled circle.
class BoardMark extends StatelessWidget {
  const BoardMark({
    super.key,
    required this.icon,
    required this.tone,
    this.size = 36,
    this.filled = true,
  });

  final IconData icon;
  final WeftTodoTone tone;
  final double size;
  final bool filled;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: filled ? tone.strong : null,
        border: filled ? null : Border.all(color: tone.strong, width: 1.5),
      ),
      child: Icon(
        icon,
        size: size * 0.58,
        color: filled ? tone.onStrong : tone.strong,
      ),
    ),
  );
}
