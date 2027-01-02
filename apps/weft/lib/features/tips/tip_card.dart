import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart' show showWeftMessage;
import '../../app/attention_providers.dart';
import '../../app/localisation.dart';
import '../../app/settings_paths.dart';
import '../../app/praise.dart';
import '../../app/pro_badge.dart';
import '../../app/tip_providers.dart';
import '../../services/tips/attention.dart';
import '../../services/tips/tip.dart';
import 'tip_actions.dart';
import 'tip_picture.dart';
import 'tip_words.dart';

/// The card for [card], in the one place the chat list has for notes.
Widget attentionCardFor(AttentionCard card) {
  if (card.kind == AttentionKind.star) return const StarCard();
  final tip = Tip.byName(card.tip);
  return tip == null ? const SizedBox.shrink() : TipCard(tip);
}

/// A feature not used yet, with one thing to do about it.
class TipCard extends ConsumerWidget {
  const TipCard(this.tip, {super.key});

  final Tip tip;

  static const actionKey = ValueKey('tip-action');
  static const laterKey = ValueKey('tip-later');
  static const stopKey = ValueKey('tip-stop');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final words = tipWords(context, ref, tip);
    final costsPro = ref.watch(
      tipCasesProvider.select((cases) => cases[tip]?.costsPro ?? false),
    );
    final attention = ref.read(attentionProvider.notifier);
    final l10n = context.l10n;

    void act() {
      if (tip.oneTap) {
        // Answered first: the switch alone would take the card away as one
        // that is not true any more.
        attention.follow();
        switchTip(ref, tip, on: true);
        showWeftMessage(context, l10n.tipTurnedOn);
        return;
      }
      openTipPage(context, ref, tip, costsPro: costsPro);
      attention.follow();
    }

    return TipCardFrame(
      hue: tipLook(tip).hue,
      picture: (size, tone) => TipPicture(tip, size: size, tone: tone),
      title: words.title,
      body: words.body,
      pro: costsPro,
      action: (label: words.action, key: actionKey, onTap: act),
      quiet: [
        (label: l10n.commonNotNow, key: laterKey, onTap: attention.dismiss),
        (
          label: l10n.tipNoMore,
          key: stopKey,
          onTap: () {
            attention.stopTips();
            showWeftMessage(
              context,
              l10n.tipNoMoreDone(SettingsPaths.discover(l10n)),
            );
          },
        ),
      ],
    );
  }
}

/// The note about the star: the same card with one quiet answer.
class StarCard extends ConsumerWidget {
  const StarCard({super.key});

  static const Color hue = Color(0xFFD9A100);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    return TipCardFrame(
      hue: hue,
      picture: (size, tone) =>
          Icon(Icons.star_rounded, size: size, color: tone.strong),
      title: l10n.starNoteTitle,
      body: l10n.starNoteBody,
      action: (
        label: l10n.starNoteAction,
        key: TipCard.actionKey,
        onTap: () => unawaited(openPraisePage(context, ref)),
      ),
      quiet: [
        (
          label: l10n.starNoteDecline,
          key: TipCard.laterKey,
          onTap: ref.read(attentionProvider.notifier).dismiss,
        ),
      ],
    );
  }
}

typedef TipCardButton = ({String label, Key key, VoidCallback onTap});

class TipCardFrame extends StatelessWidget {
  const TipCardFrame({
    super.key,
    required this.hue,
    required this.picture,
    required this.title,
    required this.body,
    required this.action,
    required this.quiet,
    this.pro = false,
  });

  final Color hue;
  final Widget Function(double size, WeftTodoTone tone) picture;
  final String title;
  final String body;
  final TipCardButton action;
  final List<TipCardButton> quiet;
  final bool pro;

  @override
  Widget build(BuildContext context) {
    final form = context.design.suggestion.form;
    final loud = form == WeftSuggestionForm.large;
    final tone = loud ? loudTone(context) : cardTone(context, hue);
    final large = MediaQuery.textScalerOf(context).scale(10) > 13;
    final button = FilledButton.styleFrom(
      backgroundColor: tone.strong,
      foregroundColor: tone.onStrong,
      minimumSize: const Size(0, 40),
      padding: const EdgeInsets.symmetric(horizontal: WeftSpace.md),
      tapTargetSize: MaterialTapTargetSize.padded,
    );
    final text = TextButton.styleFrom(
      foregroundColor: tone.mutedInk,
      padding: const EdgeInsets.symmetric(horizontal: WeftSpace.xs),
      minimumSize: const Size(48, 40),
      tapTargetSize: MaterialTapTargetSize.padded,
    );
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (pro) ...[
          ProBadge(on: loud ? tone : null),
          const SizedBox(height: WeftSpace.xs),
        ],
        Semantics(
          header: true,
          child: Text(
            title,
            style:
                (loud ? context.text.headlineSmall : context.text.titleMedium)
                    ?.copyWith(
                      color: tone.ink,
                      fontWeight: loud ? FontWeight.w800 : FontWeight.w700,
                      height: loud ? 1.1 : null,
                    ),
          ),
        ),
        const SizedBox(height: WeftSpace.xxs),
        Text(
          body,
          style: context.text.bodyMedium?.copyWith(color: tone.mutedInk),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.md,
        vertical: WeftSpace.sm,
      ),
      child: Align(
        alignment: AlignmentDirectional.topStart,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Container(
            decoration: BoxDecoration(
              color: tone.card,
              borderRadius: context.design.suggestion.radius,
              border: tone.outline == Colors.transparent
                  ? null
                  : Border.all(color: tone.outline, width: 2),
            ),
            padding: const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.lg,
              WeftSpace.md,
              WeftSpace.md,
              WeftSpace.xs,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (large) ...[
                  picture(64, tone),
                  words,
                ] else
                  LayoutBuilder(
                    builder: (context, box) => Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: words),
                        const SizedBox(width: WeftSpace.sm),
                        picture(box.maxWidth < 240 ? 56 : 80, tone),
                      ],
                    ),
                  ),
                const SizedBox(height: WeftSpace.xs),
                Wrap(
                  spacing: WeftSpace.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton(
                      key: action.key,
                      style: button,
                      onPressed: action.onTap,
                      child: Text(action.label),
                    ),
                    for (final answer in quiet)
                      TextButton(
                        key: answer.key,
                        style: text,
                        onPressed: answer.onTap,
                        child: Text(answer.label),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
