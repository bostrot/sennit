import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

/// Where a message is written or spoken: the row at a conversation's foot.
///
/// The one widget that turns [WeftComposerStyle] into pixels. The composer
/// and the voice recorder hand it the same three parts and do not know
/// whether those stand on one surface, in three pills or in one.
class ComposerShell extends StatelessWidget {
  const ComposerShell({
    super.key,
    this.above = const [],
    required this.flat,
    this.start,
    required this.middle,
    required this.end,
    this.focusNode,
    this.edge,
  });

  /// What stands over the row: the message being answered, a cost.
  final List<Widget> above;

  /// The whole row for [WeftComposerForm.flat].
  final WidgetBuilder flat;

  /// The floating forms' parts: the round button at the start, what is in the
  /// pill, and the button that sends.
  final Widget? start;
  final Widget middle;
  final Widget end;

  /// The field's, for the ring around the pill it is in.
  final FocusNode? focusNode;

  /// The line over the flat form. Null for the divider's.
  final Color? edge;

  /// The form in use: a Mac's is always flat.
  static WeftComposerForm formOf(BuildContext context) =>
      context.isMac ? WeftComposerForm.flat : context.design.composer.form;

  /// Whether the messages run on underneath.
  static bool floats(BuildContext context) =>
      formOf(context) != WeftComposerForm.flat;

  /// The height of a pill and of the round buttons beside it.
  static const double _height = kWeftMinTapTarget;

  @override
  Widget build(BuildContext context) {
    final mac = context.isMac;
    final form = formOf(context);
    return Container(
      padding: mac
          ? const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.sm,
              WeftSpace.sm,
              WeftSpace.md,
              WeftSpace.sm,
            )
          : const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.md,
              WeftSpace.sm,
              WeftSpace.md,
              WeftSpace.md,
            ),
      decoration: form == WeftComposerForm.flat
          ? BoxDecoration(
              color: context.colors.surface,
              // `border`, not `divider`: this bounds the composer rather than
              // separating two blocks of text, and a low-vision user relies on
              // it to find where the message goes.
              // A hairline, not a rule: this separates two regions of one
              // screen, and the heavier border token drew a hard line across
              // the bottom of every conversation.
              border: Border(
                top: BorderSide(color: edge ?? context.palette.divider),
              ),
            )
          : null,
      child: SafeArea(
        top: false,
        child: switch (form) {
          WeftComposerForm.flat => flat(context),
          WeftComposerForm.pills => _pills(context),
          WeftComposerForm.pill => _pill(context),
        },
      ),
    );
  }

  Widget _pills(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      ...above,
      Row(
        // At the field's foot, where the caret is when the message is done.
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (start case final start?) ...[
            WeftFloatingSurface(
              child: SizedBox.square(dimension: _height, child: start),
            ),
            const SizedBox(width: WeftSpace.sm),
          ],
          Expanded(
            child: WeftFloatingSurface(
              focusNode: focusNode,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: _height),
                child: middle,
              ),
            ),
          ),
          const SizedBox(width: WeftSpace.sm),
          end,
        ],
      ),
    ],
  );

  Widget _pill(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      ...above,
      WeftFloatingSurface(
        focusNode: focusNode,
        radius: WeftRadius.allXl,
        child: Padding(
          padding: const EdgeInsets.all(WeftSpace.xxs),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              ?start,
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: _height),
                  child: middle,
                ),
              ),
              end,
            ],
          ),
        ),
      ),
    ],
  );
}

/// The round button that sends, records or saves, as the design draws it.
class ComposerSendButton extends StatelessWidget {
  const ComposerSendButton({
    super.key,
    required this.icon,
    this.tooltip,
    this.name,
    required this.onPressed,
  });

  final IconData icon;

  /// Null where a [Tooltip] around it shows it. That one gives the button no
  /// name: it needs a [name] then.
  final String? tooltip;

  /// What a screen reader calls the button when it has no [tooltip].
  final String? name;
  final VoidCallback? onPressed;

  static const BoxConstraints _mac = BoxConstraints.tightFor(
    width: 24,
    height: 24,
  );

  @override
  Widget build(BuildContext context) {
    final mac = context.isMac;
    final form = ComposerShell.formOf(context);
    if (form == WeftComposerForm.flat) {
      return IconButton.filled(
        onPressed: onPressed,
        iconSize: mac ? 13 : 18,
        visualDensity: mac ? VisualDensity.compact : null,
        constraints: mac ? _mac : null,
        padding: mac ? EdgeInsets.zero : null,
        icon: Icon(icon, semanticLabel: name),
        tooltip: tooltip,
      );
    }
    final gradient = context.design.composer.gradientSend;
    final colors = context.colors;
    final hero = context.todoColors;
    // A little smaller inside a pill, so the pill shows around it.
    final inset = form == WeftComposerForm.pill ? 3.0 : 0.0;
    return Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          child: Padding(
            padding: EdgeInsets.all(inset),
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: gradient ? null : colors.primary,
                gradient: gradient
                    ? LinearGradient(
                        begin: AlignmentDirectional.topStart,
                        end: AlignmentDirectional.bottomEnd,
                        colors: hero.heroGradient,
                      )
                    : null,
              ),
            ),
          ),
        ),
        IconButton(
          constraints: const BoxConstraints.tightFor(
            width: kWeftMinTapTarget,
            height: kWeftMinTapTarget,
          ),
          color: gradient ? hero.onHero : colors.onPrimary,
          // The way the message goes, where the paper plane is a button on a
          // surface of its own.
          icon: Icon(
            icon == Icons.send_rounded ? Icons.arrow_upward_rounded : icon,
            semanticLabel: name,
          ),
          tooltip: tooltip,
          onPressed: onPressed,
        ),
      ],
    );
  }
}

/// A strip over the composer: what waits to be sent, a draft being written, a
/// network that is signed out. The window's width, or a card where the
/// composer floats.
class ComposerStrip extends StatelessWidget {
  const ComposerStrip({
    super.key,
    required this.color,
    this.padding = EdgeInsets.zero,
    required this.child,
  });

  final Color color;
  final EdgeInsetsGeometry padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final floats = ComposerShell.floats(context);
    return Padding(
      padding: floats
          ? const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.md,
              WeftSpace.xs,
              WeftSpace.md,
              0,
            )
          : EdgeInsets.zero,
      child: Material(
        color: color,
        borderRadius: floats ? WeftRadius.allLg : null,
        clipBehavior: floats ? Clip.antiAlias : Clip.none,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}
