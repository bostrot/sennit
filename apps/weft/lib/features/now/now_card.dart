import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/now_ai_providers.dart';
import '../../app/providers.dart';
import '../../services/now/now_context.dart';
import 'now_help.dart';

/// The card in front, on the edges of the ones behind it. A new one takes its
/// place as the old one leaves to the side.
class NowDeck extends StatelessWidget {
  const NowDeck({super.key, required this.behind, required this.child});

  /// How many more there are. Two at most are drawn.
  final int behind;

  /// The card in front, keyed by what it is about.
  final Widget child;

  static const double _peek = 9;

  @override
  Widget build(BuildContext context) {
    final leaves = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.lg + 2 * _peek,
        WeftSpace.lg,
        0,
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (var i = behind.clamp(0, 2); i > 0; i--)
            Positioned.fill(
              child: Transform.translate(
                offset: Offset(0, -_peek * i),
                child: Transform.scale(
                  scale: 1 - 0.05 * i,
                  alignment: Alignment.topCenter,
                  child: Opacity(
                    opacity: 1 - 0.25 * i,
                    child: const NowSurface(child: SizedBox.expand()),
                  ),
                ),
              ),
            ),
          AnimatedSwitcher(
            duration: context.motion.slow,
            switchInCurve: context.motion.standard,
            switchOutCurve: context.motion.standard.flipped,
            transitionBuilder: (card, animation) => card.key == child.key
                ? FadeTransition(opacity: animation, child: card)
                : SlideTransition(
                    position: Tween(
                      begin: Offset(1.2 * leaves, 0),
                      end: Offset.zero,
                    ).animate(animation),
                    child: RotationTransition(
                      turns: Tween(
                        begin: 0.025 * leaves,
                        end: 0.0,
                      ).animate(animation),
                      child: card,
                    ),
                  ),
            // The new card has the place and its own height from the start, and
            // is under the one leaving, which can no longer be touched.
            layoutBuilder: (current, leaving) => Stack(
              clipBehavior: Clip.none,
              children: [
                if (current != null)
                  SizedBox(width: double.infinity, child: current),
                for (final card in leaving)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(child: ExcludeSemantics(child: card)),
                  ),
              ],
            ),
            child: child,
          ),
        ],
      ),
    );
  }
}

/// What a card of the start tab is drawn on.
class NowSurface extends StatelessWidget {
  const NowSurface({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.highContrastOf(context);
    final fill = context.colors.surfaceContainerLowest;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: WeftRadius.allXl,
        boxShadow: highContrast
            ? null
            : WeftShadow.medium(context.colors.shadow),
      ),
      child: Material(
        color: fill,
        shape: RoundedRectangleBorder(
          borderRadius: WeftRadius.allXl,
          side: BorderSide(
            color: highContrast
                ? context.colors.onSurface
                : context.colors.outlineVariant,
            width: highContrast ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: WeftGround(color: fill, child: child),
      ),
    );
  }
}

/// A small quiet button beside a name.
class NowPill extends StatelessWidget {
  const NowPill({
    super.key,
    required this.label,
    required this.onPressed,
    this.semanticLabel,
  });

  final String label;
  final VoidCallback onPressed;

  /// What a screen reader says, where [label] does not say who it is about.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final fill = context.colors.surfaceContainerHigh;
    return FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: fill,
        foregroundColor: WeftContrast.ensure(context.colors.primary, fill),
        padding: const EdgeInsets.symmetric(horizontal: WeftSpace.md),
        minimumSize: const Size(0, 34),
        tapTargetSize: MaterialTapTargetSize.padded,
        shape: const StadiumBorder(),
        textStyle: context.text.labelMedium?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      child: Text(label, semanticsLabel: semanticLabel),
    );
  }
}

/// Someone waiting: who, on which network, for how long, and what they said
/// last in big type.
class NowQuestionCard extends ConsumerWidget {
  const NowQuestionCard({
    super.key,
    required this.chat,
    required this.onOpen,
    required this.onAnswer,
    this.help = const NowHelp(NowHelpState.none),
    this.found,
    required this.onPick,
    required this.onSuggest,
  });

  final Chat chat;
  final VoidCallback onOpen;
  final VoidCallback onAnswer;

  /// The suggested answers, or where they stand.
  final NowHelp help;

  /// The user's own words from another chat. Given with the card or not at
  /// all: coming later it would push the buttons away.
  final NowFound? found;

  /// Puts a text into the chat's message field, unsent.
  final ValueChanged<String> onPick;

  /// Asks for suggestions where that waits for a tap.
  final VoidCallback onSuggest;

  /// Longer than this it is a letter, not a question, and set smaller.
  static const int _short = 120;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offered = help.state != NowHelpState.none;
    // Second to an answer that is already written.
    final second = help.replies.isNotEmpty;
    final message = chat.lastMessage!;
    final words = messageLine(context, message);
    final palette = context.palette;
    final chip = context.colors.surfaceContainerHigh;
    final open = NowPill(label: context.l10n.todoOpenChat, onPressed: onOpen);
    // In large text the name needs the whole width.
    final roomy = MediaQuery.textScalerOf(context).scale(10) <= 13;
    return NowSurface(
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 236),
        child: Padding(
          padding: const EdgeInsets.all(WeftSpace.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      ExcludeSemantics(
                        child: WeftAvatar(
                          label: chat.title,
                          imageUrl: chat.avatarUrl,
                          imageHeaders: ref.watch(mediaHeadersProvider),
                          size: 44,
                          networks: [message.network],
                        ),
                      ),
                      const SizedBox(width: WeftSpace.md),
                      Expanded(
                        child: _Who(chat: chat, message: message),
                      ),
                      if (roomy) ...[const SizedBox(width: WeftSpace.sm), open],
                    ],
                  ),
                  if (!roomy)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: open,
                    ),
                  const SizedBox(height: WeftSpace.md),
                  Text(
                    words,
                    maxLines: 7,
                    overflow: TextOverflow.ellipsis,
                    textDirection: textDirectionOf(words),
                    style:
                        (words.length > _short
                                ? context.text.titleMedium
                                : context.text.titleLarge)
                            ?.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                              height: 1.2,
                            ),
                  ),
                  if (found case final found?)
                    NowFoundStrip(
                      found: found,
                      onUse: () => onPick(found.text),
                    ),
                  if (offered) ...[
                    const SizedBox(height: WeftSpace.lg),
                    NowAnswers(
                      help: help,
                      onPick: onPick,
                      onSuggest: onSuggest,
                    ),
                  ],
                ],
              ),
              Padding(
                padding: EdgeInsets.only(
                  top: offered ? WeftSpace.sm : WeftSpace.lg,
                ),
                child: FilledButton(
                  onPressed: onAnswer,
                  style: FilledButton.styleFrom(
                    backgroundColor: second ? chip : palette.ownBubble,
                    foregroundColor: second
                        ? WeftContrast.ensure(context.colors.onSurface, chip)
                        : palette.ownBubbleText,
                    minimumSize: const Size.fromHeight(kWeftMinTapTarget),
                    shape: const StadiumBorder(),
                  ),
                  child: Text(context.l10n.messageActionReply),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The name, the network for a screen reader, and how long they have waited.
class _Who extends ConsumerStatefulWidget {
  const _Who({required this.chat, required this.message});

  final Chat chat;
  final WeftMessage message;

  @override
  ConsumerState<_Who> createState() => _WhoState();
}

class _WhoState extends ConsumerState<_Who> {
  /// Moves "waiting 20 min" on.
  late final Timer _minute = Timer.periodic(
    const Duration(minutes: 1),
    (_) => setState(() {}),
  );

  @override
  void initState() {
    super.initState();
    _minute;
  }

  @override
  void dispose() {
    _minute.cancel();
    super.dispose();
  }

  String _waiting(AppL10n l10n, Duration since) {
    if (since.inHours < 1) {
      return l10n.nowWaitingMinutes(since.inMinutes < 1 ? 1 : since.inMinutes);
    }
    return since.inDays < 1
        ? l10n.nowWaitingHours(since.inHours)
        : l10n.nowWaitingDays(since.inDays);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final chat = widget.chat;
    final message = widget.message;
    final waiting = _waiting(
      l10n,
      ref.watch(clockProvider)().difference(message.timestamp),
    );
    final line = chat.isGroup
        ? l10n.nowGroupWaiting(message.senderName, waiting)
        : waiting;
    return Semantics(
      label: semanticsSentence([chat.title, message.network.label, line]),
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            chat.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textDirection: textDirectionOf(chat.title),
            style: context.text.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          Text(
            line,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// Nobody left: the end of the round, not an empty page.
class NowCalmCard extends StatelessWidget {
  const NowCalmCard({super.key, required this.later});

  /// How many were put off and come back.
  final int later;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final quiet = context.text.bodyMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    return NowSurface(
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 236),
        child: Padding(
          padding: const EdgeInsets.all(WeftSpace.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ExcludeSemantics(
                child: Icon(
                  Icons.wb_sunny_rounded,
                  size: 44,
                  color: context.todoColors.medium.strong,
                ),
              ),
              const SizedBox(height: WeftSpace.md),
              Text(
                l10n.nowCalmTitle,
                textAlign: TextAlign.center,
                style: context.text.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: WeftSpace.xs),
              Text(l10n.nowCalmBody, textAlign: TextAlign.center, style: quiet),
              if (later > 0) ...[
                const SizedBox(height: WeftSpace.sm),
                Text(
                  l10n.nowCalmLater(later),
                  textAlign: TextAlign.center,
                  style: quiet,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
