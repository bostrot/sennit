import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/broadcast_lists.dart' show personalise;

/// Above this many recipients the confirmation warns that a bridged network
/// may take the burst for spam.
const int kBroadcastWarnAbove = 20;

/// One person a broadcast goes to, in their own chat, on [via].
@immutable
class BroadcastRecipient {
  const BroadcastRecipient(this.chat, {this.via});

  final Chat chat;

  /// Null hands the choice to the repository, as the share sheet does for a
  /// chat none of whose networks can carry the files.
  final ChatNetwork? via;
}

/// One thing each recipient gets: the message, or one file.
sealed class BroadcastPart {
  const BroadcastPart();
}

/// The message, `{name}` and all.
final class BroadcastText extends BroadcastPart {
  const BroadcastText(this.template);
  final String template;

  /// The words [recipient] receives.
  String textFor(BroadcastRecipient recipient) =>
      personalise(template, recipient.chat.title);
}

final class BroadcastFile extends BroadcastPart {
  const BroadcastFile(this.source);
  final AttachmentSource source;
}

enum BroadcastState { waiting, sending, sent, failed }

/// Sends one part to one recipient; returns the sentence to show when it
/// failed, or null when it went.
typedef BroadcastPartSender =
    Future<String?> Function(BroadcastRecipient recipient, BroadcastPart part);

/// A message going to several people one by one, and how far it got.
///
/// Each recipient gets a normal private message in their own chat — nobody
/// sees who else got it, and no group is made. Sent in series with a short,
/// uneven pause between people on a bridged network: twenty identical
/// messages leaving a WhatsApp account within a second is what its spam
/// filter looks for, and a pause of a second or three is what a person
/// pasting them by hand would leave. Matrix itself needs no such pause.
///
/// A part that failed stays owed to its recipient, so a retry sends only
/// what did not arrive — a photo that went and a caption that did not must
/// not become two photos.
class BroadcastRun extends ChangeNotifier {
  BroadcastRun({
    required this.recipients,
    required this.parts,
    required BroadcastPartSender send,
    Future<void> Function(Duration)? pause,
    Random? random,
  }) : _send = send,
       _pause = pause ?? Future<void>.delayed,
       _random = random ?? Random(),
       states = List.filled(recipients.length, BroadcastState.waiting),
       problems = List.generate(recipients.length, (_) => const <String>[]),
       _owed = List.generate(
         recipients.length,
         (_) => {for (var i = 0; i < parts.length; i++) i},
       );

  final List<BroadcastRecipient> recipients;
  final List<BroadcastPart> parts;
  final BroadcastPartSender _send;
  final Future<void> Function(Duration) _pause;
  final Random _random;

  /// Per recipient, in [recipients] order.
  final List<BroadcastState> states;

  /// Per recipient: why the last attempt failed, empty when it did not.
  final List<List<String>> problems;

  /// Per recipient: the indexes into [parts] not yet sent.
  final List<Set<int>> _owed;

  bool _running = false;
  bool _disposed = false;

  /// A round is in progress.
  bool get running => _running;

  /// Every recipient has had an attempt.
  bool get finished =>
      !_running && states.every((s) => s != BroadcastState.waiting);

  int get sentCount => states.where((s) => s == BroadcastState.sent).length;

  int get failedCount => states.where((s) => s == BroadcastState.failed).length;

  /// How long to wait before the next send on [via].
  static Duration gapFor(ChatNetwork? via, Random random) =>
      via == ChatNetwork.matrix
      ? Duration.zero
      : Duration(milliseconds: 1200 + random.nextInt(2300));

  /// Sends to everyone.
  Future<void> start() =>
      _round([for (var i = 0; i < recipients.length; i++) i]);

  /// Sends again to [index], or to everyone who failed.
  Future<void> retry([int? index]) => _round([
    if (index != null)
      index
    else
      for (var i = 0; i < states.length; i++)
        if (states[i] == BroadcastState.failed) i,
  ]);

  Future<void> _round(List<int> indexes) async {
    if (_running || indexes.isEmpty) return;
    _running = true;
    for (final i in indexes) {
      states[i] = BroadcastState.waiting;
    }
    _notify();
    var first = true;
    for (final i in indexes) {
      final recipient = recipients[i];
      if (!first) {
        final gap = gapFor(recipient.via, _random);
        if (gap > Duration.zero) await _pause(gap);
      }
      first = false;
      states[i] = BroadcastState.sending;
      _notify();
      final failures = <String>[];
      for (final part in (_owed[i].toList()..sort())) {
        String? problem;
        try {
          problem = await _send(recipient, parts[part]);
        } on Object catch (error) {
          problem = '$error';
        }
        if (problem == null) {
          _owed[i].remove(part);
        } else {
          failures.add(problem);
        }
      }
      problems[i] = failures;
      states[i] = _owed[i].isEmpty
          ? BroadcastState.sent
          : BroadcastState.failed;
      _notify();
    }
    _running = false;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
