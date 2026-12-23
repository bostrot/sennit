import 'package:flutter/material.dart';

import '../designs/design.dart';
import '../designs/design_tokens.dart';
import '../theme.dart';
import '../todo_colors.dart';
import '../tokens.dart';
import 'weft_avatar.dart';

/// What a design's first screen is made of, for its picture in the picker.
enum WeftDesignSketch {
  /// Rows, one under the other.
  list,

  /// Large cards.
  cards,

  /// One question with its answers.
  question,
}

/// A small picture of a design: its first screen and two messages.
///
/// Drawn from the design's own theme, so it follows the accent and the
/// brightness it would have, and a new design has a picture without anyone
/// drawing one. No words and no semantics: whoever shows it names it.
class WeftDesignPreview extends StatefulWidget {
  const WeftDesignPreview({
    super.key,
    required this.design,
    required this.seed,
    required this.brightness,
    this.amoled = false,
    this.highContrast = false,
  });

  final WeftDesign design;
  final Color seed;
  final Brightness brightness;
  final bool amoled;
  final bool highContrast;

  @override
  State<WeftDesignPreview> createState() => _WeftDesignPreviewState();
}

class _WeftDesignPreviewState extends State<WeftDesignPreview> {
  late ThemeData _theme = _build();

  ThemeData _build() => WeftTheme.build(
    seed: widget.seed,
    brightness: widget.brightness,
    amoled: widget.amoled,
    highContrast: widget.highContrast,
    design: widget.design,
  );

  @override
  void didUpdateWidget(WeftDesignPreview old) {
    super.didUpdateWidget(old);
    // A theme is a few milliseconds; the sheet rebuilds on every slider step.
    if (old.design != widget.design ||
        old.seed != widget.seed ||
        old.brightness != widget.brightness ||
        old.amoled != widget.amoled ||
        old.highContrast != widget.highContrast) {
      _theme = _build();
    }
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: ExcludeSemantics(
      child: Theme(
        data: _theme,
        child: _Sketch(kind: widget.design.spec.sketch),
      ),
    ),
  );
}

class _Sketch extends StatelessWidget {
  const _Sketch({required this.kind});

  final WeftDesignSketch kind;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ColoredBox(
      color: colors.surface,
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Container(
              height: 16,
              alignment: AlignmentDirectional.centerStart,
              padding: const EdgeInsets.symmetric(horizontal: WeftSpace.xs),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: AlignmentDirectional.centerStart,
                  end: AlignmentDirectional.centerEnd,
                  colors: context.todoColors.heroGradient,
                ),
                borderRadius: const BorderRadius.all(Radius.circular(5)),
              ),
              child: _Line(width: 30, color: context.todoColors.onHero),
            ),
            ...switch (kind) {
              WeftDesignSketch.list => const [
                _Row(title: 34, unread: true),
                _Row(title: 26),
              ],
              WeftDesignSketch.cards => const [_Card()],
              WeftDesignSketch.question => const [_Question()],
            },
            const _Bubble(own: false),
            const _Bubble(own: true),
          ],
        ),
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.width, required this.color, this.height = 4});

  final double width;
  final double height;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(height / 2),
    ),
  );
}

class _Row extends StatelessWidget {
  const _Row({required this.title, this.unread = false});

  final double title;
  final bool unread;

  @override
  Widget build(BuildContext context) {
    const size = 14.0;
    final squircle = context.design.avatarShape == WeftAvatarShape.squircle;
    return Row(
      children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: context.colors.primaryContainer,
            borderRadius: BorderRadius.circular(
              squircle ? size * kWeftSquircleRadius : size / 2,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Line(width: title, color: context.colors.onSurface),
              const SizedBox(height: 3),
              _Line(
                width: title + 14,
                height: 3,
                color: context.colors.outlineVariant,
              ),
            ],
          ),
        ),
        if (unread)
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: context.palette.unreadDot,
              shape: BoxShape.circle,
            ),
          ),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  const _Card();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(7),
    decoration: BoxDecoration(
      color: context.palette.ownBubble,
      borderRadius: const BorderRadius.all(Radius.circular(8)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Line(width: 46, height: 8, color: context.palette.ownBubbleText),
        const SizedBox(height: 5),
        _Line(width: 58, color: context.palette.ownBubbleText),
      ],
    ),
  );
}

class _Question extends StatelessWidget {
  const _Question();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(6),
    decoration: BoxDecoration(
      color: context.colors.surfaceContainerHigh,
      borderRadius: const BorderRadius.all(Radius.circular(8)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Line(width: 52, height: 5, color: context.colors.onSurface),
        const SizedBox(height: 6),
        Row(
          children: [
            _Line(width: 24, height: 9, color: context.colors.primary),
            const SizedBox(width: 4),
            _Line(width: 24, height: 9, color: context.colors.outlineVariant),
          ],
        ),
      ],
    ),
  );
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.own});

  final bool own;

  @override
  Widget build(BuildContext context) {
    final style = context.design.message;
    final palette = context.palette;
    final plain = !own && style.incoming == WeftIncomingFrame.plain;
    // The real corner is for a bubble three times as high.
    final corners = style.cornersFor(own: own);
    Radius small(Radius radius) => Radius.circular(radius.x / 3);
    return Align(
      alignment: own
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
      child: Container(
        padding: plain
            ? EdgeInsets.zero
            : const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: plain
            ? null
            : BoxDecoration(
                color: own ? palette.ownBubble : palette.peerBubble,
                borderRadius: BorderRadiusDirectional.only(
                  topStart: small(corners.topStart),
                  topEnd: small(corners.topEnd),
                  bottomStart: small(corners.bottomStart),
                  bottomEnd: small(corners.bottomEnd),
                ),
              ),
        child: _Line(
          width: own ? 34 : 44,
          color: plain
              ? context.colors.onSurface
              : own
              ? palette.ownBubbleText
              : palette.peerBubbleText,
        ),
      ),
    );
  }
}
