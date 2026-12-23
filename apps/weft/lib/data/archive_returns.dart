import 'dart:math' as math;

import 'package:weft_store/weft_store.dart';

/// When an archived chat comes back to the inbox.
///
/// The archive is Matrix's `m.lowpriority` tag on each of the chat's rooms:
/// account data, so it is the same on every device, other Matrix apps show
/// it, and a bridge sets it for a chat archived on the network itself. A
/// message newer than the moment of archiving takes the tag off again.
///
/// That moment travels inside the tag, as its `order`, so every device
/// decides from the same two facts and there is nothing to disagree about:
/// a device only ever *removes* the tag, removing it twice changes nothing,
/// and no device puts it back. A custom field beside `order` would read
/// better, but not every homeserver keeps one.
///
/// It is the time of the newest event the chat held, not the clock of the
/// device: a phone two minutes slow would otherwise see the unread message
/// that is already there as a new one.
double archiveOrderFor(DateTime newest) =>
    newest.millisecondsSinceEpoch / _orderScale;

/// The moment [order] stands for, or null when it is not one Sennit wrote:
/// another app's position in a list, or no order at all.
DateTime? archivedAtFrom(double? order, {required DateTime now}) {
  if (order == null) return null;
  final ms = (order * _orderScale).round();
  if (ms < _earliest) return null;
  final at = DateTime.fromMillisecondsSinceEpoch(ms);
  return at.isAfter(now.add(const Duration(days: 1))) ? null : at;
}

/// Puts today's milliseconds inside the `[0, 1]` Matrix gives an order.
const double _orderScale = 1e13;

/// 2020: before Sennit, so an order below it is not one of its own.
const int _earliest = 1577836800000;

/// How far each archived room has been looked at on this device.
///
/// Two uses. A chat archived by another app or the network carries no moment,
/// so what it held when this device first saw it archived stands in. And a
/// message that was let pass — the chat was muted, the setting kept it — must
/// not bring the chat back later, when only the setting changed.
class ArchiveSeen {
  ArchiveSeen._(this._settings, this._rooms);

  /// Read afresh for each pass: a process woken by a push writes it too.
  factory ArchiveSeen.read(SettingsStore? settings) {
    final rooms = <String, int>{};
    for (final MapEntry(:key, :value)
        in (settings?.getJson(WeftSettings.archiveSeen) ?? const {}).entries) {
      if (value is int) rooms[key] = value;
    }
    return ArchiveSeen._(settings, rooms);
  }

  final SettingsStore? _settings;
  final Map<String, int> _rooms;
  bool _changed = false;

  DateTime? operator [](String roomId) => switch (_rooms[roomId]) {
    null => null,
    final ms => DateTime.fromMillisecondsSinceEpoch(ms),
  };

  /// Everything in [roomId] up to [at] is dealt with.
  void note(String roomId, DateTime at) {
    final before = _rooms[roomId];
    final next = math.max(before ?? 0, at.millisecondsSinceEpoch);
    if (next == before) return;
    _rooms[roomId] = next;
    _changed = true;
  }

  /// Forgets rooms that are no longer archived.
  void retainOnly(Set<String> roomIds) {
    final before = _rooms.length;
    _rooms.removeWhere((id, _) => !roomIds.contains(id));
    if (_rooms.length != before) _changed = true;
  }

  void write() {
    if (!_changed) return;
    _changed = false;
    _settings?.setJson(WeftSettings.archiveSeen, _rooms);
  }
}
