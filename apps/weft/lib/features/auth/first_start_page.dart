import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';

/// One page of the first start: a way back and where it is at the top, then
/// words that scroll, then the buttons, which never leave the screen.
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
    this.onBack,
    this.step,
    this.steps = 0,
  });

  final String? title;

  /// Under the title, in one or two sentences.
  final String? lead;

  final List<Widget> children;

  /// The one main button first.
  final List<Widget> actions;

  /// To the page before; the system's back does the same. Null on the first.
  final VoidCallback? onBack;

  /// This page, from zero, out of [steps]. Null draws no dots.
  final int? step;
  final int steps;

  static const double width = 440;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 600 && size.height >= 600;
    final words = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title case final title?)
          Semantics(
            header: true,
            child: Text(
              title,
              style: context.text.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        if (lead case final lead?) ...[
          const SizedBox(height: WeftSpace.sm),
          Text(
            lead,
            style: context.text.bodyMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
              height: 1.4,
            ),
          ),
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
              _TopBar(onBack: onBack, step: step, steps: steps),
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
    required this.step,
    required this.steps,
  });

  final VoidCallback? onBack;
  final int? step;
  final int steps;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 56,
    child: Stack(
      // Its whole width, or the way back would stand beside the dots.
      fit: StackFit.expand,
      children: [
        if (onBack != null)
          PositionedDirectional(
            // Past the window's own buttons on a Mac.
            start: WeftSpace.xs + WeftAppBar.insetFor(context),
            top: 4,
            child: BackButton(onPressed: onBack),
          ),
        if (step case final step? when steps > 1)
          Semantics(
            label: context.l10n.tourProgress(step + 1, steps),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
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
      ],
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
