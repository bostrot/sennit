import 'package:flutter/material.dart';

import '../contrast.dart';
import '../designs/design_tokens.dart';
import '../mac/mac_panels.dart';
import '../surface.dart';
import '../tap_target.dart';
import '../theme.dart';
import '../tokens.dart';
import 'unread_badge.dart';

/// One line of a menu.
@immutable
class WeftMenuEntry<T> {
  const WeftMenuEntry({
    this.key,
    required this.value,
    required this.label,
    this.icon,
    this.leading,
    this.detail,
    this.count = 0,
    this.urgent = false,
    this.selected = false,
    this.checked,
    this.enabled = true,
    this.destructive = false,
    this.semanticsLabel,
  });

  /// Of the line itself, for a test to find it by.
  final Key? key;

  /// What the menu answers when this is chosen.
  final T value;
  final String label;
  final IconData? icon;

  /// Drawn in place of [icon]: a network's glyph, a hand in a skin tone.
  final Widget? leading;

  /// A second, quieter line. In the sheet only: a popup is read at a glance.
  final String? detail;

  /// What waits behind it. Nothing is drawn at zero.
  final int count;

  /// Whether [count] is in the error colour, for what keeps messages away.
  final bool urgent;

  /// Whether this is the choice in force. It has a tick.
  final bool selected;

  /// The state a reader hears, for an entry that turns something on and off
  /// and whose name says what a tap does rather than what is.
  final bool? checked;
  final bool enabled;

  /// Whether it deletes or blocks. Such entries stand last, apart from the
  /// rest, in the error colour, wherever they were listed.
  final bool destructive;

  /// Read in place of [label], with the count in it where there is one.
  final String? semanticsLabel;
}

/// The shape a menu opens in.
enum WeftMenuShape {
  /// A popup, or on a phone the sheet once the menu is long.
  automatic,

  /// At what opened it.
  popup,

  /// From below.
  sheet,
}

/// Entries that belong together. An empty group is left out, so a caller can
/// list what a group may have and say with `if` what it has.
typedef WeftMenuGroup<T> = List<WeftMenuEntry<T>>;

/// Something over the entries, such as a row of reactions. `choose` closes
/// the menu with an answer.
typedef WeftMenuHeader<T> =
    Widget Function(BuildContext context, ValueChanged<T> choose);

/// The most entries a phone shows as a popup. More of them cover the page
/// and end where a thumb does not reach.
const int kWeftMenuPopupMost = 6;

/// Opens a menu and answers what was chosen, or null.
///
/// The one way to a menu in the app: the look is the design's
/// ([WeftMenuStyle]), entries are at least 48 points for a finger and compact
/// for a pointer, and which shape it opens in follows from its length.
///
/// The popup opens at [at], a point such as the cursor, or under [anchor], the
/// control that opened it; both are global. Without either it is under the
/// middle of [context]'s own box.
Future<T?> showWeftMenu<T>(
  BuildContext context, {
  required List<WeftMenuGroup<T>> groups,
  Offset? at,
  Rect? anchor,
  WeftMenuHeader<T>? header,
  WeftMenuShape shape = WeftMenuShape.automatic,
  String? semanticsLabel,
}) {
  final arranged = _arranged(groups);
  if (arranged.isEmpty && header == null) return Future<T?>.value();
  final length = arranged.fold(0, (sum, group) => sum + group.length);
  final phone =
      !context.hasPointer && MediaQuery.sizeOf(context).shortestSide < 600;
  final sheet = switch (shape) {
    WeftMenuShape.popup => false,
    WeftMenuShape.sheet => true,
    WeftMenuShape.automatic =>
      phone && context.design.menu.longAsSheet && length > kWeftMenuPopupMost,
  };
  final motion = context.motion;
  if (sheet) {
    return showWeftPanel<T>(
      context: context,
      showDragHandle: true,
      // Cards need a ground they stand out from.
      backgroundColor: context.design.section.form == WeftSectionForm.card
          ? context.colors.surface
          : null,
      sheetAnimationStyle: motion.reduced
          ? AnimationStyle.noAnimation
          : AnimationStyle(
              curve: motion.standard,
              duration: motion.normal,
              reverseCurve: Curves.easeInCubic,
              reverseDuration: motion.fast,
            ),
      builder: (_) => _MenuSheet<T>(
        groups: arranged,
        header: header,
        semanticsLabel: semanticsLabel,
      ),
    );
  }

  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final box = context.findRenderObject()! as RenderBox;
  final from =
      anchor ??
      (at == null
          ? box.localToGlobal(box.size.center(Offset.zero)) & Size.zero
          : at & Size.zero);
  final under = anchor == null ? 0.0 : WeftSpace.xs;
  return showMenu<T>(
    context: context,
    position: RelativeRect.fromRect(
      overlay.globalToLocal(from.bottomLeft + Offset(0, under)) &
          Size(from.width, 0),
      Offset.zero & overlay.size,
    ),
    // A row's ink ends at the menu's own corners.
    clipBehavior: Clip.antiAlias,
    constraints: BoxConstraints(
      minWidth: context.hasPointer ? 160 : 216,
      maxWidth: 320,
    ),
    semanticLabel: semanticsLabel,
    popUpAnimationStyle: motion.reduced
        ? AnimationStyle.noAnimation
        : AnimationStyle(
            curve: motion.standard,
            duration: motion.normal,
            reverseDuration: motion.instant,
          ),
    items: [
      if (header != null) ...[
        _MenuHead<T>(builder: header),
        if (arranged.isNotEmpty) const PopupMenuDivider(height: _breakExtent),
      ],
      for (final (i, group) in arranged.indexed) ...[
        if (i > 0) _MenuBreak<T>(),
        for (final entry in group) WeftMenuItem<T>(entry: entry),
      ],
    ],
  );
}

/// [groups] without the empty ones, and what is destructive in a group of its
/// own at the end.
List<WeftMenuGroup<T>> _arranged<T>(List<WeftMenuGroup<T>> groups) => [
  for (final group in [
    for (final group in groups)
      [
        for (final entry in group)
          if (!entry.destructive) entry,
      ],
    [
      for (final group in groups)
        for (final entry in group)
          if (entry.destructive) entry,
    ],
  ])
    if (group.isNotEmpty) group,
];

const double _breakExtent = 9;

/// A button that opens a menu: [PopupMenuButton] in the app's look.
///
/// The entries are asked for when it opens, so they say what is true then.
class WeftMenuButton<T> extends PopupMenuButton<T> {
  WeftMenuButton({
    super.key,
    required this.groups,
    this.menuShape = WeftMenuShape.automatic,
    super.onOpened,
    super.onSelected,
    super.onCanceled,
    super.tooltip,
    super.enabled,
    super.icon,
    super.iconColor,
    super.child,
  }) : super(
         itemBuilder: (context) => [
           for (final group in groups(context))
             for (final entry in group) WeftMenuItem<T>(entry: entry),
         ],
       );

  final List<WeftMenuGroup<T>> Function(BuildContext context) groups;
  final WeftMenuShape menuShape;

  @override
  PopupMenuButtonState<T> createState() => _WeftMenuButtonState<T>();
}

class _WeftMenuButtonState<T> extends PopupMenuButtonState<T> {
  @override
  void showButtonMenu() {
    final button = widget as WeftMenuButton<T>;
    final groups = button.groups(context);
    if (groups.every((group) => group.isEmpty)) return;
    button.onOpened?.call();
    showWeftMenu<T>(
      context,
      groups: groups,
      anchor: weftMenuAnchor(context),
      shape: button.menuShape,
    ).then<void>((choice) {
      if (!mounted) return;
      final now = widget as WeftMenuButton<T>;
      choice == null ? now.onCanceled?.call() : now.onSelected?.call(choice);
    });
  }
}

/// The global rect of [context]'s box, to open a menu under it.
Rect weftMenuAnchor(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// One entry in a popup. Its highlight is inset from the menu's edge and
/// rounded like it.
class WeftMenuItem<T> extends PopupMenuItem<T> {
  WeftMenuItem({required this.entry})
    : super(
        key: entry.key,
        value: entry.value,
        enabled: entry.enabled,
        child: null,
      );

  final WeftMenuEntry<T> entry;

  @override
  PopupMenuItemState<T, WeftMenuItem<T>> createState() => _MenuItemState<T>();
}

class _MenuItemState<T> extends PopupMenuItemState<T, WeftMenuItem<T>> {
  @override
  Widget build(BuildContext context) {
    final look = WeftMenuLook.of(context);
    return MergeSemantics(
      child: buildSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: WeftSpace.dense),
          child: _MenuInk(
            radius: look.rowRadius,
            onTap: widget.enabled ? handleTap : null,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: look.rowExtent),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: context.hasPointer ? WeftSpace.sm : WeftSpace.md,
                  vertical: context.hasPointer ? WeftSpace.xxs : WeftSpace.sm,
                ),
                child: _MenuLine<T>(entry: widget.entry),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The highlight under a line: hovered, focused and pressed are three steps
/// of one tint, so it is clear which line a finger is on.
class _MenuInk extends StatelessWidget {
  const _MenuInk({
    required this.radius,
    required this.onTap,
    required this.child,
  });

  final BorderRadius radius;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ink = context.colors.primary;
    return InkWell(
      onTap: onTap,
      canRequestFocus: onTap != null,
      borderRadius: radius,
      overlayColor: WidgetStateProperty.resolveWith(
        (states) => ink.withValues(
          alpha: states.contains(WidgetState.pressed)
              ? 0.18
              : states.contains(WidgetState.focused)
              ? 0.14
              : states.contains(WidgetState.hovered)
              ? 0.08
              : 0,
        ),
      ),
      child: child,
    );
  }
}

/// What a line shows, in either shape.
class _MenuLine<T> extends StatelessWidget {
  const _MenuLine({required this.entry, this.sheet = false});

  final WeftMenuEntry<T> entry;
  final bool sheet;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = context.design.menu;
    final compact = context.hasPointer;
    Color shown(Color color) =>
        entry.enabled ? color : color.withValues(alpha: 0.38);
    final ink = shown(entry.destructive ? colors.error : colors.onSurface);
    final icon = shown(
      entry.destructive
          ? colors.error
          : style.accentIcons
          ? colors.primary
          : colors.onSurfaceVariant,
    );
    final size = compact ? 16.0 : 22.0;
    final base = sheet || !compact
        ? context.text.bodyLarge
        : context.text.bodyMedium;
    final leading =
        entry.leading ??
        (entry.icon == null ? null : Icon(entry.icon, size: size, color: icon));
    final count = entry.count;
    final line = Row(
      children: [
        if (leading != null) ...[
          // In a column of their own, so the names stand under each other.
          ConstrainedBox(
            constraints: BoxConstraints(minWidth: size),
            child: leading,
          ),
          SizedBox(width: compact ? WeftSpace.sm : WeftSpace.md),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                entry.label,
                style: base?.copyWith(
                  color: ink,
                  fontWeight: compact ? null : style.weight,
                ),
              ),
              if (sheet && entry.detail != null)
                Text(
                  entry.detail!,
                  style: context.text.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        if (count > 0) ...[
          const SizedBox(width: WeftSpace.md),
          WeftUnreadBadge(
            count: count,
            color: entry.urgent ? colors.error : colors.secondaryContainer,
            ink: entry.urgent
                ? WeftContrast.ensure(colors.onError, colors.error)
                : WeftContrast.ensure(
                    colors.onSecondaryContainer,
                    colors.secondaryContainer,
                  ),
            extent: compact ? 16 : 20,
            fontSize: compact ? 10 : 11,
          ),
        ],
        if (entry.selected) ...[
          const SizedBox(width: WeftSpace.md),
          Icon(
            Icons.check_rounded,
            size: compact ? 16 : 20,
            color: colors.primary,
          ),
        ],
      ],
    );
    if (entry.semanticsLabel == null && !entry.selected) {
      return entry.checked == null
          ? line
          : Semantics(checked: entry.checked, child: line);
    }
    return Semantics(
      label: entry.semanticsLabel ?? entry.label,
      selected: entry.selected ? true : null,
      checked: entry.checked,
      excludeSemantics: true,
      child: line,
    );
  }
}

/// Between two groups of a popup.
class _MenuBreak<T> extends PopupMenuEntry<T> {
  const _MenuBreak();

  @override
  double get height => _breakExtent;

  @override
  bool represents(T? value) => false;

  @override
  State<_MenuBreak<T>> createState() => _MenuBreakState<T>();
}

class _MenuBreakState<T> extends State<_MenuBreak<T>> {
  @override
  Widget build(BuildContext context) => _breakOf(context);
}

/// A pointer's compact menu is too tight for room alone to say it.
Widget _breakOf(BuildContext context) =>
    context.design.menu.groups == WeftMenuBreak.line || context.hasPointer
    ? Divider(
        height: _breakExtent,
        thickness: MediaQuery.highContrastOf(context) ? 1 : 0.5,
        indent: WeftSpace.lg,
        endIndent: WeftSpace.lg,
        color: context.palette.divider,
      )
    : const SizedBox(height: WeftSpace.lg);

class _MenuHead<T> extends PopupMenuEntry<T> {
  const _MenuHead({required this.builder});

  final WeftMenuHeader<T> builder;

  @override
  double get height => kWeftMinTapTarget;

  @override
  bool represents(T? value) => false;

  @override
  State<_MenuHead<T>> createState() => _MenuHeadState<T>();
}

class _MenuHeadState<T> extends State<_MenuHead<T>> {
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: WeftSpace.sm),
    child: widget.builder(
      context,
      (value) => Navigator.of(context).pop<T>(value),
    ),
  );
}

/// The menu from below, its groups on cards where the design has cards.
class _MenuSheet<T> extends StatelessWidget {
  const _MenuSheet({required this.groups, this.header, this.semanticsLabel});

  final List<WeftMenuGroup<T>> groups;
  final WeftMenuHeader<T>? header;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final section = context.design.section;
    final cards = section.form == WeftSectionForm.card && !context.isMac;
    void choose(T value) => Navigator.of(context).pop<T>(value);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: semanticsLabel,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsetsDirectional.fromSTEB(
            cards ? WeftSpace.md : WeftSpace.sm,
            context.isMac ? WeftSpace.sm : 0,
            cards ? WeftSpace.md : WeftSpace.sm,
            WeftSpace.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (header != null) ...[
                header!(context, choose),
                if (cards)
                  const SizedBox(height: WeftSpace.sm)
                else if (groups.isNotEmpty)
                  _breakOf(context),
              ],
              for (final (i, group) in groups.indexed) ...[
                if (i > 0)
                  cards
                      ? const SizedBox(height: WeftSpace.sm)
                      : _breakOf(context),
                _group(context, group, cards ? section.radius : null, choose),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _group(
    BuildContext context,
    WeftMenuGroup<T> group,
    BorderRadius? card,
    ValueChanged<T> choose,
  ) {
    final rows = Padding(
      padding: EdgeInsets.all(card == null ? 0 : WeftSpace.xs),
      child: Column(
        children: [
          for (final entry in group)
            MergeSemantics(
              key: entry.key,
              child: Semantics(
                button: true,
                enabled: entry.enabled,
                child: _MenuInk(
                  radius: card ?? WeftRadius.allMd,
                  onTap: entry.enabled ? () => choose(entry.value) : null,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: context.hasPointer
                          ? MacMetrics.menuItemHeight
                          : kWeftMinTapTarget,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: WeftSpace.md,
                        vertical: WeftSpace.dense,
                      ),
                      child: _MenuLine<T>(entry: entry, sheet: true),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    return Material(
      type: card == null ? MaterialType.transparency : MaterialType.canvas,
      color: card == null ? null : context.colors.surfaceBright,
      borderRadius: card,
      child: rows,
    );
  }
}

/// What a menu is drawn with, worked out once for a theme and handed to
/// Material's own menus as well.
@immutable
class WeftMenuLook {
  const WeftMenuLook._({
    required this.popup,
    required this.anchored,
    required this.button,
    required this.rowRadius,
    required this.rowExtent,
    required this.corners,
    required this.fill,
  });

  factory WeftMenuLook.from(ThemeData theme, WeftDesignTokens tokens) {
    final scheme = theme.colorScheme;
    final surface =
        theme.extension<WeftSurfaceTokens>() ?? const WeftSurfaceTokens();
    final mac = surface.surface == WeftSurface.mac;
    final compact = surface.pointer;
    final radius = mac
        ? const Radius.circular(MacMetrics.popoverRadius - 4)
        : compact
        ? WeftRadius.sm
        : tokens.menu.radius;
    final corners = BorderRadius.all(radius);
    // Concentric with the menu's own corners.
    final rowRadius = BorderRadius.all(
      Radius.circular((radius.x - WeftSpace.dense).clamp(4, 40)),
    );
    final palette = theme.extension<WeftPalette>()!;
    final fill = mac ? scheme.surfaceContainerHigh : scheme.surfaceBright;
    final shape = RoundedRectangleBorder(
      borderRadius: corners,
      side: BorderSide(
        color: mac ? palette.border : scheme.outlineVariant,
        width: 0.5,
      ),
    );
    // Wide and faint, like the floating bar's.
    final shadow = scheme.shadow.withValues(alpha: 0.42);
    final padding = EdgeInsets.symmetric(
      vertical: compact ? WeftSpace.xs : WeftSpace.dense,
    );
    final extent = compact ? MacMetrics.menuItemHeight : kWeftMinTapTarget;
    return WeftMenuLook._(
      corners: corners,
      rowRadius: rowRadius,
      rowExtent: extent,
      fill: fill,
      popup: PopupMenuThemeData(
        color: fill,
        elevation: 10,
        shadowColor: shadow,
        surfaceTintColor: Colors.transparent,
        shape: shape,
        menuPadding: padding,
        position: PopupMenuPosition.under,
        textStyle: compact
            ? theme.textTheme.bodyMedium
            : theme.textTheme.bodyLarge,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final style = compact
              ? theme.textTheme.bodyMedium
              : theme.textTheme.bodyLarge;
          return (style ?? const TextStyle()).copyWith(
            color: states.contains(WidgetState.disabled)
                ? scheme.onSurface.withValues(alpha: 0.38)
                : scheme.onSurface,
          );
        }),
      ),
      anchored: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(fill),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(10),
        shadowColor: WidgetStatePropertyAll(shadow),
        shape: WidgetStatePropertyAll(shape),
        padding: WidgetStatePropertyAll(
          padding + const EdgeInsets.symmetric(horizontal: WeftSpace.dense),
        ),
      ),
      button: ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(0, extent)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: rowRadius),
        ),
        iconColor: tokens.menu.accentIcons
            ? WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.disabled)
                    ? scheme.onSurface.withValues(alpha: 0.38)
                    : scheme.primary,
              )
            : null,
      ),
    );
  }

  /// The look of the ambient theme.
  static WeftMenuLook of(BuildContext context) =>
      WeftMenuLook.from(Theme.of(context), context.design);

  /// For Material's popups, its anchored menus and the lines of those.
  final PopupMenuThemeData popup;
  final MenuStyle anchored;
  final ButtonStyle button;

  final BorderRadius corners;
  final BorderRadius rowRadius;
  final double rowExtent;
  final Color fill;
}

/// A field that opens a list to choose from: [DropdownButtonFormField], whose
/// list no theme reaches, in the look of the menus.
class WeftDropdownField<T> extends StatelessWidget {
  const WeftDropdownField({
    super.key,
    required this.items,
    required this.onChanged,
    this.initialValue,
    this.decoration = const InputDecoration(),
    this.isExpanded = true,
  });

  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final T? initialValue;
  final InputDecoration decoration;
  final bool isExpanded;

  @override
  Widget build(BuildContext context) {
    final look = WeftMenuLook.of(context);
    return DropdownButtonFormField<T>(
      items: items,
      onChanged: onChanged,
      initialValue: initialValue,
      decoration: decoration,
      isExpanded: isExpanded,
      icon: const Icon(Icons.expand_more_rounded),
      borderRadius: look.corners,
      dropdownColor: look.fill,
      menuMaxHeight: MediaQuery.sizeOf(context).height * 0.6,
    );
  }
}
