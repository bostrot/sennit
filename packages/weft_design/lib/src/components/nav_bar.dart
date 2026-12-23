import 'package:flutter/material.dart';

import '../contrast.dart';
import '../designs/design_tokens.dart';
import '../focus.dart';
import '../tap_target.dart';
import '../theme.dart';
import '../todo_colors.dart';
import '../tokens.dart';

/// One place in a [WeftNavBar].
@immutable
class WeftNavItem {
  const WeftNavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
}

/// The app's places in a pill floating over the page, with one button for
/// something new at its end.
class WeftNavBar extends StatelessWidget {
  const WeftNavBar({
    super.key,
    required this.items,
    required this.actionIcon,
    required this.actionLabel,
    required this.onAction,
  });

  final List<WeftNavItem> items;
  final IconData actionIcon;
  final String actionLabel;
  final VoidCallback onAction;

  static const double _button = kWeftMinTapTarget;
  static const double _inset = 6;
  static const double _gap = WeftSpace.md;

  /// How much of the page's bottom the bar covers, the system's inset left
  /// out: what a list under it needs as padding.
  static const double extent = _button + 2 * _inset + 2 * _gap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = context.design.nav;
    final highContrast = MediaQuery.highContrastOf(context);
    final fill = style.inverse ? colors.inverseSurface : colors.surfaceBright;
    final ink = style.inverse ? colors.onInverseSurface : colors.onSurface;
    // In large text words do not fit beside each other; the name is still
    // what a reader hears.
    final roomy = MediaQuery.textScalerOf(context).scale(10) <= 13;
    final words = style.labels && roomy;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(_gap),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: fill,
                borderRadius: WeftRadius.pill,
                border: Border.all(
                  color: highContrast ? ink : colors.outlineVariant,
                  width: highContrast ? 1.5 : 0.5,
                ),
                boxShadow: highContrast
                    ? null
                    : const [
                        BoxShadow(
                          color: Color(0x33000000),
                          blurRadius: 20,
                          offset: Offset(0, 6),
                        ),
                      ],
              ),
              child: Padding(
                padding: const EdgeInsets.all(_inset),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final item in items)
                      if (style.labels || (roomy && item.selected))
                        Flexible(
                          flex: words && item.selected ? 4 : 3,
                          child: _NavButton(
                            item: item,
                            ink: ink,
                            icon: !words,
                            word: roomy,
                            inverse: style.inverse,
                          ),
                        )
                      else
                        _NavButton(
                          item: item,
                          ink: ink,
                          icon: true,
                          word: false,
                          inverse: style.inverse,
                        ),
                    const SizedBox(width: _inset),
                    _action(context),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _action(BuildContext context) {
    final style = context.design.nav;
    final colors = context.colors;
    final hero = context.todoColors;
    return Tooltip(
      message: actionLabel,
      excludeFromSemantics: true,
      child: WeftFocusable(
        label: actionLabel,
        onTap: onAction,
        shape: BoxShape.circle,
        child: Container(
          width: _button,
          height: _button,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: style.inverse ? colors.inversePrimary : null,
            gradient: style.inverse
                ? null
                : LinearGradient(
                    begin: AlignmentDirectional.topStart,
                    end: AlignmentDirectional.bottomEnd,
                    colors: hero.heroGradient,
                  ),
          ),
          child: Icon(
            actionIcon,
            color: style.inverse
                ? WeftContrast.inkOn(colors.inversePrimary)
                : hero.onHero,
          ),
        ),
      ),
    );
  }
}

class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.item,
    required this.ink,
    required this.icon,
    required this.word,
    required this.inverse,
  });

  final WeftNavItem item;
  final Color ink;

  /// What it shows: its picture, its word, or both.
  final bool icon;
  final bool word;
  final bool inverse;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    // The user's own bubble's pair: the accent as a fill in both themes.
    final palette = context.palette;
    final fill = inverse ? colors.onInverseSurface : palette.ownBubble;
    final color = !item.selected
        ? ink
        : inverse
        ? colors.inverseSurface
        : palette.ownBubbleText;
    return Tooltip(
      message: item.label,
      excludeFromSemantics: true,
      child: WeftFocusable(
        label: item.label,
        selected: item.selected,
        onTap: item.onTap,
        borderRadius: WeftRadius.pill,
        child: AnimatedContainer(
          duration: context.motion.fast,
          height: WeftNavBar._button,
          constraints: const BoxConstraints(minWidth: WeftNavBar._button),
          padding: const EdgeInsets.symmetric(horizontal: WeftSpace.md),
          decoration: BoxDecoration(
            color: item.selected ? fill : fill.withValues(alpha: 0),
            borderRadius: WeftRadius.pill,
          ),
          child: Center(
            widthFactor: 1,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon) Icon(item.icon, size: 22, color: color),
                if (icon && word) const SizedBox(width: WeftSpace.dense),
                if (word)
                  Flexible(
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.labelLarge?.copyWith(
                        color: color,
                        fontWeight: item.selected ? FontWeight.w700 : null,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
