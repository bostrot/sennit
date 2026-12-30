import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../services/agenda/agenda_service.dart';
import '../../services/agenda/event_detector.dart';
import 'event_sheet.dart';

/// The "add to calendar" offer under a message that names a date.
///
/// Draws nothing until the detector has said yes — a chip that appears and
/// vanishes as an async check resolves would make the whole timeline twitch.
/// The tap opens [showEventSheet]: the event as found, filled in by the model
/// where there is one, saved only when the user confirms.
class AgendaChip extends ConsumerStatefulWidget {
  const AgendaChip({super.key, required this.message, this.conversation});

  final WeftMessage message;

  /// The loaded conversation [message] is part of, read on the tap: what the
  /// title is made from, since the message with the date rarely says what
  /// the appointment is.
  final Iterable<WeftMessage> Function()? conversation;

  @override
  ConsumerState<AgendaChip> createState() => _AgendaChipState();
}

class _AgendaChipState extends ConsumerState<AgendaChip> {
  AgendaCandidate? _candidate;

  /// True while the sheet is open, so a second tap does not open another.
  bool _adding = false;

  @override
  void initState() {
    super.initState();
    _look();
  }

  /// A list that reuses this state for another message — a send whose local
  /// echo became the real event, a row shifted by a newer one — asks again
  /// rather than keeping the verdict on what used to be here.
  @override
  void didUpdateWidget(AgendaChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.eventId != widget.message.eventId) {
      _candidate = null;
      _look();
    } else if (oldWidget.message.transcript == null &&
        widget.message.transcript != null) {
      // A voice note whose words just arrived: they may name a date.
      _look();
    }
  }

  void _look() {
    final message = widget.message;
    final service = ref.read(agendaServiceProvider);
    if (service.hasVerdict(message.eventId)) {
      _candidate = service.cached(message.eventId);
      return;
    }
    service.detect(message).then((candidate) {
      if (mounted &&
          candidate != null &&
          widget.message.eventId == message.eventId) {
        setState(() => _candidate = candidate);
      }
    });
  }

  String _when({required bool short}) {
    final candidate = _candidate!;
    // Within the week the weekday says it, and is easier to read large.
    final days = candidate.start.difference(DateTime.now()).inDays;
    final day = (short && days < 6 ? DateFormat.E() : DateFormat.MMMEd())
        .format(candidate.start);
    if (!candidate.hasTime) return day;
    return '$day, ${clockFormat().format(candidate.start)}';
  }

  Future<void> _add() async {
    final added = await showEventSheet(
      context,
      message: widget.message,
      candidate: _candidate!,
      conversation: widget.conversation?.call() ?? const [],
    );
    if (added && mounted) _putAway();
  }

  void _putAway() => setState(
    () => ref.read(agendaServiceProvider).putAway(widget.message.eventId),
  );

  @override
  Widget build(BuildContext context) {
    final candidate = _candidate;
    if (candidate == null) return const SizedBox.shrink();
    // The words on screen follow the device's 12- or 24-hour clock.
    MediaQuery.alwaysUse24HourFormatOf(context);

    // No `NamedButton` here, deliberately: its `excludeSemantics` replaces the
    // chip's semantics with a static node, and a static node never reports
    // keyboard focus — which made the chip Tab-focusable in fact and
    // unreachable on paper. The chip's own visible label is already the whole
    // sentence a reader needs, so the chip speaks for itself.
    final l10n = context.l10n;
    final service = ref.read(agendaServiceProvider);
    return WeftSuggestionCard(
      icon: Icons.event_rounded,
      strip: l10n.chatAgendaAddToCalendar(_when(short: false)),
      caption: l10n.chatAgendaFound,
      when: _when(short: true),
      title: candidate.title,
      actionLabel: l10n.chatInviteAddToCalendar,
      shortActionLabel: l10n.commonAdd,
      dismissLabel: l10n.commonNotNow,
      onAction: _run,
      onDismiss: _putAway,
      busy: _adding,
      small:
          WeftSuggestionCard.isCard(context) &&
          (service.isPutAway(widget.message.eventId) ||
              service.isRepeatedIn(
                widget.message,
                widget.conversation?.call() ?? const [],
              )),
    );
  }

  Future<void> _run() async {
    if (_adding) return;
    setState(() => _adding = true);
    try {
      await _add();
    } on Exception catch (e) {
      if (mounted) {
        showWeftMessage(context, context.l10n.chatAgendaCalendarFailed('$e'));
      }
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }
}
