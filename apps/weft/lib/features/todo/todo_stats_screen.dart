import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart' show showWeftMessage;
import '../../app/localisation.dart';
import '../../app/stores.dart' show storesProvider;
import '../../app/todo_gamification_providers.dart';
import '../../services/analytics/usage_stats.dart' show kUsageStatsDomain;
import '../../services/todo/todo_board.dart';
import '../../services/todo/todo_stats.dart';
import 'board/board_badges.dart';
import 'board/board_chart.dart';
import 'board/board_cheer.dart';
import 'board/board_deck.dart';
import 'board/board_look.dart';
import 'board/board_places.dart';
import 'board/board_totals.dart';
import 'board/board_week.dart';
import 'todo_screen.dart' show TodoSettingsSheet;

/// What the to-do list adds up to: the week against its goal, the streak and
/// the level, the leaderboard or the user's own best weeks, a chart, badges
/// and the totals.
///
/// Everything but the contacts' points is worked out on the device from the
/// completion log; nothing here is sent anywhere. How each part is drawn is
/// the design's, see [WeftBoardForm]; what it says is the same in all.
class TodoStatsScreen extends ConsumerStatefulWidget {
  const TodoStatsScreen({super.key});

  @override
  ConsumerState<TodoStatsScreen> createState() => _TodoStatsScreenState();
}

class _TodoStatsScreenState extends ConsumerState<TodoStatsScreen> {
  /// As wide as the page gets, like the to-do list.
  static const double _maxWidth = 720;

  final _scroll = ScrollController();
  final _page = GlobalKey();
  final _standing = GlobalKey();

  /// Whether the user's place has been scrolled out of view.
  final _away = ValueNotifier<bool>(false);

  /// What there is to cheer for, and what it was cheered with.
  (TodoCheerKind, TodoSeen)? _cheer;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_look);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _away.dispose();
    super.dispose();
  }

  void _look() {
    final place = _standing.currentContext?.findRenderObject();
    final page = _page.currentContext?.findRenderObject();
    if (place is! RenderBox || page is! RenderBox) {
      _away.value = false;
      return;
    }
    final top = place.localToGlobal(Offset.zero, ancestor: page).dy;
    _away.value = top + place.size.height < 24 || top > page.size.height - 48;
  }

  /// Compares what is shown with what was shown last time.
  void _notice(TodoStats stats, int? place) {
    if (!mounted) return;
    final settings = ref.read(storesProvider).settings;
    const key = TodoGamificationSettings.seen;
    final now = TodoSeen(
      week: weekStart(stats.now),
      goal: stats.weeklyGoalReached,
      level: stats.level.level,
      place: place,
    );
    final before = TodoSeen.fromJson(settings.getJson(key));
    if (now == before) return;
    settings.setJson(key, now.toJson());
    final kind = now.since(before);
    if (kind != null) setState(() => _cheer = (kind, now));
  }

  Future<void> _confirmClear() async {
    final l10n = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.todoStatsClear),
        content: Text(l10n.todoStatsClearConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.todoStatsClearAction),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    clearTodoStats(ref);
    setState(() => _cheer = null);
    showWeftMessage(context, l10n.todoStatsCleared);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final stats = ref.watch(todoStatsProvider);
    final share = ref.watch(todoGamificationProvider).share;
    final loaded = !share || ref.watch(todoLeaderboardProvider).hasValue;
    final people = BoardPeople.watch(context, ref);
    final shared = people.standing != null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (loaded) _notice(stats, people.standing?.place);
      if (mounted) _look();
    });

    final deck = context.design.board == WeftBoardForm.deck;
    final cheer = _cheer;
    final sections = [
      if (cheer != null)
        BoardCheer(key: ValueKey(cheer), kind: cheer.$1, seen: cheer.$2),
      BoardSummary(stats: stats),
      if (deck)
        KeyedSubtree(
          key: shared ? _standing : null,
          child: BoardDeck(stats: stats, people: people),
        )
      else
        BoardStreakAndLevel(stats: stats),
      if (shared)
        _Leaderboard(people: people, standingKey: deck ? null : _standing)
      else ...[
        _BestWeeks(stats: stats),
        _Together(share: share),
      ],
      if (!stats.isEmpty) BoardChart(stats: stats),
      BoardBadges(badges: stats.badges),
      if (!stats.isEmpty) ...[
        BoardTotals(stats: stats),
        BoardByChat(stats: stats),
      ],
    ];
    final gap = context.design.board == WeftBoardForm.steps
        ? WeftSpace.md
        : WeftSpace.lg;

    return Scaffold(
      appBar: WeftAppBar(
        title: Text(l10n.todoStatsTitle),
        actions: [
          if (!stats.isEmpty)
            IconButton(
              key: const ValueKey('todo-stats-clear'),
              tooltip: l10n.todoStatsClear,
              icon: const Icon(Icons.restart_alt_rounded),
              onPressed: _confirmClear,
            ),
        ],
      ),
      body: Stack(
        key: _page,
        fit: StackFit.expand,
        children: [
          LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              controller: _scroll,
              // A tablet gets a column by its margins, so the whole width
              // still scrolls.
              padding: EdgeInsetsDirectional.fromSTEB(
                math.max(WeftSpace.lg, (constraints.maxWidth - _maxWidth) / 2),
                WeftSpace.sm,
                math.max(WeftSpace.lg, (constraints.maxWidth - _maxWidth) / 2),
                // Room for the user's place under the last section.
                (shared ? WeftSpace.fabClearance : WeftSpace.xl) +
                    MediaQuery.paddingOf(context).bottom,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: gap,
                children: sections,
              ),
            ),
          ),
          if (shared)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: ValueListenableBuilder(
                valueListenable: _away,
                builder: (context, away, _) => _PlaceBar(
                  people: people,
                  shown: away,
                  onTap: () {
                    final place = _standing.currentContext;
                    if (place == null) return;
                    unawaited(
                      Scrollable.ensureVisible(
                        place,
                        alignment: 0.1,
                        duration: context.motion.slow,
                        curve: context.motion.standard,
                      ),
                    );
                  },
                ),
              ),
            ),
          if (cheer != null)
            Positioned.fill(child: BoardConfetti(key: ValueKey(cheer))),
        ],
      ),
    );
  }
}

/// The contacts who share their points, with the user among them.
class _Leaderboard extends StatelessWidget {
  const _Leaderboard({required this.people, required this.standingKey});

  final BoardPeople people;

  /// Of the line with the user's place, or null where the deck has it.
  final GlobalKey? standingKey;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final entries = people.entries;
    // Without points there is nobody to put on a podium.
    final podium =
        context.design.board != WeftBoardForm.deck && entries.first.points > 0;
    // Rows from the first one that is not up there.
    final onPodium = entries.take(3).where((e) => e.place != null).length;
    final from = podium ? onPodium : 0;
    final standing = standingKey;
    final parts = [
      if (standing != null) BoardStanding(key: standing, people: people),
      if (podium) BoardPodium(entries: entries),
      if (from < entries.length) BoardRows(entries: entries, from: from),
    ];
    return _Board(
      key: const ValueKey('todo-leaderboard'),
      title: l10n.todoLeaderboardTitle,
      note: l10n.todoWeekThis,
      children: parts,
    );
  }
}

/// The user's own podium: this week against the best ones before.
class _BestWeeks extends StatelessWidget {
  const _BestWeeks({required this.stats});

  final TodoStats stats;

  @override
  Widget build(BuildContext context) {
    final weeks = boardWeeks(context, stats);
    // The deck says it already, and without a week there are no rows.
    final deck = context.design.board == WeftBoardForm.deck;
    if (deck && weeks.isEmpty) return const SizedBox.shrink();
    final tone = boardTone(context, BoardHue.plain);
    return _Board(
      key: const ValueKey('todo-best-weeks'),
      title: context.l10n.todoBestWeeks,
      children: [
        BoardPodium(entries: weeks),
        if (!deck)
          Text(
            boardRecord(context.l10n, stats),
            style: context.text.bodyMedium?.copyWith(color: tone.ink),
          ),
        // The chart says it once there is one.
        if (stats.isEmpty)
          Text(
            context.l10n.todoPointsRule,
            style: context.text.bodySmall?.copyWith(color: tone.mutedInk),
          ),
      ],
    );
  }
}

/// The frame of a podium: a sheet, or the page itself where the places are
/// blocks of their own.
class _Board extends StatelessWidget {
  const _Board({
    super.key,
    required this.title,
    this.note,
    required this.children,
  });

  final String title;

  /// Beside the title.
  final String? note;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    Widget content(BuildContext context, WeftTodoTone tone) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: WeftSpace.md,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: WeftSpace.md,
          children: [
            BoardHeading(title, ink: tone.ink),
            if (note case final note?)
              Text(
                note,
                style: context.text.labelMedium?.copyWith(color: tone.mutedInk),
              ),
          ],
        ),
        ...children,
      ],
    );
    if (context.design.board != WeftBoardForm.blocks) {
      return BoardPanel(builder: content);
    }
    return Padding(
      padding: const EdgeInsets.only(top: WeftSpace.sm),
      child: content(context, boardTone(context, BoardHue.plain)),
    );
  }
}

/// With nobody else on the board: how that could change, without asking
/// twice.
class _Together extends StatelessWidget {
  const _Together({required this.share});

  /// Whether the user shares and only waits for others.
  final bool share;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return BoardPanel(
      key: ValueKey(share ? 'todo-leaderboard' : 'todo-leaderboard-off'),
      hue: BoardHue.leaf,
      title: l10n.todoLeaderboardTitle,
      builder: (context, tone) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            share ? l10n.todoLeaderboardEmpty : l10n.todoLeaderboardOff,
            style: context.text.bodyMedium?.copyWith(color: tone.ink),
          ),
          const SizedBox(height: WeftSpace.md),
          Builder(
            builder: (context) => FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: tone.strong,
                foregroundColor: tone.onStrong,
                minimumSize: const Size(0, kWeftMinTapTarget),
                shape: const StadiumBorder(),
              ),
              onPressed: share
                  ? () => unawaited(_invite(context))
                  : () => unawaited(
                      showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        showDragHandle: true,
                        builder: (_) =>
                            const TodoSettingsSheet(toSharing: true),
                      ),
                    ),
              icon: Icon(
                share ? Icons.person_add_rounded : Icons.group_rounded,
                size: 20,
              ),
              label: Text(share ? l10n.todoInvite : l10n.todoSharingSettings),
            ),
          ),
        ],
      ),
    );
  }

  /// Hands a text to the system's share sheet; who gets it is up to the user.
  Future<void> _invite(BuildContext context) async {
    final box = context.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(
      ShareParams(
        text: context.l10n.todoInviteText('https://$kUsageStatsDomain'),
        // An iPad points its share sheet at something.
        sharePositionOrigin: box == null
            ? null
            : box.localToGlobal(Offset.zero) & box.size,
      ),
    );
  }
}

/// The user's place, at the bottom while the line with it is out of view. A
/// screen reader has that line, so this is for the eye only.
class _PlaceBar extends StatelessWidget {
  const _PlaceBar({
    required this.people,
    required this.shown,
    required this.onTap,
  });

  final BoardPeople people;
  final bool shown;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colors;
    final highContrast = MediaQuery.highContrastOf(context);
    final fill = highContrast ? scheme.surface : scheme.inverseSurface;
    final ink = highContrast ? scheme.onSurface : scheme.onInverseSurface;
    final place = people.standing!.place;
    return IgnorePointer(
      ignoring: !shown,
      child: ExcludeSemantics(
        child: AnimatedSlide(
          offset: shown ? Offset.zero : const Offset(0, 1.2),
          duration: context.motion.normal,
          curve: context.motion.standard,
          child: SafeArea(
            top: false,
            child: Center(
              heightFactor: 1,
              child: Padding(
                padding: const EdgeInsets.all(WeftSpace.md),
                child: Material(
                  key: const ValueKey('todo-place-bar'),
                  color: fill,
                  shape: StadiumBorder(
                    side: highContrast
                        ? BorderSide(color: ink, width: 1.5)
                        : BorderSide.none,
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: onTap,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: kWeftMinTapTarget,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: WeftSpace.lg,
                          vertical: WeftSpace.sm,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.emoji_events_rounded,
                              size: 20,
                              color: ink,
                            ),
                            const SizedBox(width: WeftSpace.sm),
                            Flexible(
                              child: Text(
                                [
                                  if (place != null)
                                    context.l10n.todoPlace(place),
                                  people.sentence(context),
                                ].join(' · '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: context.text.labelLarge?.copyWith(
                                  color: ink,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
