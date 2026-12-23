import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/settings.dart';

/// The designs on offer, each with a small picture of itself in the accent and
/// brightness in use. A tap applies one at once.
class DesignPicker extends ConsumerWidget {
  const DesignPicker({super.key, this.designs});

  /// What to offer, for the tests. Null for every finished design.
  final List<WeftDesign>? designs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    final designs = this.designs ?? WeftDesign.offered;
    // Narrower than this a name breaks inside a word, sooner in large text.
    final least = MediaQuery.textScalerOf(context).scale(96);
    return LayoutBuilder(
      builder: (context, box) {
        const gap = WeftSpace.md;
        final fit = ((box.maxWidth + gap) / (least + gap)).floor();
        // Four in a row or two by two, never three and an orphan.
        final columns = fit >= designs.length
            ? designs.length
            : fit >= 2
            ? 2
            : 1;
        final width = (box.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final design in designs)
              SizedBox(
                width: width,
                child: _DesignCard(
                  design: design,
                  appearance: appearance,
                  selected: design == appearance.design,
                  onTap: () =>
                      ref.read(appearanceProvider.notifier).setDesign(design),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// [design]'s name and what it is like, as the picker says them.
({String name, String hint}) designWords(AppL10n l10n, WeftDesign design) =>
    switch (design) {
      WeftDesign.current => (
        name: l10n.designClassic,
        hint: l10n.designClassicHint,
      ),
      WeftDesign.clean => (name: l10n.designClean, hint: l10n.designCleanHint),
      WeftDesign.bold => (name: l10n.designBold, hint: l10n.designBoldHint),
      WeftDesign.now => (name: l10n.designNow, hint: l10n.designNowHint),
    };

class _DesignCard extends StatelessWidget {
  const _DesignCard({
    required this.design,
    required this.appearance,
    required this.selected,
    required this.onTap,
  });

  final WeftDesign design;
  final WeftAppearance appearance;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final words = designWords(context.l10n, design);
    return WeftFocusable(
      selected: selected,
      label: semanticsSentence([words.name, words.hint]),
      onTap: onTap,
      borderRadius: WeftRadius.allLg,
      child: AnimatedContainer(
        duration: context.motion.fast,
        padding: const EdgeInsets.all(WeftSpace.sm),
        decoration: BoxDecoration(
          color: context.colors.surfaceContainerLow,
          borderRadius: WeftRadius.allLg,
          border: Border.all(
            color: selected
                ? context.colors.primary
                : context.colors.outlineVariant,
            width: 2,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: WeftRadius.allMd,
              child: SizedBox(
                height: 124,
                width: double.infinity,
                child: WeftDesignPreview(
                  design: design,
                  seed: appearance.seed,
                  brightness: Theme.of(context).brightness,
                  amoled: appearance.mode == WeftThemeMode.amoled,
                  highContrast: MediaQuery.highContrastOf(context),
                ),
              ),
            ),
            const SizedBox(height: WeftSpace.sm),
            Row(
              children: [
                Expanded(
                  child: Text(
                    words.name,
                    style: context.text.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (selected)
                  Icon(
                    Icons.check_circle_rounded,
                    size: 18,
                    color: context.colors.primary,
                  ),
              ],
            ),
            Text(
              words.hint,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
