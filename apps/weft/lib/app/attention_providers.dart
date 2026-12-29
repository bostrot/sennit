import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:matrix/matrix.dart' show SyncStatus;
import 'package:weft_store/weft_store.dart';

import '../services/analytics/daily_count.dart' show UsageConsent;
import '../services/review/review_prompt.dart';
import '../services/tips/attention.dart';
import '../services/tips/tip.dart';
import '../services/tips/tip_log.dart';
import 'call_providers.dart';
import 'device_unlock_providers.dart';
import 'first_start.dart';
import 'first_steps.dart';
import 'lost_sign_in_providers.dart';
import 'notification_providers.dart';
import 'occasion_providers.dart';
import 'providers.dart';
import 'review_providers.dart';
import 'session_providers.dart';
import 'stores.dart';
import 'sync_providers.dart';
import 'tip_providers.dart';
import 'usage_stats_providers.dart';

/// Whether the last word with the homeserver went through.
final homeserverReachableProvider = StreamProvider<bool>((ref) async* {
  yield true;
  if (kNoMatrix || !ref.watch(sessionSignedInProvider)) return;
  yield* ref
      .watch(matrixSessionProvider)
      .client
      .onSyncStatus
      .stream
      .where(
        (update) =>
            update.status == SyncStatus.error ||
            update.status == SyncStatus.finished,
      )
      .map((update) => update.status == SyncStatus.finished)
      .distinct();
});

final attentionLogProvider = Provider<AttentionLog?>((ref) {
  final settings = storesOrNull(ref)?.settings;
  return settings == null
      ? null
      : AttentionLog(settings, () => ref.read(clockProvider)());
});

/// Whether to offer the names out of the address book, and whether to say
/// that there are other designs; bound in `main.dart` to what the chat list
/// knows. Whether it is their turn is [attentionProvider]'s to say.
class AttentionParts {
  const AttentionParts({
    required this.contactsDue,
    required this.designDue,
    required this.askStatistics,
    required this.card,
  });

  final bool Function(Ref ref) contactsDue;
  final bool Function(Ref ref) designDue;

  /// Asks whether anonymous usage statistics may be sent, once ever.
  final Future<void> Function(BuildContext context) askStatistics;

  /// The card of a tip or of the star.
  final Widget Function(AttentionCard card) card;
}

/// Null in a test that is about something else: the queue then stays shut.
final attentionPartsProvider = Provider<AttentionParts?>((ref) => null);

/// The one card the chat list may show out of the queue, and whose turn it is
/// next. See [AttentionLog] for how often, [TipLog] for which tip.
final attentionProvider = NotifierProvider<Attention, AttentionCard?>(
  Attention.new,
);

class Attention extends Notifier<AttentionCard?> {
  @override
  AttentionCard? build() {
    // Turned on in Settings or answered on another device: not true any more.
    // Once whatever else follows the settings has noticed too: what is asked
    // about the card is out of those.
    ref.listen(
      settingsRevisionProvider,
      (_, _) => scheduleMicrotask(() {
        if (ref.mounted) _check();
      }),
    );
    // Only read when the list is looked at, but a provider nobody listens to
    // is paused: it would never hear that the homeserver went away, nor find
    // out what a tip needs to know first.
    ref.listen(homeserverReachableProvider, (_, _) {});
    if (ref.watch(attentionPartsProvider) != null) {
      ref.listen(tipCasesProvider, (_, _) {});
      ref.listen(systemLabelProvider, (_, _) {});
    }
    return null;
  }

  AttentionLog? get _log => ref.read(attentionLogProvider);

  AttentionMoment _moment({required bool typing, bool chatBeside = true}) {
    final settings = ref.read(storesProvider).settings;
    final now = ref.read(clockProvider)();
    return AttentionMoment(
      firstStart: !kNoMatrix && FirstStart(settings).open,
      inCall: ref.read(currentCallProvider).hasCall,
      typing: typing,
      chatOpen: chatBeside && ref.read(selectedChatProvider) != null,
      somethingElse:
          ref.read(signInNoteProvider) != null ||
          ref.read(separatedChatsProvider).isNotEmpty ||
          ref.read(nameMergesNoteProvider) ||
          ref.read(unlockWaitingProvider) ||
          ref.read(settingsOfferProvider) ||
          ref.read(archiveNoteCountProvider) > 0 ||
          // Answers what the user has just done, so it does not wait; but
          // while it is there, and for a week after, nothing else asks.
          ref.read(firstStepsProvider) != null ||
          // A greeting may be waiting for the answer.
          ref.read(contactGreetingsToAskProvider).isNotEmpty,
      quietHours:
          (ref.read(notificationPolicyProvider).quietHours ??
                  defaultQuietHours())
              .isActiveAt(now),
      hadError: reviewSessionHadError,
      offline: ref.read(homeserverReachableProvider).value == false,
    );
  }

  /// Whether "What's new" may open over the chat list, right after the start.
  /// Takes the turn when it says yes.
  bool takeWhatsNew() {
    final log = _log;
    // Nothing to keep a turn in: as it always was.
    if (log == null) return true;
    if (!log.free(AttentionKind.whatsNew) ||
        !_moment(typing: false).allows(AttentionKind.whatsNew)) {
      return false;
    }
    log.take(AttentionKind.whatsNew);
    return true;
  }

  /// The chat list has been in front, untouched, for a moment. [returned]
  /// says that the user came back to it, rather than having just started the
  /// app; [chatBeside], that an open chat shows next to the list. On a phone
  /// the last one stays selected after it was closed.
  ///
  /// A card shows by itself; anything else that takes the turn is returned,
  /// for the caller to open.
  AttentionKind? look({
    required bool returned,
    required bool typing,
    bool chatBeside = true,
  }) {
    final log = _log;
    final parts = ref.read(attentionPartsProvider);
    if (log == null || parts == null) return null;
    log.start();
    if (ref.read(tipsSupportedProvider)) _noteUsed();

    final moment = _moment(typing: typing, chatBeside: chatBeside);
    if (moment.somethingElse) {
      // What just came through the door counts as well: closing it is not
      // the moment for the next one.
      log.touch();
      return null;
    }
    if (state != null) {
      if (log.seenAgain()) dismiss();
      return null;
    }
    if (log.card case final open?) {
      if (!_stillTrue(open, parts)) {
        log.close();
      } else if (moment.allows(open.kind)) {
        if (log.seenAgain()) {
          _putOff(open);
          log.close();
        } else {
          state = open;
        }
      }
      return null;
    }

    for (final kind in AttentionKind.values) {
      // Opens at the start only; see [takeWhatsNew].
      if (kind == AttentionKind.whatsNew) continue;
      if (!moment.allows(kind) || !log.free(kind)) continue;
      if (kind == AttentionKind.tip) {
        final cases = ref.read(tipCasesProvider);
        final tip = _nextTip(cases);
        if (tip == null) continue;
        ref.read(tipLogProvider)!.shown(tip, pro: cases[tip]!.costsPro);
        log.take(kind, tip: tip.name);
        state = AttentionCard(kind, tip: tip.name);
        _shareSoon();
        return null;
      }
      if (!_due(kind, parts, returned: returned)) continue;
      // The question names the system. Until that is known the turn stays
      // free, so that it can open at once when it is taken.
      if (kind == AttentionKind.statistics &&
          ref.read(systemLabelProvider).isLoading) {
        return null;
      }
      log.take(kind);
      if (!kind.isCard) return kind;
      if (kind == AttentionKind.star) {
        ref.read(starLogProvider)!.shown();
        _shareSoon();
      }
      state = AttentionCard(kind);
      return null;
    }
    return null;
  }

  /// What was found in use is remembered, so that a feature tried and turned
  /// off again is not pointed out later.
  void _noteUsed() {
    final tips = ref.read(tipLogProvider);
    if (tips == null) return;
    for (final MapEntry(:key, :value) in ref.read(tipCasesProvider).entries) {
      if (value.use == TipUse.used) tips.done(key);
    }
  }

  Tip? _nextTip(Map<Tip, TipCase> cases) => ref
      .read(tipLogProvider)
      ?.next(
        cases,
        activeDays:
            ref.read(reviewPrompterProvider)?.counters().activeDays ?? 0,
      );

  bool _due(
    AttentionKind kind,
    AttentionParts parts, {
    required bool returned,
  }) {
    final settings = ref.read(storesProvider).settings;
    final prompter = ref.read(reviewPrompterProvider);
    switch (kind) {
      case AttentionKind.contacts:
        return parts.contactsDue(ref);
      case AttentionKind.design:
        return parts.designDue(ref);
      case AttentionKind.statistics:
        // Sennit Web has the phone's answer, and nowhere to keep one.
        return !kNoMatrix && !UsageConsent.answered(settings);
      case AttentionKind.rating:
        return returned && (prompter?.due ?? false);
      case AttentionKind.star:
        if (prompter == null || !_starWanted()) return false;
        final counters = prompter.counters();
        return ref
            .read(starLogProvider)!
            .due(
              firstSeen: counters.firstSeen,
              activeDays: counters.activeDays,
              messagesSent: counters.messagesSent,
            );
      case AttentionKind.whatsNew || AttentionKind.tip:
        return false;
    }
  }

  /// Only in copies no store sold, and gone with the tips.
  bool _starWanted() =>
      ref.read(tipsSupportedProvider) &&
      ref.read(reviewPrompterProvider)?.store == ReviewStore.none &&
      (ref.read(tipLogProvider)?.enabled ?? false) &&
      !(ref.read(starLogProvider)?.opened ?? true);

  bool _stillTrue(AttentionCard card, AttentionParts parts) {
    switch (card.kind) {
      case AttentionKind.contacts:
        return parts.contactsDue(ref);
      case AttentionKind.design:
        return parts.designDue(ref);
      case AttentionKind.star:
        return _starWanted();
      case AttentionKind.tip:
        final tip = Tip.byName(card.tip);
        final log = ref.read(tipLogProvider);
        return tip != null &&
            log != null &&
            log.enabled &&
            log.of(tip)?.answer == TipAnswer.shown &&
            ref.read(tipCasesProvider)[tip]?.use == TipUse.unused;
      default:
        return false;
    }
  }

  void _check() {
    final card = state;
    final parts = ref.read(attentionPartsProvider);
    if (card == null || parts == null || _stillTrue(card, parts)) return;
    _log?.close();
    state = null;
  }

  /// Not now, or not for days: what that means for [card].
  void _putOff(AttentionCard card) {
    final settings = ref.read(storesProvider).settings;
    switch (card.kind) {
      case AttentionKind.contacts:
        settings.remove(WeftSettings.contactsOffered);
      case AttentionKind.design:
        settings.setBool(WeftSettings.designNoteClosed, value: true);
      case AttentionKind.tip:
        if (Tip.byName(card.tip) case final tip?) {
          ref.read(tipLogProvider)?.later(tip);
        }
      default:
        break;
    }
  }

  void _finish() {
    _log?.close();
    state = null;
    _shareSoon();
  }

  /// "Not now" and "No thanks".
  void dismiss() {
    if (state case final card?) _putOff(card);
    _finish();
  }

  /// The tip was followed.
  void follow() {
    if (Tip.byName(state?.tip) case final tip?) {
      ref.read(tipLogProvider)?.done(tip);
    }
    _finish();
  }

  /// "No more tips", which is the switch on the Discover page. The star goes
  /// with it.
  void stopTips() {
    if (state case final card?) _putOff(card);
    ref.read(tipLogProvider)?.enabled = false;
    _finish();
  }

  /// Somebody went to look at the star, from the note or from Settings.
  void starOpened() {
    ref.read(starLogProvider)?.open();
    if (state?.kind == AttentionKind.star) {
      _finish();
    } else {
      _shareSoon();
    }
  }

  /// Device sync listens to this; nothing else needs to look again.
  void _shareSoon() => ref.read(settingsRevisionProvider.notifier).bump();
}
