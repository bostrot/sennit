import 'dart:math';

import 'package:meta/meta.dart';
import 'package:weft_domain/weft_domain.dart';

import 'timeline_source.dart';

/// Where a room's messages stop although it has older ones, and the other
/// rooms go on: at [at] and before, [network]'s are missing.
typedef TimelineHole = ({String roomId, ChatNetwork network, DateTime? at});

/// An immutable snapshot of a merged conversation.
@immutable
class MergedTimelineView {
  const MergedTimelineView({
    required this.messages,
    required this.watermark,
    required this.hasMoreHistory,
    this.incomplete = false,
    this.holes = const [],
  });

  /// Safely orderable messages, **newest first**.
  ///
  /// Every message here is guaranteed to be in its final position: no
  /// not-yet-loaded message from any source can ever sort above it. See
  /// [MergedTimeline] for why.
  final List<WeftMessage> messages;

  /// The oldest timestamp we can currently render without risking a hole, or
  /// null when every source is fully loaded.
  final DateTime? watermark;

  /// Whether older messages can still be loaded.
  final bool hasMoreHistory;

  /// Whether the server refused a room's older messages, and the chat goes on
  /// without them. Trying again is up to the user.
  final bool incomplete;

  /// The holes between [messages], newest first. An `at` of null is a room of
  /// which there is nothing yet.
  final List<TimelineHole> holes;

  bool get isEmpty => messages.isEmpty;

  @override
  String toString() =>
      'MergedTimelineView(${messages.length} messages, '
      'watermark=$watermark, hasMore=$hasMoreHistory)';
}

/// Interleaves several rooms into one conversation.
///
/// ## The hole problem
///
/// Naively concatenating each room's loaded messages and sorting produces a
/// timeline that silently corrupts itself while scrolling. Suppose WhatsApp has
/// loaded back to 14:00 and Signal only back to 16:00. Sorting what's loaded
/// renders a Signal message at 16:05 directly above a WhatsApp message at
/// 15:30 — but Signal may well have a message at 15:45 that simply hasn't been
/// fetched. When it arrives, it has to be inserted *between two already-visible
/// messages*, and the conversation the user was reading rewrites itself.
///
/// ## The watermark rule
///
/// Let `W = max(oldestLoaded(s))` over every source `s` that still has history.
/// Only messages **strictly newer** than `W` are exposed.
///
/// This is sound: any unloaded message `x` in source `s` satisfies
/// `x <= oldestLoaded(s) <= W`, while every exposed message `m` satisfies
/// `m > W`. So `x < m` for all unloaded `x`, and no insertion above the fold is
/// possible.
///
/// The comparison must be strict. Two messages in one room can share a
/// timestamp and land on opposite sides of a pagination boundary, in which case
/// `x == oldestLoaded(s) == W`; admitting messages *equal* to `W` would let the
/// tie-break rule slot `x` above an already-visible message. The cost is that
/// messages sitting exactly on the watermark stay hidden for one extra round.
///
/// [loadMore] then pulls only from the sources actually holding `W` up —
/// paginating any other source cannot lower the watermark and would just waste
/// a round trip.
///
/// ## A room that gives nothing
///
/// An error that can pass is waited out: the room is asked again after each of
/// [pauses], and the others wait with it. A room whose server will not hand
/// out its history, or still cannot after that, must not end the others. It
/// stops counting for `W`, and the view says that it is incomplete
/// ([MergedTimelineView.incomplete]) and where ([MergedTimelineView.holes]).
/// If the room answers after all, on a retry, it catches up first, and only
/// then do its messages appear between others: that is the one case where the
/// rule above is given up, because the user asked for it.
class MergedTimeline {
  MergedTimeline({
    required List<TimelineSource> sources,
    this.pauses = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
    ],
  }) : assert(
         sources.isNotEmpty,
         'A merged timeline needs at least one source',
       ),
       _sources = List.unmodifiable(sources);

  final List<TimelineSource> _sources;

  /// How long to wait before each new try after a passing error.
  final List<Duration> pauses;

  List<TimelineSource> get sources => _sources;

  /// Networks feeding this timeline, in stable enum order.
  List<ChatNetwork> get networks {
    final seen = _sources.map((s) => s.network).toSet();
    return ChatNetwork.values.where(seen.contains).toList(growable: false);
  }

  /// Current watermark, or null when every source is exhausted.
  DateTime? get watermark {
    DateTime? highest;
    for (final source in _sources) {
      if (!source.hasMore || _behind.contains(source)) continue;

      final oldest = source.oldestLoadedTimestamp;
      if (oldest == null) {
        // Nothing loaded but history exists: this source could hold a message
        // newer than anything we have, so nothing at all is safe to show.
        return _distantFuture;
      }
      if (highest == null || oldest.isAfter(highest)) highest = oldest;
    }
    return highest;
  }

  static final DateTime _distantFuture = DateTime.fromMillisecondsSinceEpoch(
    8640000000000000,
    isUtc: true,
  );

  /// Sources that refused, and did so again when last asked.
  final Set<TimelineSource> _refused = {};

  /// Sources the others went on without, until they have caught up.
  final Set<TimelineSource> _behind = {};

  bool get hasMoreHistory =>
      _sources.any((s) => s.hasMore && !_refused.contains(s));

  /// See [MergedTimelineView.incomplete].
  bool get incomplete => _refused.any((s) => s.hasMore);

  /// Builds the current safe view.
  MergedTimelineView view() {
    final merged = _mergeLoaded();
    final w = watermark;

    final visible = w == null
        ? merged
        : merged
              .where((m) => _effectiveTs(m).isAfter(w))
              .toList(growable: false);

    return MergedTimelineView(
      messages: visible,
      watermark: w == _distantFuture ? null : w,
      hasMoreHistory: hasMoreHistory,
      incomplete: incomplete,
      holes: _holes(),
    );
  }

  List<TimelineHole> _holes() {
    if (_behind.isEmpty) return const [];
    final holes = [
      for (final s in _behind)
        if (s.hasMore)
          (roomId: s.roomId, network: s.network, at: s.oldestLoadedTimestamp),
    ];
    final now = _distantFuture;
    return holes..sort((a, b) => (b.at ?? now).compareTo(a.at ?? now));
  }

  /// Loads history from whichever sources are pinning the watermark.
  ///
  /// Returns true when at least one message was added. False does not mean the
  /// end, which is what [hasMoreHistory] is for: a room at its beginning, or a
  /// page of nothing but reactions, adds none either.
  ///
  /// [stop] ends the waiting after an error, for a screen that is gone.
  Future<bool> loadMore({int count = 30, bool Function()? stop}) async {
    final targets = _next();
    if (targets.isEmpty) return false;

    // One room's error waits until the others have what they asked for.
    Object? error;
    StackTrace? trace;
    final added = await Future.wait([
      for (final source in targets)
        () async {
          try {
            final n = await _patiently(source, count, stop);
            _refused.remove(source);
            return n;
          } on HistoryRefused {
            _refused.add(source);
            _behind.add(source);
          } on Object catch (e, s) {
            error = e;
            trace = s;
          }
          return 0;
        }(),
    ]);
    final reached = watermark ?? _oldestOfTheOthers();
    _behind.removeWhere((source) {
      if (!source.hasMore) return true;
      if (_refused.contains(source)) return false;
      final oldest = source.oldestLoadedTimestamp;
      return reached == null || oldest != null && !oldest.isAfter(reached);
    });
    if (error case final error?) Error.throwWithStackTrace(error, trace!);
    return added.any((n) => n > 0);
  }

  /// How far the rooms go back that are not [_behind]: with nothing older in
  /// any of them, nothing below that is a hole.
  DateTime? _oldestOfTheOthers() {
    DateTime? lowest;
    for (final source in _sources) {
      if (_behind.contains(source)) continue;
      final oldest = source.oldestLoadedTimestamp;
      if (oldest == null) continue;
      if (lowest == null || oldest.isBefore(lowest)) lowest = oldest;
    }
    return lowest;
  }

  /// A page of [source], asked for again after each of [pauses] while the
  /// server has a passing trouble.
  Future<int> _patiently(
    TimelineSource source,
    int count,
    bool Function()? stop,
  ) async {
    for (var tries = 0; ; tries++) {
      try {
        return await source.loadMore(count: count);
      } on HistoryFailed catch (error) {
        if (tries >= pauses.length) {
          if (error.everyRoom) rethrow;
          throw HistoryRefused(error.reason);
        }
        await Future<void>.delayed(pauses[tries]);
        // Nobody waits any more, and this says nothing about the room.
        if (stop?.call() ?? false) return 0;
      }
    }
  }

  /// The sources to load from next.
  List<TimelineSource> _next() {
    final pending = _sources
        .where((s) => s.hasMore && !_refused.contains(s))
        .toList();
    // What is behind comes first, so that its gap is there only briefly.
    final behind = pending.where(_behind.contains).toList();
    if (behind.isNotEmpty) return behind;

    // Sources that have loaded nothing yet must be primed first: until they
    // have a newest message we cannot bound them at all.
    final unprimed = pending
        .where((s) => s.oldestLoadedTimestamp == null)
        .toList();
    if (unprimed.isNotEmpty) return unprimed;

    // Otherwise pull only from the sources holding the watermark up.
    DateTime? highest;
    for (final s in pending) {
      final oldest = s.oldestLoadedTimestamp!;
      if (highest == null || oldest.isAfter(highest)) highest = oldest;
    }
    return pending
        .where((s) => s.oldestLoadedTimestamp!.isAtSameMomentAs(highest!))
        .toList();
  }

  /// Loads until the view gains messages or history runs out.
  ///
  /// One [loadMore] can legitimately add messages without revealing any — it
  /// may only have lowered the watermark part of the way, or found a page of
  /// reactions — so a UI "load older" action wants this rather than a bare
  /// [loadMore]. The pages grow while nothing shows.
  ///
  /// [retry] asks the rooms again that gave nothing, and goes on until their
  /// holes are filled. [stop] ends it between two pages, for a screen that is
  /// gone.
  Future<MergedTimelineView> loadMoreUntilVisibleGrowth({
    int count = 30,
    bool retry = false,
    bool Function()? stop,
  }) async {
    if (retry) _refused.clear();
    var shown = view().messages.length;
    var size = count;
    var barren = 0;
    while (hasMoreHistory && !(stop?.call() ?? false)) {
      final progressed = await loadMore(count: size, stop: stop);
      final current = view();
      final filling = _behind.any((s) => s.hasMore && !_refused.contains(s));
      if (current.messages.length > shown && !filling) return current;
      // Fewer: a gap in the sync emptied a room, and it starts over.
      if (!filling) shown = current.messages.length;
      if (size < _largestPage) size = min(size * 2, _largestPage);
      // Every source ends by itself. This is for one that does not.
      if (progressed) {
        barren = 0;
      } else if (++barren >= _barrenLimit) {
        break;
      }
    }
    return view();
  }

  static const int _largestPage = 100;
  static const int _barrenLimit = 400;

  DateTime _effectiveTs(WeftMessage m) {
    for (final s in _sources) {
      if (s.roomId == m.roomId) return s.effectiveTimestamp(m);
    }
    return m.timestamp;
  }

  /// k-way merge of the per-source loaded lists, newest first.
  ///
  /// Each source is already sorted, so this walks k cursors. k is the number of
  /// networks in a merged chat — realistically under ten — so a linear scan
  /// across the heads beats a heap on both constant factor and clarity.
  List<WeftMessage> _mergeLoaded() {
    final lists = _sources.map((s) => s.loaded).toList(growable: false);
    final cursors = List<int>.filled(lists.length, 0);

    var total = 0;
    for (final l in lists) {
      total += l.length;
    }
    final out = <WeftMessage>[];

    for (var emitted = 0; emitted < total; emitted++) {
      var bestIndex = -1;
      DateTime? bestTs;
      WeftMessage? best;

      for (var i = 0; i < lists.length; i++) {
        if (cursors[i] >= lists[i].length) continue;
        final candidate = lists[i][cursors[i]];
        final ts = _sources[i].effectiveTimestamp(candidate);

        if (bestTs == null || ts.isAfter(bestTs)) {
          bestIndex = i;
          bestTs = ts;
          best = candidate;
        } else if (ts.isAtSameMomentAs(bestTs) &&
            _tieBreak(candidate, best!) < 0) {
          bestIndex = i;
          best = candidate;
        }
      }

      if (bestIndex < 0) break;
      out.add(lists[bestIndex][cursors[bestIndex]]);
      cursors[bestIndex]++;
    }
    return out;
  }

  /// Deterministic ordering for equal timestamps *across* sources, so the same
  /// set of messages always renders in the same order on every device.
  ///
  /// Ordering *within* a source is never decided here: each source contributes
  /// its messages in its own order, and for a Matrix room that stream order is
  /// authoritative for events sharing an `origin_server_ts`. The [eventId]
  /// comparison is therefore only a defensive fallback for the pathological
  /// case of two sources reporting the same room.
  static int _tieBreak(WeftMessage a, WeftMessage b) {
    final byRoom = a.roomId.compareTo(b.roomId);
    if (byRoom != 0) return byRoom;
    return a.eventId.compareTo(b.eventId);
  }
}
