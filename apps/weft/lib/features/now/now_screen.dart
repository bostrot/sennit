import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/now_ai_providers.dart';
import '../../app/now_providers.dart';
import '../../app/providers.dart';
import '../../services/now/now_context.dart';
import '../../services/now/now_marks.dart';
import '../../services/now/now_queue.dart';
import 'now_card.dart';
import 'now_forgotten_screen.dart';
import 'now_help.dart';
import 'now_open.dart';

/// Who needs the user, one question at a time: how many are left, the one in
/// front on a large card, and what else can be said about it than an answer.
class NowScreen extends ConsumerWidget {
  const NowScreen({super.key});

  /// As wide as a question is comfortable to read; a tablet has the rest.
  static const double _maxWidth = 560;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final round = ref.watch(nowRoundProvider);
    return Scaffold(
      // A page of its own only where there is no bar with tabs, on a Mac.
      appBar: Navigator.of(context).canPop()
          ? WeftAppBar(title: Text(context.l10n.nowTitle))
          : null,
      body: SafeArea(
        // The list runs on to the edge.
        bottom: false,
        child: round == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: EdgeInsets.only(
                  bottom: WeftSpace.xl + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: _maxWidth),
                      child: _Round(round: round),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _Round extends ConsumerStatefulWidget {
  const _Round({required this.round});

  final NowRound round;

  @override
  ConsumerState<_Round> createState() => _RoundState();
}

class _RoundState extends ConsumerState<_Round> {
  /// How long a card waits for what the user told them before. The index on
  /// this device answers sooner; past this the card comes without.
  static const Duration _patience = Duration(milliseconds: 400);

  /// The card in view. The next one takes its place only once all that
  /// decides its height is known, so nothing on it moves under a finger.
  Chat? _shown;
  NowFound? _found;
  NowHelp _help = const NowHelp(NowHelpState.none);

  /// Runs for the card of [_awaited], once, however often this is rebuilt.
  Timer? _waiting;
  String? _awaited;
  String? _late;

  @override
  void dispose() {
    _waiting?.cancel();
    super.dispose();
  }

  /// Brings the card up to [front], if it may come yet.
  void _follow(Chat? front, NowHelp help) {
    final event = front?.lastMessage?.eventId;
    if (front == null) {
      _waiting?.cancel();
      _awaited = null;
      _shown = null;
      _found = null;
      return;
    }
    final lookup = ref.watch(nowFoundProvider(_about(front)));
    if (front.id == _shown?.id && event == _shown?.lastMessage?.eventId) {
      _shown = front;
      _help = help;
      // Taken back when it no longer holds: the chat is kept from AI
      // meanwhile, or whoever it was written to is not in it any more.
      if (lookup.hasValue && lookup.value != _found) _found = null;
      return;
    }
    if (lookup.isLoading && _late != event) {
      if (_awaited != event) {
        _waiting?.cancel();
        _awaited = event;
        _waiting = Timer(_patience, () => setState(() => _late = event));
      }
      return;
    }
    _waiting?.cancel();
    _awaited = null;
    _shown = front;
    _found = lookup.value;
    _help = help;
  }

  void _open(String chatId, {bool answer = false, String? text}) =>
      openFromNow(context, ref, chatId, answer: answer, text: text);

  void _mark(Chat chat, NowMarkKind kind) {
    final l10n = context.l10n;
    final later = nowLater(ref.read(clockProvider)());
    final putOff = kind == NowMarkKind.later;
    final undo = markOnNow(ref, chat, kind, until: putOff ? later.at : null);
    final time = clockFormat().format(later.at);
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          // Not one that stays: the next card is already there.
          persist: false,
          content: Text(
            !putOff
                ? l10n.nowPutAway
                : later.tomorrow
                ? l10n.nowBackTomorrow(time)
                : l10n.nowBackTonight(time),
          ),
          action: SnackBarAction(label: l10n.snoozeUndo, onPressed: undo),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final round = widget.round;
    final assist = ref.watch(nowAssistProvider);
    _follow(round.front, assist.help);
    final front = _shown;
    // The very first one is still being looked up.
    final coming = front == null && round.front != null;
    // Looked up while it waits its turn, so the next card comes with it.
    if (round.queue.waiting.elementAtOrNull(1) case final next?) {
      ref.watch(nowFoundProvider(_about(next)));
    }
    final quiet = TextButton.styleFrom(
      foregroundColor: context.colors.onSurfaceVariant,
      minimumSize: const Size(0, kWeftMinTapTarget),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(round: round),
        WeftDeck(
          behind: coming ? 0 : round.left - 1,
          child: coming
              ? const SizedBox(key: ValueKey('coming'), height: 236)
              : front == null
              ? NowCalmCard(
                  key: const ValueKey('calm'),
                  later: round.queue.later,
                )
              : NowQuestionCard(
                  key: ValueKey((front.id, front.lastMessage?.eventId)),
                  chat: front,
                  onOpen: () => _open(front.id),
                  onAnswer: () => _open(front.id, answer: true),
                  help: _help,
                  found: _found,
                  onPick: (text) => _open(front.id, answer: true, text: text),
                  onSuggest: () =>
                      ref.read(nowAssistProvider.notifier).suggest(front),
                ),
        ),
        if (front != null)
          Padding(
            padding: const EdgeInsets.only(top: WeftSpace.md),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: WeftSpace.sm,
              children: [
                TextButton.icon(
                  style: quiet,
                  onPressed: () => _mark(front, NowMarkKind.later),
                  icon: const Icon(Icons.nightlight_round, size: 18),
                  label: Text(
                    nowLater(ref.watch(clockProvider)()).tomorrow
                        ? l10n.nowTomorrow
                        : l10n.nowTonight,
                  ),
                ),
                TextButton.icon(
                  style: quiet,
                  onPressed: () => _mark(front, NowMarkKind.noAnswer),
                  icon: const Icon(Icons.check_rounded, size: 18),
                  label: Text(l10n.nowNoAnswer),
                ),
              ],
            ),
          ),
        const NowForgottenRow(),
        if (assist.groups.isNotEmpty || assist.offer)
          NowGoodToKnow(
            assist: assist,
            onOpen: (id) => _open(id),
            onAnswer: (on) => answerGoodToKnow(ref, on: on),
          ),
      ],
    );
  }

  static ({String chatId, String message}) _about(Chat chat) =>
      (chatId: chat.id, message: chat.lastMessage!.searchableText);
}

/// How many are left, how long that takes, and how far the user is.
class _Header extends StatelessWidget {
  const _Header({required this.round});

  final NowRound round;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final left = round.left;
    return WeftHeroCard(
      padding: const EdgeInsets.all(WeftSpace.lg),
      builder: (context, hero) => Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  // The card changes in place; this says so.
                  liveRegion: true,
                  child: Text(
                    left == 0 ? l10n.nowDoneTitle : l10n.nowPeopleNeedYou(left),
                    style: context.text.titleLarge?.copyWith(
                      color: hero.ink,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
                const SizedBox(height: WeftSpace.xs),
                Text(
                  left == 0
                      ? l10n.nowDoneBody
                      : l10n.nowAboutMinutes(nowMinutes(left)),
                  style: context.text.bodySmall?.copyWith(
                    color: hero.ink,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          if (round.total > 0) ...[
            const SizedBox(width: WeftSpace.md),
            _Ring(done: round.done.length, total: round.total),
          ],
        ],
      ),
    );
  }
}

class _Ring extends StatelessWidget {
  const _Ring({required this.done, required this.total});

  static const double _size = 48;

  final int done;
  final int total;

  @override
  Widget build(BuildContext context) {
    final colors = context.todoColors;
    return Semantics(
      container: true,
      label: context.l10n.nowProgressSemantics(done, total),
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: _size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            TweenAnimationBuilder<double>(
              tween: Tween(end: done / total),
              duration: context.motion.slow,
              curve: context.motion.standard,
              builder: (context, value, _) => CircularProgressIndicator(
                value: value,
                strokeWidth: 5,
                strokeAlign: BorderSide.strokeAlignInside,
                color: colors.heroRing,
                backgroundColor: colors.heroTrack,
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(WeftSpace.sm),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  context.l10n.nowProgress(done, total),
                  textScaler: TextScaler.noScaling,
                  style: context.text.labelMedium?.copyWith(
                    color: colors.onHero,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
