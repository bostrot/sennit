import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/now_ai_providers.dart';
import '../../services/now/now_context.dart';

/// Two suggested answers on the card in front, or what stands there until
/// they come. As high with them as without: the button under it must not move
/// away from a finger on its way.
class NowAnswers extends StatelessWidget {
  const NowAnswers({
    super.key,
    required this.help,
    required this.onPick,
    required this.onSuggest,
  });

  final NowHelp help;
  final ValueChanged<String> onPick;
  final VoidCallback onSuggest;

  static const double _gap = WeftSpace.sm;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // Room for two lines of a long answer.
    final row = (MediaQuery.textScalerOf(context).scale(40) + 10).clamp(
      kWeftMinTapTarget,
      double.infinity,
    );
    final palette = context.palette;
    final quiet = context.colors.surfaceContainerHigh;
    final replies = help.replies.take(2).toList();

    Widget answer(int index) {
      final fill = index == 0 ? palette.ownBubble : quiet;
      final ink = index == 0
          ? palette.ownBubbleText
          : WeftContrast.ensure(context.colors.onSurface, fill);
      return SizedBox(
        height: row,
        width: double.infinity,
        child: FilledButton(
          onPressed: () => onPick(replies[index]),
          style: FilledButton.styleFrom(
            backgroundColor: fill,
            foregroundColor: ink,
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
          ),
          child: Text(
            replies[index],
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            textDirection: textDirectionOf(replies[index]),
          ),
        ),
      );
    }

    return SizedBox(
      height: row * 2 + _gap,
      child: AnimatedSwitcher(
        duration: context.motion.normal,
        child: KeyedSubtree(
          key: ValueKey((help.state, replies.length)),
          child: switch (help.state) {
            NowHelpState.onTap => Center(
              child: TextButton.icon(
                onPressed: onSuggest,
                icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                label: Text(l10n.nowSuggest, textAlign: TextAlign.center),
              ),
            ),
            NowHelpState.thinking => Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.auto_awesome_rounded,
                    size: 18,
                    color: context.colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: WeftSpace.sm),
                  Flexible(
                    child: Text(
                      l10n.nowThinking,
                      style: context.text.bodyMedium?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            NowHelpState.done when replies.isNotEmpty => Semantics(
              container: true,
              explicitChildNodes: true,
              label: l10n.aiReplySuggestionsLabel,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  answer(0),
                  if (replies.length > 1) ...[
                    const SizedBox(height: _gap),
                    answer(1),
                  ],
                ],
              ),
            ),
            _ => const SizedBox.expand(),
          },
        ),
      ),
    );
  }
}

/// What the user already told the same person, in their words and with its
/// source. A choice of its own, never part of a suggested answer.
class NowFoundStrip extends StatelessWidget {
  const NowFoundStrip({super.key, required this.found, required this.onUse});

  final NowFound found;
  final VoidCallback onUse;

  @override
  Widget build(BuildContext context) {
    // Paler than an answer: it is something to know first.
    final fill = Color.alphaBlend(
      context.colors.primary.withValues(alpha: 0.14),
      context.colors.surfaceContainerLowest,
    );
    final ink = WeftContrast.ensure(context.colors.onSurface, fill);
    return Padding(
      padding: const EdgeInsets.only(top: WeftSpace.md),
      child: Semantics(
        button: true,
        onTapHint: context.l10n.nowFoundUse,
        child: Material(
          color: fill,
          borderRadius: WeftRadius.allMd,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onUse,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: kWeftMinTapTarget),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: WeftSpace.md,
                  vertical: WeftSpace.sm,
                ),
                child: Row(
                  children: [
                    Icon(Icons.history_rounded, size: 18, color: ink),
                    const SizedBox(width: WeftSpace.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.l10n.nowFound(
                              found.chatTitle,
                              DateFormat.MMMd().format(found.at.toLocal()),
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.bodySmall?.copyWith(color: ink),
                          ),
                          Text(
                            found.text,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            textDirection: textDirectionOf(found.text),
                            style: context.text.bodyMedium?.copyWith(
                              color: ink,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One line about each busy group, or the offer to have them.
class NowGoodToKnow extends StatelessWidget {
  const NowGoodToKnow({
    super.key,
    required this.assist,
    required this.onOpen,
    required this.onAnswer,
  });

  final NowAssist assist;
  final ValueChanged<String> onOpen;

  /// The offer taken, or put away for good.
  final ValueChanged<bool> onAnswer;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final quiet = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.lg,
        WeftSpace.lg,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              l10n.nowGoodToKnow,
              style: context.text.titleSmall?.copyWith(
                color: context.colors.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          for (final (:chat, :summary) in assist.groups)
            Padding(
              padding: const EdgeInsets.only(top: WeftSpace.sm),
              child: Material(
                color: context.colors.surfaceContainerLowest,
                shape: RoundedRectangleBorder(
                  borderRadius: WeftRadius.allLg,
                  side: BorderSide(color: context.colors.outlineVariant),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: Icon(
                    Icons.auto_awesome_rounded,
                    size: 20,
                    color: context.colors.primary,
                  ),
                  title: Text(
                    l10n.nowGroupMessages(chat.title, chat.unreadCount),
                    style: context.text.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  subtitle: Text(
                    summary,
                    textDirection: textDirectionOf(summary),
                    style: quiet,
                  ),
                  onTap: () => onOpen(chat.id),
                ),
              ),
            ),
          if (assist.offer)
            Row(
              children: [
                Expanded(child: Text(l10n.nowKnowOffer, style: quiet)),
                TextButton(
                  onPressed: () => onAnswer(true),
                  child: Text(l10n.nowKnowTurnOn),
                ),
                IconButton(
                  onPressed: () => onAnswer(false),
                  tooltip: l10n.commonClose,
                  icon: const Icon(Icons.close_rounded, size: 18),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
