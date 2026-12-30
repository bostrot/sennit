import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart' show Chat;

import '../../../app/localisation.dart';
import '../../../app/own_picture.dart';
import '../../../app/providers.dart' show chatsProvider, mediaHeadersProvider;
import '../../../app/todo_gamification_providers.dart';
import '../../../services/todo/todo_board.dart';
import '../../../services/todo/todo_stats.dart';
import 'board_look.dart';

/// Someone, or one of the user's weeks, with a place.
@immutable
class BoardEntry {
  const BoardEntry({
    required this.name,
    required this.points,
    required this.place,
    required this.face,
    this.detail,
    this.own = false,
  });

  final String name;
  final int points;

  /// Null without points.
  final int? place;

  /// The picture, at a size.
  final Widget Function(BuildContext context, double size) face;

  /// The level and the streak.
  final String? detail;

  /// The user, or the week that is running.
  final bool own;
}

/// Everybody on the board, and where the user stands.
@immutable
class BoardPeople {
  const BoardPeople(this.entries, this.standing);

  final List<BoardEntry> entries;

  /// Null while there is nobody else.
  final TodoStanding? standing;

  /// The standing in a sentence.
  String sentence(BuildContext context) {
    final l10n = context.l10n;
    final standing = this.standing!;
    final other = standing.other;
    final name = other == null ? '' : context.boardName(entries[other].name);
    return switch (standing.kind) {
      TodoStandingKind.allZero => l10n.todoStandingZero,
      TodoStandingKind.ahead => l10n.todoStandingAhead(standing.gap, name),
      TodoStandingKind.levelInFront => l10n.todoStandingLevel(name),
      TodoStandingKind.behind => l10n.todoStandingBehind(standing.gap, name),
    };
  }

  static BoardPeople watch(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final rows = ref.watch(todoLeaderboardProvider).value ?? const [];
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final headers = ref.watch(mediaHeadersProvider);
    final picture = ref.watch(ownPictureProvider);
    final monday = weekStart(ref.watch(todoStatsProvider).now);
    final byRoom = {
      for (final chat in chats)
        for (final source in chat.sources) source.roomId: chat,
    };
    final points = [for (final r in rows) r.score.weekPointsFor(monday)];
    final places = todoPlaces(points);
    return BoardPeople([
      for (final (index, row) in rows.indexed)
        () {
          final chat = byRoom[row.roomId];
          final name = row.isSelf
              ? l10n.todoLeaderboardYou
              : chat?.title ?? row.userId ?? '';
          return BoardEntry(
            name: name,
            points: points[index],
            place: places[index],
            own: row.isSelf,
            detail: [
              l10n.todoStatsLevel(row.score.level),
              if (row.score.streak > 0) l10n.todoStreakInRow(row.score.streak),
            ].join(' · '),
            face: (context, size) => WeftAvatar(
              label: name,
              imageUrl: row.isSelf ? picture : chat?.avatarUrl,
              imageHeaders: row.isSelf ? null : headers,
              size: size,
              showNetworkBadge: false,
              semanticsLabel: '',
            ),
          );
        }(),
    ], TodoStanding.of(points, self: rows.indexWhere((r) => r.isSelf)));
  }
}

/// The user's own weeks as entries, the best first.
List<BoardEntry> boardWeeks(BuildContext context, TodoStats stats) {
  final format = DateFormat.MMMd(
    Localizations.localeOf(context).toLanguageTag(),
  );
  final weeks = stats.bestWeeks.take(3).toList();
  final places = todoPlaces([for (final w in weeks) w.points]);
  final current = weekStart(stats.now);
  return [
    for (final (index, week) in weeks.indexed)
      BoardEntry(
        name: week.start == current
            ? context.l10n.todoWeekThis
            : format.format(week.start),
        points: week.points,
        place: places[index],
        own: week.start == current,
        face: (context, size) => BoardMark(
          icon: week.start == current
              ? Icons.bolt_rounded
              : Icons.calendar_today_rounded,
          tone: boardTone(context, _placeHue(places[index])),
          size: size,
        ),
      ),
  ];
}

BoardHue _placeHue(int? place) => switch (place) {
  1 => BoardHue.sun,
  2 => BoardHue.leaf,
  3 => BoardHue.coral,
  _ => BoardHue.plain,
};

/// The first three of [entries], the first in the middle. A place nobody has
/// is drawn free.
class BoardPodium extends StatelessWidget {
  const BoardPodium({super.key, required this.entries});

  final List<BoardEntry> entries;

  @override
  Widget build(BuildContext context) {
    final form = context.design.board;
    if (form == WeftBoardForm.deck) {
      return Column(
        children: [
          for (final (index, entry) in entries.take(3).indexed)
            BoardRow(entry: entry, index: index),
        ],
      );
    }
    final most = entries.isEmpty ? 0 : entries.first.points;
    Widget spot(int index) {
      final entry = entries.elementAtOrNull(index);
      // Nobody stands on a place without points.
      final taken = entry != null && entry.place != null ? entry : null;
      return Expanded(
        child: Semantics(
          container: true,
          // By place, not from left to right.
          sortKey: OrdinalSortKey(index.toDouble()),
          label: taken == null
              ? null
              : semanticsSentence([
                  context.l10n.todoPlace(taken.place!),
                  taken.name,
                  context.l10n.todoPoints(taken.points),
                ]),
          excludeSemantics: true,
          child: BoardGrow(
            index: 2 - index,
            curve: Curves.easeOutBack,
            builder: (context, share) => switch (form) {
              WeftBoardForm.blocks => _Block(index, taken, share),
              WeftBoardForm.rings => _Ringed(index, taken, share, most: most),
              _ => _Step(index, taken, share),
            },
          ),
        ),
      );
    }

    final gap = SizedBox(
      width: form == WeftBoardForm.steps ? WeftSpace.xs : WeftSpace.sm,
    );
    return Row(
      key: const ValueKey('todo-podium'),
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [spot(1), gap, spot(0), gap, spot(2)],
    );
  }
}

/// The place [entry] is drawn on: its own, or the free one at [index].
int _drawn(int index, BoardEntry? entry) => entry?.place ?? index + 1;

Widget _name(BuildContext context, BoardEntry? entry, Color ink) => Text(
  entry?.name ?? context.l10n.todoPlaceFree,
  textAlign: TextAlign.center,
  maxLines: 2,
  overflow: TextOverflow.ellipsis,
  textDirection: entry == null ? null : textDirectionOf(entry.name),
  style: context.text.labelLarge?.copyWith(
    color: ink,
    fontWeight: entry?.own ?? false ? FontWeight.w800 : FontWeight.w600,
    height: 1.2,
  ),
);

/// A circle where nobody stands yet.
class _Free extends StatelessWidget {
  const _Free({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(color: color, width: 1.5),
    ),
    child: Icon(Icons.star_outline_rounded, size: size * 0.46, color: color),
  );
}

/// A face on a coloured step, higher for a better place.
class _Step extends StatelessWidget {
  const _Step(this.index, this.entry, this.share);

  final int index;
  final BoardEntry? entry;
  final double share;

  @override
  Widget build(BuildContext context) {
    final entry = this.entry;
    final place = _drawn(index, entry);
    final tone = boardTone(context, _placeHue(place));
    final page = context.colors;
    // The user's own step has the accent, whichever it is.
    final accent = boardTone(context, BoardHue.accent);
    final own = entry?.own ?? false;
    final fill = own ? accent.strong : tone.card;
    final ink = own ? accent.onStrong : tone.ink;
    final size = place == 1 ? 72.0 : 56.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (place == 1 && entry != null)
          Icon(
            Icons.emoji_events_rounded,
            color: WeftContrast.ensure(
              boardVivid(context, tone.strong),
              boardTone(context, BoardHue.plain).card,
              minRatio: WeftContrast.uiComponent,
            ),
            size: 28,
          ),
        const SizedBox(height: WeftSpace.xs),
        if (entry == null)
          _Free(size: size, color: page.outline)
        else
          entry.face(context, size),
        const SizedBox(height: WeftSpace.dense),
        _name(
          context,
          entry,
          entry == null ? page.onSurfaceVariant : page.onSurface,
        ),
        const SizedBox(height: WeftSpace.dense),
        Container(
          width: double.infinity,
          padding: const EdgeInsetsDirectional.fromSTEB(
            WeftSpace.xs,
            WeftSpace.sm,
            WeftSpace.xs,
            WeftSpace.sm,
          ),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: const BorderRadius.vertical(top: WeftRadius.md),
            border: tone.outline.a == 0
                ? null
                : Border.all(color: tone.outline, width: 1.5),
          ),
          child: Column(
            children: [
              Text(
                context.boardNumber(place),
                style: context.text.headlineMedium?.copyWith(
                  color: ink,
                  fontWeight: FontWeight.w800,
                  height: 1.1,
                ),
              ),
              if (entry != null)
                Text(
                  context.l10n.todoPoints(entry.points),
                  textAlign: TextAlign.center,
                  style: context.text.labelMedium?.copyWith(
                    color: ink,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              SizedBox(
                height: math.max(
                  0,
                  share *
                      switch (place) {
                        1 => 64,
                        2 => 34,
                        _ => 10,
                      },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A face in a ring that is filled as far as the points are of the most.
class _Ringed extends StatelessWidget {
  const _Ringed(this.index, this.entry, this.share, {required this.most});

  final int index;
  final BoardEntry? entry;
  final double share;
  final int most;

  @override
  Widget build(BuildContext context) {
    final entry = this.entry;
    final place = _drawn(index, entry);
    final first = place == 1 && entry != null;
    final tone = boardTone(context, BoardHue.plain);
    // The accent is the first one's alone.
    final mark = first ? tone.strong : tone.mutedInk;
    final size = place == 1 ? 92.0 : 68.0;
    const ring = 4.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: size,
          height: size + 12,
          child: Stack(
            alignment: Alignment.topCenter,
            children: [
              SizedBox.square(
                dimension: size,
                child: entry == null
                    ? _Free(size: size, color: context.colors.outline)
                    : Stack(
                        alignment: Alignment.center,
                        children: [
                          Positioned.fill(
                            child: CircularProgressIndicator(
                              value: most == 0
                                  ? 0
                                  : (entry.points / most * share).clamp(0, 1),
                              strokeWidth: ring,
                              strokeAlign: BorderSide.strokeAlignInside,
                              strokeCap: StrokeCap.round,
                              color: mark,
                              backgroundColor: boardTrack(tone),
                            ),
                          ),
                          ClipOval(child: entry.face(context, size - 4 * ring)),
                        ],
                      ),
              ),
              Positioned(
                bottom: 0,
                child: _Medal(place: place, tone: tone, filled: first),
              ),
            ],
          ),
        ),
        const SizedBox(height: WeftSpace.sm),
        _name(context, entry, entry == null ? tone.mutedInk : tone.ink),
        if (entry != null) ...[
          const SizedBox(height: WeftSpace.xxs),
          Text(
            context.l10n.todoPoints(entry.points),
            textAlign: TextAlign.center,
            style: context.text.labelMedium?.copyWith(color: tone.mutedInk),
          ),
        ],
        SizedBox(height: place == 1 ? WeftSpace.lg : 0),
      ],
    );
  }
}

/// A tall loud block with the place as large as it gets.
class _Block extends StatelessWidget {
  const _Block(this.index, this.entry, this.share);

  final int index;
  final BoardEntry? entry;
  final double share;

  @override
  Widget build(BuildContext context) {
    final entry = this.entry;
    final place = _drawn(index, entry);
    final tone = boardTone(context, _placeHue(place));
    // The user's own block the other way round.
    final own = (entry?.own ?? false) && !MediaQuery.highContrastOf(context);
    final fill = own ? tone.ink : tone.card;
    final ink = own ? tone.card : tone.ink;
    final height = switch (place) {
      1 => 252.0,
      2 => 222.0,
      _ => 196.0,
    };
    return Container(
      constraints: BoxConstraints(
        minHeight: math.max(0, height * (0.6 + 0.4 * share)),
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.sm,
        vertical: WeftSpace.md,
      ),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: WeftRadius.allXl,
        // A dark block on a dark page needs an edge.
        border: own
            ? Border.all(color: tone.card, width: 2)
            : tone.outline.a == 0
            ? null
            : Border.all(color: tone.outline, width: 2),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            context.boardNumber(place),
            textScaler: TextScaler.noScaling,
            style: context.text.displayLarge?.copyWith(
              color: ink,
              fontSize: place == 1 ? 84 : 64,
              height: 1,
              fontWeight: FontWeight.w900,
              letterSpacing: -3,
            ),
          ),
          Column(
            children: [
              if (entry == null)
                _Free(size: 44, color: ink)
              else
                entry.face(context, place == 1 ? 60 : 48),
              const SizedBox(height: WeftSpace.sm),
              _name(context, entry, ink),
              if (entry != null)
                Text(
                  context.l10n.todoPoints(entry.points),
                  textAlign: TextAlign.center,
                  style: context.text.labelLarge?.copyWith(
                    color: ink,
                    fontWeight: FontWeight.w800,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A place in a circle.
class _Medal extends StatelessWidget {
  const _Medal({required this.place, required this.tone, required this.filled});

  final int place;
  final WeftTodoTone tone;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final fill = filled ? boardVivid(context, tone.strong) : tone.card;
    return Container(
      constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
      padding: const EdgeInsets.symmetric(horizontal: WeftSpace.dense),
      decoration: ShapeDecoration(
        color: fill,
        shape: StadiumBorder(
          side: BorderSide(
            color: filled ? tone.card : tone.strong,
            width: filled ? 2 : 1.5,
          ),
        ),
      ),
      // The circle is as large as it is; the row says the place too.
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(
          context.boardNumber(place),
          textScaler: TextScaler.noScaling,
          style: context.text.labelMedium?.copyWith(
            color: filled ? WeftContrast.inkOn(fill) : tone.ink,
            fontWeight: FontWeight.w800,
            height: 1.1,
          ),
        ),
      ),
    );
  }
}

/// One of the list under the podium.
class BoardRow extends StatelessWidget {
  const BoardRow({super.key, required this.entry, required this.index});

  final BoardEntry entry;
  final int index;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final ground = boardTone(context, BoardHue.plain);
    final own = boardTone(context, BoardHue.accent);
    final deck = context.design.board == WeftBoardForm.deck;
    // On its own sheet the row needs a fill that is not the sheet's.
    final fill = !entry.own
        ? null
        : own.card == ground.card
        ? context.colors.surfaceContainerHigh
        : own.card;
    final ink = fill == null ? ground.ink : WeftContrast.ensure(own.ink, fill);
    final muted = fill == null
        ? ground.mutedInk
        : WeftContrast.ensure(own.mutedInk, fill);
    final points = Text(
      l10n.todoPoints(entry.points),
      style: context.text.labelLarge?.copyWith(
        color: ink,
        fontWeight: FontWeight.w700,
      ),
    );
    final beside = !context.boardLargeText;
    final place = entry.place;
    return MergeSemantics(
      child: Semantics(
        label: place == null ? null : l10n.todoPlace(place),
        child: Container(
          key: entry.own ? const ValueKey('todo-board-own') : null,
          padding: const EdgeInsets.symmetric(
            horizontal: WeftSpace.sm,
            vertical: WeftSpace.sm,
          ),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: WeftRadius.allMd,
            border: entry.own && own.outline.a != 0
                ? Border.all(color: own.outline, width: 1.5)
                : null,
          ),
          child: Row(
            children: [
              ExcludeSemantics(
                child: SizedBox(
                  width: 34,
                  child: Center(
                    child: deck && place != null && place <= 3
                        ? _Medal(
                            place: place,
                            tone: boardTone(context, _placeHue(place)),
                            filled: true,
                          )
                        : FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              place == null ? '·' : context.boardNumber(place),
                              style: context.text.titleMedium?.copyWith(
                                color: ink,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                  ),
                ),
              ),
              const SizedBox(width: WeftSpace.xs),
              ExcludeSemantics(child: entry.face(context, 40)),
              const SizedBox(width: WeftSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.name,
                      maxLines: beside ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      textDirection: textDirectionOf(entry.name),
                      style: context.text.bodyLarge?.copyWith(
                        color: ink,
                        fontWeight: entry.own
                            ? FontWeight.w800
                            : FontWeight.w600,
                      ),
                    ),
                    if (entry.detail case final detail?)
                      Text(
                        detail,
                        style: context.text.bodySmall?.copyWith(color: muted),
                      ),
                    if (!beside) points,
                  ],
                ),
              ),
              if (beside) ...[const SizedBox(width: WeftSpace.sm), points],
            ],
          ),
        ),
      ),
    );
  }
}

/// The rows after the podium: a few of them with the user's own among them,
/// and the rest on a tap.
class BoardRows extends StatefulWidget {
  const BoardRows({super.key, required this.entries, required this.from});

  final List<BoardEntry> entries;

  /// The first one that is not on the podium.
  final int from;

  @override
  State<BoardRows> createState() => _BoardRowsState();
}

class _BoardRowsState extends State<BoardRows> {
  /// Rows before the rest is folded away.
  static const int _few = 8;

  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final entries = widget.entries;
    final all = _all || entries.length <= _few + 1;
    final end = all ? entries.length : _few;
    final own = entries.indexWhere((e) => e.own);
    final ink = boardTone(context, BoardHue.plain);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = widget.from; i < end; i++)
          BoardRow(entry: entries[i], index: i),
        if (own >= end) ...[
          ExcludeSemantics(
            child: Icon(Icons.more_vert_rounded, color: ink.mutedInk),
          ),
          BoardRow(entry: entries[own], index: own),
        ],
        if (!all)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const ValueKey('todo-board-all'),
              style: TextButton.styleFrom(foregroundColor: ink.strong),
              onPressed: () => setState(() => _all = true),
              child: Text(context.l10n.todoShowAll(entries.length)),
            ),
          ),
      ],
    );
  }
}

/// Where the user stands and how far it is to the next one.
class BoardStanding extends StatelessWidget {
  const BoardStanding({super.key, required this.people});

  final BoardPeople people;

  @override
  Widget build(BuildContext context) {
    final place = people.standing!.place;
    final tone = boardTone(context, BoardHue.accent);
    final sheet =
        context.design.board == WeftBoardForm.rings ||
        context.design.board == WeftBoardForm.deck;
    final fill = sheet && !MediaQuery.highContrastOf(context)
        ? context.colors.surfaceContainerHigh
        : tone.card;
    final ink = WeftContrast.ensure(tone.ink, fill);
    return Container(
      key: const ValueKey('todo-board-standing'),
      padding: const EdgeInsets.all(WeftSpace.md),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: WeftRadius.allLg,
        border: tone.outline.a == 0
            ? null
            : Border.all(color: tone.outline, width: 1.5),
      ),
      child: Row(
        children: [
          BoardMark(
            icon: switch (people.standing!.kind) {
              TodoStandingKind.behind => Icons.trending_up_rounded,
              TodoStandingKind.allZero => Icons.flag_rounded,
              _ => Icons.emoji_events_rounded,
            },
            tone: tone,
          ),
          const SizedBox(width: WeftSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (place != null)
                  Text(
                    context.l10n.todoPlace(place),
                    style: context.text.titleMedium?.copyWith(
                      color: ink,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                Text(
                  people.sentence(context),
                  style: context.text.bodyMedium?.copyWith(color: ink),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
