import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../contrast.dart';
import '../designs/design_tokens.dart';
import '../focus.dart';
import '../tap_target.dart';
import '../theme.dart';
import '../todo_colors.dart';
import '../tokens.dart';
import 'unread_badge.dart';

/// One place in a [WeftNavBar].
@immutable
class WeftNavItem {
  const WeftNavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.name,
    this.badge = 0,
    this.urgent = false,
  });

  final IconData icon;

  /// The word for it in the bar, a short one.
  final String label;

  /// What a screen reader says, [badge] included. Null for [label].
  final String? name;

  /// How much waits there.
  final int badge;

  /// Whether [badge] counts something wrong.
  final bool urgent;
  final bool selected;
  final VoidCallback onTap;
}

/// How much of a [WeftNavBar]'s places is written out.
enum _Words { all, selected, none }

/// The app's places in a pill floating over the page, with one button for
/// something new at its end.
///
/// The names are whole or not there. They are measured, and when they do not
/// all fit every place becomes its icon, with the name of the chosen one
/// beside it while there is room for the longest; after that only icons.
/// Which it is depends on the places and the room, never on which is chosen,
/// so the bar does not change its form under the user's finger.
class WeftNavBar extends StatelessWidget {
  const WeftNavBar({
    super.key,
    required this.items,
    required this.actionIcon,
    required this.actionLabel,
    required this.onAction,
    this.onHold,
    this.holdHint,
  });

  final List<WeftNavItem> items;
  final IconData actionIcon;
  final String actionLabel;
  final VoidCallback onAction;

  /// Holding the bar, anywhere on it.
  final VoidCallback? onHold;

  /// What holding it does, as a screen reader says it.
  final String? holdHint;

  static const double _button = kWeftMinTapTarget;
  static const double _inset = 6;
  static const double _gap = WeftSpace.md;
  static const double _pad = WeftSpace.md;
  static const double _icon = 22;

  /// How much of the page's bottom the bar covers, the system's inset left
  /// out: what a list under it needs as padding.
  static const double extent = _button + 2 * _inset + 2 * _gap;

  /// The pill around [count] icons and the button.
  static double _iconsWidth(int count) =>
      count * _button + 3 * _inset + _button;

  static TextStyle? _style(BuildContext context, {required bool selected}) =>
      context.text.labelLarge?.copyWith(
        fontWeight: selected ? FontWeight.w700 : null,
      );

  _Words _words(BuildContext context, double width) {
    // Large text gets icons in every bar; the name is still what a reader
    // hears.
    if (MediaQuery.textScalerOf(context).scale(10) > 13) return _Words.none;
    // As the chosen one is drawn, which is the widest.
    final painter = TextPainter(
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    );
    final style = _style(context, selected: true);
    final widths = [
      for (final item in items)
        (painter
              ..text = TextSpan(text: item.label, style: style)
              ..layout())
            .width
            .ceilToDouble(),
    ];
    painter.dispose();
    final room = width - 3 * _inset - _button;
    final all = widths.fold(
      0.0,
      (sum, width) => sum + math.max(_button, width + 2 * _pad),
    );
    if (context.design.nav.labels && all <= room) return _Words.all;
    final named =
        (items.length - 1) * _button +
        2 * _pad +
        _icon +
        WeftSpace.dense +
        widths.fold(0.0, math.max);
    return named <= room ? _Words.selected : _Words.none;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = context.design.nav;
    final highContrast = MediaQuery.highContrastOf(context);
    final fill = style.inverse ? colors.inverseSurface : colors.surfaceBright;
    final ink = style.inverse ? colors.onInverseSurface : colors.onSurface;
    return SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // The smallest phones give the bar some of the page's margin
          // rather than smaller targets.
          final side = ((constraints.maxWidth - _iconsWidth(items.length)) / 2)
              .clamp(0.0, _gap);
          final width = math.min(constraints.maxWidth - 2 * side, 420.0);
          final words = _words(context, width);
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: side, vertical: _gap),
            child: Center(
              heightFactor: 1,
              child: GestureDetector(
                // Between the places; each restates it for a reader.
                onLongPress: onHold,
                excludeFromSemantics: true,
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
                          Flexible(
                            // Only a window narrower than any phone needs it.
                            flex: words == _Words.none ? 1 : 0,
                            child: _NavButton(
                              item: item,
                              ink: ink,
                              icon: words != _Words.all,
                              word:
                                  words == _Words.all ||
                                  (words == _Words.selected && item.selected),
                              inverse: style.inverse,
                              onHold: onHold,
                              holdHint: holdHint,
                            ),
                          ),
                        const SizedBox(width: _inset),
                        _action(context),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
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
      triggerMode: onHold == null ? null : TooltipTriggerMode.manual,
      child: WeftFocusable(
        label: actionLabel,
        onTap: onAction,
        onLongPress: onHold,
        onLongPressHint: holdHint,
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
    required this.onHold,
    required this.holdHint,
  });

  final WeftNavItem item;
  final Color ink;

  /// What it shows: its picture, its word, or both.
  final bool icon;
  final bool word;
  final bool inverse;
  final VoidCallback? onHold;
  final String? holdHint;

  /// [child], its name or without one its icon, with what waits there at its
  /// corner.
  Widget _badged(BuildContext context, Widget child, {required bool named}) {
    if (item.badge == 0) return child;
    final colors = context.colors;
    final out = named ? 10.0 : 9.0;
    return Badge(
      padding: EdgeInsets.zero,
      backgroundColor: Colors.transparent,
      // Beside it rather than over it, in the room around the name. A badge
      // does not mirror an offset it is given.
      offset: Offset(
        Directionality.of(context) == TextDirection.rtl ? -out : out,
        named ? -10 : -8,
      ),
      // The bar is as high in large text, and so is what is in it: a count
      // that grew would cover the icon it belongs to.
      label: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.2,
        child: WeftUnreadBadge(
          count: item.badge,
          color: item.urgent ? colors.error : colors.secondaryContainer,
          ink: item.urgent ? colors.onError : colors.onSecondaryContainer,
          extent: 16,
          fontSize: 10,
          horizontalPadding: WeftSpace.xs,
        ),
      ),
      child: child,
    );
  }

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
      message: item.name ?? item.label,
      excludeFromSemantics: true,
      triggerMode: onHold == null ? null : TooltipTriggerMode.manual,
      child: WeftFocusable(
        label: item.name ?? item.label,
        selected: item.selected,
        onTap: item.onTap,
        onLongPress: onHold,
        onLongPressHint: holdHint,
        borderRadius: WeftRadius.pill,
        child: AnimatedContainer(
          duration: context.motion.fast,
          height: WeftNavBar._button,
          constraints: const BoxConstraints(minWidth: WeftNavBar._button),
          padding: EdgeInsets.symmetric(horizontal: word ? WeftNavBar._pad : 0),
          decoration: BoxDecoration(
            color: item.selected ? fill : fill.withValues(alpha: 0),
            borderRadius: WeftRadius.pill,
          ),
          child: Center(
            widthFactor: 1,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon && word)
                  Icon(item.icon, size: WeftNavBar._icon, color: color)
                else if (icon)
                  _badged(
                    context,
                    Icon(item.icon, size: WeftNavBar._icon, color: color),
                    named: false,
                  ),
                if (icon && word) const SizedBox(width: WeftSpace.dense),
                if (word) _badged(context, _word(context, color), named: true),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _word(BuildContext context, Color color) => Text(
    item.label,
    maxLines: 1,
    softWrap: false,
    style: WeftNavBar._style(
      context,
      selected: item.selected,
    )?.copyWith(color: color),
  );
}
