import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';

/// How many membership lines in a row fold into one. Two stay as two: a line
/// that has to be opened to say "Ben joined, Cleo joined" hides more than it
/// saves.
const int kMembershipBurstMinimum = 3;

/// [change] as the sentence the group reads.
String membershipLine(AppL10n l10n, MembershipChange change) {
  final name = change.targetName;
  final actor = change.actorName ?? '';
  return switch (change.kind) {
    MembershipChangeKind.joined => l10n.chatMemberJoined(name),
    MembershipChangeKind.left => l10n.chatMemberLeft(name),
    MembershipChangeKind.added => l10n.chatMemberAdded(actor, name),
    MembershipChangeKind.invited => l10n.chatMemberInvited(actor, name),
    MembershipChangeKind.declined => l10n.chatMemberDeclined(name),
    MembershipChangeKind.removed => l10n.chatMemberRemoved(actor, name),
    MembershipChangeKind.banned => l10n.chatMemberBanned(actor, name),
    MembershipChangeKind.renamed => l10n.chatMemberRenamed(
      name,
      change.newName ?? name,
    ),
  };
}

/// One line for a run of [changes]: "Anna added 5 people" when one person
/// did the same thing to all of them, "5 people joined" when they all came on
/// their own, and a count of changes when it was a mix.
String membershipBurstLine(AppL10n l10n, List<MembershipChange> changes) {
  final count = changes.length;
  final kinds = {for (final c in changes) c.kind};
  final actors = {for (final c in changes) c.actorId};
  if (kinds.length == 1) {
    final actor = changes.first.actorName;
    final oneActor = actors.length == 1 && actor != null;
    switch (kinds.single) {
      case MembershipChangeKind.joined:
        return l10n.chatMembersJoined(count);
      case MembershipChangeKind.left:
        return l10n.chatMembersLeft(count);
      case MembershipChangeKind.added when oneActor:
        return l10n.chatMembersAdded(actor, count);
      case MembershipChangeKind.invited when oneActor:
        return l10n.chatMembersInvited(actor, count);
      case MembershipChangeKind.removed when oneActor:
        return l10n.chatMembersRemoved(actor, count);
      default:
        break;
    }
  }
  return l10n.chatMembersChanged(count);
}

/// A run of membership lines drawn as one.
class MembershipBurst {
  const MembershipBurst({required this.changes, required this.oldestIndex});

  /// Oldest first, the order they are read in once opened.
  final List<MembershipChange> changes;

  /// Index of the run's oldest line in the timeline it was found in.
  final int oldestIndex;
}

/// Where the runs of membership lines are in a newest-first timeline.
class MembershipLayout {
  const MembershipLayout({required this.runs, required this.hidden});

  /// Keyed by the index of each run's newest line, which is the row that
  /// draws it.
  final Map<int, MembershipBurst> runs;

  /// The rows drawn by a run further down.
  final Set<int> hidden;

  static const MembershipLayout none = MembershipLayout(runs: {}, hidden: {});
}

/// Finds the runs of [kMembershipBurstMinimum] or more membership lines in a
/// row, in one room and on one day — a day divider between them would
/// otherwise end up inside the folded line.
MembershipLayout membershipLayout(List<WeftMessage> newestFirst) {
  final runs = <int, MembershipBurst>{};
  final hidden = <int>{};
  var start = 0;
  while (start < newestFirst.length) {
    if (!newestFirst[start].isMembershipChange) {
      start++;
      continue;
    }
    var end = start;
    while (end + 1 < newestFirst.length &&
        newestFirst[end + 1].isMembershipChange &&
        _sameRun(newestFirst[end + 1], newestFirst[end])) {
      end++;
    }
    if (end - start + 1 >= kMembershipBurstMinimum) {
      runs[start] = MembershipBurst(
        changes: [
          for (var i = end; i >= start; i--) newestFirst[i].membershipChange!,
        ],
        oldestIndex: end,
      );
      hidden.addAll([for (var i = start + 1; i <= end; i++) i]);
    }
    start = end + 1;
  }
  return runs.isEmpty
      ? MembershipLayout.none
      : MembershipLayout(runs: runs, hidden: hidden);
}

bool _sameRun(WeftMessage older, WeftMessage newer) {
  final a = older.timestamp.toLocal();
  final b = newer.timestamp.toLocal();
  return older.roomId == newer.roomId &&
      a.year == b.year &&
      a.month == b.month &&
      a.day == b.day;
}

/// A membership line, or a run of them folded into one that opens on a tap.
///
/// The same quiet centred text as the network's own lines: these are about
/// the group, not anybody saying anything in it.
class MembershipLine extends StatefulWidget {
  const MembershipLine({required this.changes, super.key});

  /// Oldest first. One change is a plain line; more fold until tapped.
  final List<MembershipChange> changes;

  @override
  State<MembershipLine> createState() => _MembershipLineState();
}

class _MembershipLineState extends State<MembershipLine> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final style = context.text.labelSmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    Widget line(String text) =>
        Text(text, textAlign: TextAlign.center, style: style);

    final changes = widget.changes;
    final Widget child;
    if (changes.length == 1) {
      child = line(membershipLine(l10n, changes.single));
    } else {
      child = Semantics(
        button: true,
        expanded: _open,
        child: InkWell(
          borderRadius: WeftRadius.allSm,
          onTap: () => setState(() => _open = !_open),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: WeftSpace.sm,
              vertical: WeftSpace.xs,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: line(membershipBurstLine(l10n, changes))),
                    Icon(
                      _open ? Icons.expand_less : Icons.expand_more,
                      size: 16,
                      color: style?.color,
                    ),
                  ],
                ),
                if (_open)
                  for (final change in changes)
                    line(membershipLine(l10n, change)),
              ],
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.xl,
        vertical: WeftSpace.sm,
      ),
      child: Center(child: child),
    );
  }
}
