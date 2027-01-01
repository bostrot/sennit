import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/first_start_page.dart';
import '../../app/localisation.dart';
import 'bridge_guides.dart';

/// The way through a messenger's own app to where it takes a code, step by
/// step with a small drawing each, for the phone the person has.
class SignInWayScreen extends StatefulWidget {
  const SignInWayScreen({
    super.key,
    required this.network,
    required this.displayType,
    required this.iphone,
    this.onOpenApp,
  });

  final ChatNetwork network;

  /// `code` or `qr`, as in [signInWay].
  final String displayType;

  /// Which phone to begin with.
  final bool iphone;

  /// Opens the messenger's app, on a phone that has it.
  final VoidCallback? onOpenApp;

  @override
  State<SignInWayScreen> createState() => _SignInWayScreenState();
}

class _SignInWayScreenState extends State<SignInWayScreen> {
  late bool _iphone = widget.iphone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = widget.network.label;
    final steps =
        signInWay(l10n, widget.network, widget.displayType, iphone: _iphone) ??
        const <WayStep>[];
    return FirstStartPage(
      onBack: () => Navigator.of(context).pop(),
      title: l10n.connectWayTitle(name),
      leadWidget: !wayDependsOnPhone(widget.network)
          ? null
          : Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  _iphone ? l10n.connectWayIphone : l10n.connectWayAndroid,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _iphone = !_iphone),
                  child: Text(
                    _iphone
                        ? l10n.connectWayToAndroid
                        : l10n.connectWayToIphone,
                  ),
                ),
              ],
            ),
      actions: [
        if (widget.onOpenApp case final open?)
          FilledButton.icon(
            onPressed: open,
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: Text(l10n.phoneAwayAction(name)),
          )
        else
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.commonBack),
          ),
      ],
      children: [
        for (final (index, step) in steps.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: WeftSpace.sm),
            child: _WayCard(number: index + 1, step: step),
          ),
      ],
    );
  }
}

class _WayCard extends StatelessWidget {
  const _WayCard({required this.number, required this.step});

  final int number;
  final WayStep step;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Container(
      padding: const EdgeInsets.all(WeftSpace.md),
      decoration: BoxDecoration(
        color: context.colors.surfaceContainerLow,
        borderRadius: WeftRadius.allLg,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Sketch(step),
          const SizedBox(width: WeftSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // l10n-ignore: a step number, the same in every language.
                Text(
                  '$number',
                  style: context.text.titleSmall?.copyWith(
                    color: context.colors.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  step.text,
                  style: context.text.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// A corner of the other app, drawn: grey bars for what does not matter and a
/// ring around what to tap. A picture, so it neither grows with the text nor
/// speaks.
class _Sketch extends StatelessWidget {
  const _Sketch(this.step);

  final WayStep step;

  static const Size size = Size(112, 100);

  @override
  Widget build(BuildContext context) {
    final label = step.label;
    return ExcludeSemantics(
      child: MediaQuery.withNoTextScaling(
        child: Container(
          width: size.width,
          height: size.height,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: context.colors.surface,
            borderRadius: WeftRadius.allMd,
            border: Border.all(color: context.colors.outlineVariant),
          ),
          padding: const EdgeInsets.all(WeftSpace.sm),
          child: switch (step.sketch) {
            WaySketch.menu => const _Corner(
              mark: _Ring(round: true, child: Icon(Icons.more_vert, size: 20)),
            ),
            WaySketch.profile => _Corner(
              atStart: true,
              mark: const _Ring(
                round: true,
                child: Icon(Icons.person_rounded, size: 18),
              ),
              label: label,
            ),
            WaySketch.tab => const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Bar(76),
                _Bar(60),
                Spacer(),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _Dot(),
                    _Dot(),
                    _Dot(),
                    _Ring(
                      round: true,
                      child: Icon(Icons.settings_rounded, size: 18),
                    ),
                  ],
                ),
              ],
            ),
            WaySketch.row => Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [const _Bar(64), _Label(label ?? ''), const _Bar(64)],
            ),
            WaySketch.devices || WaySketch.code => Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                Icon(
                  step.sketch == WaySketch.code
                      ? Icons.qr_code_2_rounded
                      : Icons.devices_rounded,
                  size: 32,
                  color: context.colors.primary,
                ),
                _Label(label ?? ''),
              ],
            ),
          },
        ),
      ),
    );
  }
}

/// The top of a list with something to tap in its corner.
class _Corner extends StatelessWidget {
  const _Corner({required this.mark, this.atStart = false, this.label});

  final Widget mark;
  final bool atStart;
  final String? label;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: atStart ? [mark, const _Bar(44)] : [const _Bar(44), mark],
      ),
      if (label case final label?) ...[
        const _Bar(76),
        _Label(label),
      ] else ...const [_Bar(84), _Bar(84), _Bar(84)],
    ],
  );
}

class _Bar extends StatelessWidget {
  const _Bar(this.width);

  final double width;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: 8,
    margin: const EdgeInsets.symmetric(vertical: 3),
    decoration: BoxDecoration(
      color: context.colors.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(4),
    ),
  );
}

class _Dot extends StatelessWidget {
  const _Dot();

  @override
  Widget build(BuildContext context) => Container(
    width: 14,
    height: 14,
    decoration: BoxDecoration(
      color: context.colors.surfaceContainerHighest,
      shape: BoxShape.circle,
    ),
  );
}

/// The ring that says "here".
class _Ring extends StatelessWidget {
  const _Ring({required this.child, this.round = false});

  final Widget child;
  final bool round;

  @override
  Widget build(BuildContext context) => Container(
    padding: round
        ? const EdgeInsets.all(3)
        : const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
    decoration: BoxDecoration(
      border: Border.all(color: context.colors.tertiary, width: 2.5),
      borderRadius: BorderRadius.circular(round ? 20 : 10),
    ),
    child: child,
  );
}

class _Label extends StatelessWidget {
  const _Label(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => _Ring(
    child: Text(
      text,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: context.text.labelSmall?.copyWith(
        color: context.colors.onSurface,
        fontWeight: FontWeight.w600,
        fontSize: 10.5,
        height: 1.2,
        letterSpacing: 0,
      ),
    ),
  );
}
