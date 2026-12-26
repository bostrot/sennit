import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/now_providers.dart';
import '../../app/providers.dart';
import '../../app/todo_providers.dart';
import '../../services/ai/quick_messages.dart'
    show detectChatLanguage, firstNameOf;
import '../../services/now/now_forgotten.dart';
import '../../services/occasions/occasions.dart'
    show CalendarDay, fillGreetingTemplate;
import 'now_card.dart';
import 'now_open.dart';

/// "2 answers missing · 1 birthday coming": the two most urgent things on the
/// page, which itself has the rest.
String nowForgottenLine(AppL10n l10n, List<NowOwed> rows) {
  int count(NowOwedKind kind) => rows.where((r) => r.kind == kind).length;
  // Somebody with a birthday counts as one, wherever they stand.
  final birthdays = rows.where((r) => r.birthday != null).length;
  final quiet = rows
      .where((r) => r.kind == NowOwedKind.quiet && r.birthday == null)
      .length;
  final parts = [
    if (count(NowOwedKind.answer) case final n when n > 0)
      l10n.nowForgottenAnswers(n),
    if (count(NowOwedKind.todo) case final n when n > 0)
      l10n.nowForgottenTodos(n),
    if (birthdays > 0) l10n.nowForgottenBirthdays(birthdays),
    if (quiet > 0) l10n.nowForgottenQuiet(quiet),
  ];
  if (parts.isEmpty) return l10n.nowForgottenNone;
  // A number stays on the line of what it counts.
  return [
    for (final part in parts.take(2)) part.replaceFirst(' ', '\u00a0'),
  ].join(' · ');
}

/// The way to [NowForgottenScreen] on the start tab, when it has something.
class NowForgottenRow extends ConsumerWidget {
  const NowForgottenRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = ref.watch(nowForgottenProvider);
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.lg,
        WeftSpace.lg,
        0,
      ),
      child: Material(
        color: context.colors.surfaceContainerLowest,
        shape: RoundedRectangleBorder(
          borderRadius: WeftRadius.allLg,
          side: BorderSide(color: context.colors.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          leading: Icon(
            Icons.favorite_outline_rounded,
            size: 20,
            color: context.colors.primary,
          ),
          title: Text(
            context.l10n.nowForgottenTitle,
            style: context.text.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          subtitle: Text(
            nowForgottenLine(context.l10n, rows),
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const NowForgottenScreen()),
          ),
        ),
      ),
    );
  }
}

/// Whom the user waits for, what they still have to do for somebody, whose
/// birthday is near and whom they have not heard from.
class NowForgottenScreen extends ConsumerWidget {
  const NowForgottenScreen({super.key});

  static const double _maxWidth = 560;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final rows = ref.watch(nowForgottenProvider);
    final sheet = context.colors.surfaceContainerLowest;
    // A heading before the first row of each kind.
    final entries = <Object>[
      for (final (i, row) in rows.indexed) ...[
        if (i == 0 || rows[i - 1].kind != row.kind) row.kind,
        row,
      ],
    ];
    return Scaffold(
      appBar: const WeftAppBar(),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final side = ((constraints.maxWidth - _maxWidth) / 2).clamp(
            0.0,
            double.infinity,
          );
          return CustomScrollView(
            slivers: [
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: side),
                sliver: SliverToBoxAdapter(
                  child: WeftHeroCard(
                    padding: const EdgeInsets.all(WeftSpace.lg),
                    builder: (context, hero) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            l10n.nowForgottenTitle,
                            style: context.text.titleLarge?.copyWith(
                              color: hero.ink,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                            ),
                          ),
                        ),
                        const SizedBox(height: WeftSpace.xs),
                        Text(
                          nowForgottenLine(l10n, rows),
                          style: context.text.bodySmall?.copyWith(
                            color: hero.ink,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (entries.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsetsDirectional.fromSTEB(
                    side,
                    WeftSpace.lg,
                    side,
                    MediaQuery.paddingOf(context).bottom + WeftSpace.lg,
                  ),
                  sliver: DecoratedSliver(
                    decoration: BoxDecoration(
                      color: sheet,
                      borderRadius: WeftRadius.allXl,
                      border: MediaQuery.highContrastOf(context)
                          ? Border.all(color: context.colors.onSurface)
                          : null,
                    ),
                    sliver: SliverPadding(
                      padding: const EdgeInsets.symmetric(
                        vertical: WeftSpace.sm,
                      ),
                      sliver: SliverList.builder(
                        itemCount: entries.length,
                        itemBuilder: (context, i) => WeftGround(
                          color: sheet,
                          child: switch (entries[i]) {
                            final NowOwed row => _Row(
                              key: ValueKey(row.id),
                              row: row,
                            ),
                            final kind => _Heading(kind as NowOwedKind),
                          },
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.kind);

  final NowOwedKind kind;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.md,
        WeftSpace.lg,
        WeftSpace.xs,
      ),
      child: Semantics(
        header: true,
        child: Text(
          switch (kind) {
            NowOwedKind.answer => l10n.nowOwedAnswers,
            NowOwedKind.todo => l10n.nowOwedTodos,
            NowOwedKind.birthday => l10n.nowOwedBirthdays,
            NowOwedKind.quiet => l10n.nowOwedQuiet,
          },
          style: context.text.titleSmall?.copyWith(
            color: context.colors.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

enum _Choice { open, done, leaveOut }

class _Row extends ConsumerWidget {
  const _Row({super.key, required this.row});

  final NowOwed row;

  /// What it is about, and when that was or will be.
  (String?, String?) _lines(BuildContext context, DateTime now) {
    final l10n = context.l10n;
    final today = CalendarDay.of(now.toLocal());
    final last = row.chat.lastMessage;
    String day(DateTime day) {
      final days = today.daysUntil(CalendarDay.of(day));
      return days > 0 && days < 7
          ? DateFormat.EEEE().format(day)
          : DateFormat.MMMd().format(day);
    }

    switch (row.kind) {
      case NowOwedKind.answer:
        return (
          messageLine(context, last!),
          l10n.nowAskedDays(now.difference(last.timestamp).inDays),
        );
      case NowOwedKind.todo:
        final due = row.todo!.due;
        if (due == null) return (row.todo!.title, null);
        final days = today.daysUntil(CalendarDay.of(due));
        return (
          row.todo!.title,
          days < 0
              ? l10n.todoGroupOverdue
              : days == 0
              ? l10n.todoDueToday
              : l10n.todoDueOn(day(due)),
        );
      case NowOwedKind.birthday || NowOwedKind.quiet:
        final birthday = row.birthday;
        final at = last?.timestamp.toLocal();
        final talked = row.kind != NowOwedKind.quiet || at == null
            ? null
            : l10n.nowLastChat(
                (at.year == today.year ? DateFormat.MMMM() : DateFormat.yMMMM())
                    .format(at),
              );
        if (birthday == null) return (null, talked);
        final when = switch (today.daysUntil(birthday)) {
          0 => l10n.occasionNoticeBirthdayNoName,
          1 => l10n.nowBirthdayTomorrow,
          _ => l10n.nowBirthdayOn(
            day(DateTime(birthday.year, birthday.month, birthday.day)),
          ),
        };
        return talked == null ? (null, when) : (when, talked);
    }
  }

  void _act(BuildContext context, WidgetRef ref) {
    switch (row.kind) {
      case NowOwedKind.answer:
        openFromNow(
          context,
          ref,
          row.chat.id,
          answer: true,
          text: _reminder(context),
        );
      case NowOwedKind.todo:
        final source = row.todo!.latestSource;
        openFromNow(
          context,
          ref,
          source?.roomId ?? row.chat.id,
          answer: true,
          eventId: source?.eventId,
        );
      case NowOwedKind.birthday || NowOwedKind.quiet:
        openFromNow(context, ref, row.chat.id, answer: true);
    }
  }

  /// In the language the user asked in, where the app has it.
  String _reminder(BuildContext context) {
    final asked = detectChatLanguage([
      'x: ${row.chat.lastMessage!.searchableText}',
    ], fallback: '');
    final locale = weftSupportedLocales
        .where((l) => l.languageCode == asked)
        .firstOrNull;
    final l10n = locale == null ? context.l10n : lookupAppL10n(locale);
    return fillGreetingTemplate(
      l10n.nowRemindText('{name}'),
      name: firstNameOf(row.chat.title),
    );
  }

  void _leaveOut(BuildContext context, WidgetRef ref) =>
      _undoable(context, context.l10n.nowLeftOut, leaveOutOfNow(ref, row));

  void _done(BuildContext context, WidgetRef ref) {
    final list = ref.read(todoListProvider.notifier);
    final id = row.todo!.id;
    list.setDone(id, done: true);
    _undoable(
      context,
      context.l10n.commonDone,
      () => list.setDone(id, done: false),
    );
  }

  void _undoable(BuildContext context, String said, VoidCallback undo) =>
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            persist: false,
            content: Text(said),
            action: SnackBarAction(
              label: context.l10n.snoozeUndo,
              onPressed: undo,
            ),
          ),
        );

  Future<void> _menu(BuildContext context, WidgetRef ref, Offset at) async {
    final l10n = context.l10n;
    final choice = await showWeftMenu<_Choice>(
      context,
      at: at,
      groups: [
        [
          WeftMenuEntry(
            value: _Choice.open,
            icon: Icons.chat_bubble_outline_rounded,
            label: l10n.todoOpenChat,
          ),
          if (row.todo != null)
            WeftMenuEntry(
              value: _Choice.done,
              icon: Icons.check_rounded,
              label: l10n.commonDone,
            ),
          WeftMenuEntry(
            value: _Choice.leaveOut,
            icon: Icons.visibility_off_outlined,
            label: l10n.nowLeaveOut,
          ),
        ],
      ],
    );
    if (choice == null || !context.mounted) return;
    switch (choice) {
      case _Choice.open:
        openFromNow(context, ref, row.chat.id);
      case _Choice.done:
        _done(context, ref);
      case _Choice.leaveOut:
        _leaveOut(context, ref);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final chat = row.chat;
    final (what, date) = _lines(context, ref.watch(clockProvider)());
    final button = switch (row.kind) {
      NowOwedKind.answer => l10n.nowRemind,
      NowOwedKind.todo => l10n.nowDoIt,
      NowOwedKind.birthday || NowOwedKind.quiet => l10n.nowSayHi,
    };
    final pill = NowPill(
      label: button,
      semanticLabel: semanticsSentence([button, chat.title]),
      onPressed: () => _act(context, ref),
    );
    final quiet = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    final roomy = MediaQuery.textScalerOf(context).scale(10) <= 13;
    return Dismissible(
      key: ValueKey('leave-out ${row.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        color: context.colors.surfaceContainerHigh,
        alignment: AlignmentDirectional.centerEnd,
        padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
        child: Icon(
          Icons.visibility_off_outlined,
          color: context.colors.onSurfaceVariant,
        ),
      ),
      onDismissed: (_) => _leaveOut(context, ref),
      child: Material(
        type: MaterialType.transparency,
        child: Builder(
          builder: (context) => InkWell(
            onTap: () => openFromNow(context, ref, chat.id),
            onLongPress: () {
              final box = context.findRenderObject()! as RenderBox;
              _menu(context, ref, box.localToGlobal(box.size.center(.zero)));
            },
            onSecondaryTapUp: (tap) => _menu(context, ref, tap.globalPosition),
            child: Semantics(
              customSemanticsActions: {
                if (row.todo != null)
                  CustomSemanticsAction(label: l10n.commonDone): () =>
                      _done(context, ref),
                CustomSemanticsAction(label: l10n.nowLeaveOut): () =>
                    _leaveOut(context, ref),
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: WeftSpace.lg,
                  vertical: WeftSpace.sm,
                ),
                child: Row(
                  children: [
                    ExcludeSemantics(
                      child: WeftAvatar(
                        label: chat.title,
                        imageUrl: chat.avatarUrl,
                        imageHeaders: ref.watch(mediaHeadersProvider),
                        size: 48,
                        networks: [?chat.lastMessage?.network],
                      ),
                    ),
                    const SizedBox(width: WeftSpace.md),
                    Expanded(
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
                          if (what != null)
                            Text(
                              what,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textDirection: textDirectionOf(what),
                              // On the side of the name, in either script.
                              textAlign:
                                  Directionality.of(context) ==
                                      TextDirection.rtl
                                  ? TextAlign.right
                                  : TextAlign.left,
                              style: context.text.bodyMedium,
                            ),
                          if (date != null) Text(date, style: quiet),
                          if (!roomy) pill,
                        ],
                      ),
                    ),
                    if (roomy) ...[const SizedBox(width: WeftSpace.sm), pill],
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
