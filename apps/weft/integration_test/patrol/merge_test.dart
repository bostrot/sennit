import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:patrol/patrol.dart';

import 'support/support.dart';

/// Two conversations with one person, folded into one and taken apart again.
///
///   ./tooling/scripts/e2e.sh --target integration_test/patrol/merge_test.dart
///
/// Merging is the feature Weft is named for and the one with the worst failure
/// mode: a wrong merge silently mixes two people's conversations, and nobody
/// reads a thread wondering whether half of it is from someone else. So nothing
/// merges on its own here, and every scenario goes through the picker and its
/// preview rather than through `mergeHandles`.
///
/// **Why nothing is suggested on a bare Synapse.** A suggestion takes one phone
/// number or one address book entry, and both need a bridge. All that two peers
/// can share here is the display name, which anybody can take on: the picker
/// calls that a similar name, and the preview says to check it.
///
/// **Why the peers are registered rather than seeded.** A decision is recorded
/// against a pair of handle ids, a Matrix handle's id is the peer's user id, and
/// the identity store outlives the app. Reusing `@bob` and `@carol` would mean
/// the unmerge scenario poisons the suggestion scenario on the next run of the
/// file — see [TestAccount.freshPeer].
void main() {
  patrolTest(
    'a shared name is no suggestion, and the preview says to check it',
    ($) async {
      final world = await _MergeWorld.start($);
      await _awaitInboxRow($, world.first.room.title);
      await _awaitInboxRow($, world.second.room.title);
      await _openMergeScreen($);
      await world.pickBoth($);
      expect(
        showing(find.textContaining('Anyone can use this name.')),
        isTrue,
        reason: 'only the name says that these two are one person',
      );
      // Which two, by what nobody else has.
      for (final leg in [world.first, world.second]) {
        expect(showing(find.textContaining(leg.peer.userId)), isTrue);
      }
    },
    config: kWeftPatrolConfig,
    timeout: kScenarioTimeout,
  );

  patrolTest(
    'merging collapses both chats into one ordered thread',
    ($) async {
      final world = await _MergeWorld.start($);

      // Two rows before, so "one row after" is a change rather than a state.
      await _awaitInboxRow($, world.first.room.title);
      await _awaitInboxRow($, world.second.room.title);

      await _openMergeScreen($);
      await world.merge($);
      await leaveSettingsScreen($);

      await pumpUntil(
        $,
        () =>
            showing(find.text(world.sharedName)) &&
            !showing(find.text(world.first.room.title)) &&
            !showing(find.text(world.second.room.title)),
        within: kSyncDeadline,
        reason:
            'the two source conversations to be replaced by one row named '
            'after the contact',
      );

      await openChat($, world.sharedName);
      await awaitBubble($, world.first.body);
      await awaitBubble($, world.second.body);

      // The watermark invariant of `MergedTimeline`, seen from outside: the
      // legs interleave by timestamp rather than concatenating. The chat list is
      // `reverse: true` over a newest-first model, so older is drawn higher —
      // and the first message was sent first.
      expect(
        $.tester.getTopLeft(bubbleFor(world.first.body).first).dy,
        lessThan($.tester.getTopLeft(bubbleFor(world.second.body).first).dy),
        reason:
            'a merged thread is one conversation in time order, not one leg '
            'after the other',
      );
    },
    config: kWeftPatrolConfig,
    timeout: kScenarioTimeout,
  );

  patrolTest(
    'unmerging gives both conversations back',
    ($) async {
      final world = await _MergeWorld.start($);
      await _awaitInboxRow($, world.first.room.title);
      await _awaitInboxRow($, world.second.room.title);
      await _openMergeScreen($);
      await world.merge($);

      // On the person's own page: one button per network, each naming its own.
      await $.tap(find.text(world.sharedName).first);
      final separate = find.bySemanticsLabel(
        'Separate ${world.sharedName} on Matrix from ${world.sharedName}',
      );
      await pumpUntil(
        $,
        () => showing(separate),
        within: kUiDeadline,
        reason: 'the person with the networks they are merged from',
      );
      await $.tap(separate.first);
      // Two networks less one is nobody merged: the page closes by itself.
      await pumpUntil(
        $,
        () => !showing(separate),
        within: kUiDeadline,
        reason: 'the page to close',
      );
      await leaveSettingsScreen($);

      await pumpUntil(
        $,
        () =>
            showing(find.text(world.first.room.title)) &&
            showing(find.text(world.second.room.title)) &&
            !showing(find.text(world.sharedName)),
        within: kSyncDeadline,
        reason: 'both source conversations to come back as their own rows',
      );
    },
    config: kWeftPatrolConfig,
    timeout: kScenarioTimeout,
  );
}

// ------------------------------------------------------------------ the world

/// One peer, its conversation with the app, and the message in it.
typedef _Leg = ({TestAccount peer, TestRoom room, String body});

/// The app signed in, and two conversations that ought to be one.
///
/// Not [ChatScenario]: that makes one peer and one room, and every question
/// here is about the second. The order is the same and load-bearing for the same
/// reason — the app signs in before either room exists, so its device keys are
/// published before anything is encrypted to them.
class _MergeWorld {
  _MergeWorld._(this.sharedName, this.first, this.second);

  static Future<_MergeWorld> start(PatrolIntegrationTester $) async {
    final control = await TestAccount.control();
    addTearDown(control.dispose);
    await ensureSignedIn($);

    // Two words, because a bare first name is far too common to be evidence and
    // the scorer says so (`merge_scorer.dart:141-144`). Unique per run, because
    // the homeserver is shared across a matrix and this string is how the
    // merged conversation is found in an inbox.
    final sharedName = 'Robin ${uniqueToken('Mergefield')}';

    final first = await _leg(control, sharedName, 'Merge A');
    final second = await _leg(control, sharedName, 'Merge B');
    return _MergeWorld._(sharedName, first, second);
  }

  static Future<_Leg> _leg(
    TestAccount control,
    String sharedName,
    String title,
  ) async {
    final peer = await TestAccount.freshPeer('merge');
    addTearDown(peer.dispose);
    // Before the join, so the member event carries it — see [setDisplayName].
    await peer.setDisplayName(sharedName);

    final room = await createJoinedRoom(
      creator: control,
      peer: peer,
      title: title,
    );
    addTearDown(room.dispose);

    // The peer speaks, for two reasons that both matter. The obvious one is
    // that a merged thread needs something in each leg to interleave. The other
    // is lazy-loaded members: a room syncs without its member list, and a handle
    // whose `calcDisplayname()` falls back to the localpart is a handle with a
    // one-word name, which the scorer will not treat as evidence at all. A
    // message from the peer is what puts its member event in the sync.
    final body = uniqueBody('from $title');
    await peer.sendText(room.id, body);
    await peer.requireMessage(room.id, body);

    return (peer: peer, room: room, body: body);
  }

  /// What both handles call themselves, and therefore what the merged
  /// conversation is titled: `IdentityGraph._bestName` takes the longest name
  /// among a contact's handles, and these two are the same string.
  final String sharedName;

  final _Leg first;
  final _Leg second;

  /// Both conversations, one after the other, up to the preview.
  Future<void> pickBoth(PatrolIntegrationTester $) async {
    // In the bar once somebody is merged, and on the empty page before.
    final add = find.byTooltip('Merge two chats');
    await $.tap(showing(add) ? add : find.text('Merge two chats'));
    for (final leg in [first, second]) {
      final row = find.widgetWithText(ListTile, leg.room.title);
      await pumpUntil(
        $,
        () => showing(row),
        within: kSyncDeadline,
        reason: '"${leg.room.title}" to be offered',
      );
      expect(showing(find.text('Probably the same person')), isFalse);
      await $.tap(row);
    }
    await pumpUntil(
      $,
      () => showing(_confirm),
      within: kUiDeadline,
      reason: 'the preview of the merged chat',
    );
  }

  static final _confirm = find.byKey(const ValueKey('merge-confirm'));

  Future<void> merge(PatrolIntegrationTester $) async {
    await pickBoth($);
    await $.tap(_confirm);
    await pumpUntil(
      $,
      () => showing(find.text(sharedName)) && !showing(_confirm),
      within: kSyncDeadline,
      reason: 'the pair to be listed as merged',
    );
  }
}

// ----------------------------------------------------------------- the screen

Future<void> _openMergeScreen(PatrolIntegrationTester $) async {
  await openInboxMenu($, 'Merged chats');
  await pumpUntil(
    $,
    () => showing(find.text('Merged chats')),
    within: kUiDeadline,
    reason: 'the merge screen',
  );
}

Future<void> _awaitInboxRow(PatrolIntegrationTester $, String title) =>
    pumpUntil(
      $,
      () => showing(find.text(title)),
      within: kSyncDeadline,
      reason: 'the conversation "$title" to reach the inbox',
    );
