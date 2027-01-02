import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import 'localisation.dart';
import 'show_more.dart';

/// One page of the first start, and of connecting a messenger: a way back and
/// where it is at the top, then words that scroll, then the buttons, which
/// never leave the screen.
///
/// On a tablet or a computer the page keeps the width of a phone and stands in
/// the middle, with its buttons right under it.
class FirstStartPage extends StatelessWidget {
  const FirstStartPage({
    super.key,
    required this.children,
    required this.actions,
    this.title,
    this.lead,
    this.leadWidget,
    this.mark,
    this.markBeside = false,
    this.onBack,
    this.onSkip,
    this.step,
    this.steps = 0,
  });

  final String? title;

  /// Under the title, in one or two sentences.
  final String? lead;

  /// Instead of [lead], for text with a link in it.
  final Widget? leadWidget;

  /// What the page is about, over the title: a messenger's sign.
  final Widget? mark;

  /// Puts [mark] in one line with the title, where the text is not large.
  final bool markBeside;

  final List<Widget> children;

  /// The one main button first.
  final List<Widget> actions;

  /// To the page before; the system's back does the same. Null on the first.
  final VoidCallback? onBack;

  /// Past the page, at the top. Null shows no such button.
  final VoidCallback? onSkip;

  /// This page, from zero, out of [steps]. Null draws no dots.
  final int? step;
  final int steps;

  static const double width = 440;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 600 && size.height >= 600;
    final beside =
        markBeside && MediaQuery.textScalerOf(context).scale(10) <= 14;
    final heading = switch (title) {
      final title? => Semantics(
        header: true,
        child: Text(
          title,
          style: context.text.headlineSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      null => null,
    };
    final words = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (mark case final mark? when !beside) ...[
          Align(alignment: AlignmentDirectional.centerStart, child: mark),
          const SizedBox(height: WeftSpace.lg),
        ],
        if (heading != null && mark != null && beside)
          Row(
            children: [
              mark!,
              const SizedBox(width: WeftSpace.md),
              Expanded(child: heading),
            ],
          )
        else
          ?heading,
        if (lead case final lead?) ...[
          const SizedBox(height: WeftSpace.sm),
          Text(
            lead,
            style: context.text.bodyMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ] else if (leadWidget case final lead?) ...[
          const SizedBox(height: WeftSpace.sm),
          lead,
        ],
        if (title != null) const SizedBox(height: WeftSpace.xl),
        ...children,
      ],
    );

    return PopScope(
      canPop: onBack == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) onBack?.call();
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              _TopBar(onBack: onBack, onSkip: onSkip, step: step, steps: steps),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: width),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Loose where there is room to spare, so the buttons
                        // follow the words instead of the window's edge.
                        Flexible(
                          fit: wide ? FlexFit.loose : FlexFit.tight,
                          child: LayoutBuilder(
                            builder: (context, box) => SingleChildScrollView(
                              padding: const EdgeInsets.symmetric(
                                horizontal: WeftSpace.xl,
                              ),
                              child: words,
                            ),
                          ),
                        ),
                        Padding(
                          padding: EdgeInsetsDirectional.only(
                            start: WeftSpace.xl,
                            end: WeftSpace.xl,
                            top: wide ? WeftSpace.xl : WeftSpace.md,
                            bottom: wide ? WeftSpace.xxl : WeftSpace.md,
                          ),
                          child: _Buttons(actions),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The buttons in one shape and one height, whatever the design gives each
/// kind.
class _Buttons extends StatelessWidget {
  const _Buttons(this.actions);

  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final height = WidgetStatePropertyAll(Size(0, context.isMac ? 38 : 48));
    final filled = (theme.filledButtonTheme.style ?? const ButtonStyle())
        .copyWith(minimumSize: height);
    return Theme(
      data: theme.copyWith(
        filledButtonTheme: FilledButtonThemeData(style: filled),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: (theme.outlinedButtonTheme.style ?? const ButtonStyle())
              .copyWith(
                minimumSize: height,
                shape: filled.shape,
                padding: filled.padding,
              ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, action) in actions.indexed) ...[
            if (i > 0) const SizedBox(height: WeftSpace.sm),
            action,
          ],
        ],
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.onBack,
    required this.onSkip,
    required this.step,
    required this.steps,
  });

  final VoidCallback? onBack;
  final VoidCallback? onSkip;
  final int? step;
  final int steps;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 56,
    // The dots are in the middle, and make room for long words beside them.
    child: NavigationToolbar(
      middleSpacing: WeftSpace.xs,
      leading: onBack == null
          ? null
          : Padding(
              padding: EdgeInsetsDirectional.only(
                // Past the window's own buttons on a Mac.
                start: WeftSpace.xs + WeftAppBar.insetFor(context),
              ),
              child: Center(
                widthFactor: 1,
                child: BackButton(onPressed: onBack),
              ),
            ),
      middle: switch (step) {
        final step? when steps > 1 => Semantics(
          label: context.l10n.tourProgress(step + 1, steps),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < steps; i++)
                  AnimatedContainer(
                    duration: context.motion.normal,
                    width: i == step ? 22 : 8,
                    height: 8,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      color: i == step
                          ? context.colors.primary
                          : context.colors.surfaceContainerHighest,
                    ),
                  ),
              ],
            ),
          ),
        ),
        _ => null,
      },
      trailing: onSkip == null
          ? null
          : Padding(
              padding: const EdgeInsetsDirectional.only(end: WeftSpace.md),
              child: TextButton(
                onPressed: onSkip,
                child: Text(context.l10n.commonSkip),
              ),
            ),
    ),
  );
}

/// A quiet line of links under what they belong to.
class FirstStartLink extends StatelessWidget {
  const FirstStartLink(this.label, {super.key, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    style: TextButton.styleFrom(
      padding: const EdgeInsetsDirectional.only(end: WeftSpace.lg),
      minimumSize: const Size(0, kMinInteractiveDimension),
      alignment: AlignmentDirectional.centerStart,
    ),
    onPressed: onPressed,
    child: Text(label),
  );
}

/// Small print with a way to the whole of it.
class FirstStartNote extends StatelessWidget {
  const FirstStartNote({
    super.key,
    required this.icon,
    required this.text,
    this.more,
    this.link,
    this.onLink,
  });

  final IconData icon;
  final String text;

  /// What [text] leaves out, folded behind "More".
  final String? more;

  /// Null for a note with nothing more to say.
  final String? link;
  final VoidCallback? onLink;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, size: 18, color: context.colors.onSurfaceVariant),
      const SizedBox(width: WeftSpace.sm),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ShortText(
              text,
              more: more,
              style: context.text.bodyMedium?.copyWith(
                color: context.colors.onSurfaceVariant,
                height: 1.4,
              ),
            ),
            if (link case final link?) FirstStartLink(link, onPressed: onLink),
          ],
        ),
      ),
    ],
  );
}

/// One thing to do, with what helps to do it.
typedef GuideStep = ({String title, String? hint});

/// What to do one after the other, numbered, in one card.
class GuideSteps extends StatelessWidget {
  const GuideSteps(this.steps, {super.key});

  final List<GuideStep> steps;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(
      horizontal: WeftSpace.lg,
      vertical: WeftSpace.sm,
    ),
    decoration: BoxDecoration(
      color: context.colors.surfaceContainerLow,
      borderRadius: WeftRadius.allLg,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, step) in steps.indexed)
          MergeSemantics(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
              child: Row(
                children: [
                  GuideNumber(index + 1),
                  const SizedBox(width: WeftSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          step.title,
                          style: context.text.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (step.hint case final hint?)
                          Text(
                            hint,
                            style: context.text.bodyMedium?.copyWith(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    ),
  );
}

/// The number of a step in its small tinted square.
class GuideNumber extends StatelessWidget {
  const GuideNumber(this.number, {super.key});

  final int number;

  @override
  Widget build(BuildContext context) => GuideTile(
    // l10n-ignore: a step number, the same in every language.
    child: Text(
      '$number',
      style: context.text.titleSmall?.copyWith(
        color: context.colors.primary,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

/// A small tinted square for a number or an icon.
class GuideTile extends StatelessWidget {
  const GuideTile({super.key, required this.child, this.size = 36});

  GuideTile.icon(IconData icon, {Key? key, double size = 36})
    : this(
        key: key,
        size: size,
        child: Builder(
          builder: (context) =>
              Icon(icon, size: size * 0.55, color: context.colors.primary),
        ),
      );

  final Widget child;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    alignment: Alignment.center,
    // Grows with large text, up to a point.
    width: MediaQuery.textScalerOf(context).scale(size).clamp(size, 56),
    height: MediaQuery.textScalerOf(context).scale(size).clamp(size, 56),
    decoration: BoxDecoration(
      color: context.colors.primary.withValues(alpha: 0.12),
      borderRadius: WeftRadius.allSm,
    ),
    child: child,
  );
}

/// The main button's label while it works: the spinner replaces the words, so
/// the button keeps a name for a screen reader.
class BusyLabel extends StatelessWidget {
  const BusyLabel(this.label, {super.key, required this.busy});

  final String label;
  final bool busy;

  @override
  Widget build(BuildContext context) => busy
      ? SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            semanticsLabel: context.l10n.loginWorking,
          ),
        )
      : Text(label, textAlign: TextAlign.center);
}
