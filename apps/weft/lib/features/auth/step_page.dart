import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';

/// One page of the steps after sign-in: a way back, what it is about, where in
/// the steps it is, and the buttons.
///
/// The words scroll and the buttons do not: at the largest text sizes a
/// paragraph outgrows a small phone, and the way on has to stay in reach.
class StepPage extends StatelessWidget {
  const StepPage({
    super.key,
    required this.step,
    required this.steps,
    required this.onBack,
    required this.icon,
    required this.title,
    required this.body,
    required this.actions,
    this.badge,
    this.footer,
  });

  /// This page, from zero, out of [steps].
  final int step;
  final int steps;

  /// To the page before; null on the first. The system's back does the same.
  final VoidCallback? onBack;

  final IconData icon;
  final String title;
  final String body;

  /// Above the title.
  final Widget? badge;

  /// Under the text.
  final Widget? footer;

  /// The main button first.
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: onBack == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) onBack?.call();
      },
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Kept free on the first page as well, so nothing jumps.
                  SizedBox(
                    height: kMinInteractiveDimension,
                    child: onBack == null
                        ? null
                        : Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: BackButton(onPressed: onBack),
                          ),
                  ),
                  Expanded(child: _page(context)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _page(BuildContext context) {
    final words = AnimatedSwitcher(
      duration: WeftMotion.normal,
      switchInCurve: WeftMotion.enter,
      child: Column(
        key: ValueKey(step),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 56, color: context.colors.primary),
          const SizedBox(height: WeftSpace.xl),
          if (badge case final badge?) ...[
            badge,
            const SizedBox(height: WeftSpace.sm),
          ],
          Text(
            title,
            textAlign: TextAlign.center,
            style: context.text.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: WeftSpace.md),
          Text(
            body,
            textAlign: TextAlign.center,
            style: context.text.bodyMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
              height: 1.4,
            ),
          ),
          if (footer case final footer?) ...[
            const SizedBox(height: WeftSpace.sm),
            footer,
          ],
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsetsDirectional.only(
        start: WeftSpace.xl,
        end: WeftSpace.xl,
        bottom: WeftSpace.xl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Center(child: SingleChildScrollView(child: words)),
          ),
          const SizedBox(height: WeftSpace.lg),
          // Dots say where in the flow this is; the label says it to someone
          // who cannot see them.
          Semantics(
            label: context.l10n.tourProgress(step + 1, steps),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < steps; i++)
                  Container(
                    width: 8,
                    height: 8,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i == step
                          ? context.colors.primary
                          : context.colors.surfaceContainerHighest,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: WeftSpace.xl),
          for (final (i, action) in actions.indexed) ...[
            if (i > 0) const SizedBox(height: WeftSpace.sm),
            action,
          ],
        ],
      ),
    );
  }
}
