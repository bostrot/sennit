import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

/// A chat that was merged with a contact by itself once and is on its own
/// again.
@immutable
class SeparatedChat {
  const SeparatedChat({
    required this.id,
    required this.from,
    required this.name,
  });

  /// The full Matrix address of whom the chat is with.
  final String id;

  /// The handle it had been merged with.
  final String from;
  final String name;

  /// The name with the address that tells two of the same name apart, kept
  /// together where the text runs right to left.
  String get label =>
      name == id ? '\u2066$id\u2069' : '$name (\u2066$id\u2069)';

  Map<String, Object?> _toJson() => {'id': id, 'from': from, 'name': name};

  static SeparatedChat? _fromJson(Object? json) => switch (json) {
    {
      'id': final String id,
      'from': final String from,
      'name': final String name,
    } =>
      SeparatedChat(id: id, from: from, name: name),
    _ => null,
  };
}

/// What was taken out of a contact, and what is left of that.
///
/// [rooms] are the chat's own, [contactRooms] and [contactNetworks] those the
/// contact still has. [mergedId] is the id the merged chat had, and [onlyChat]
/// the chat the contact goes on in where that id is gone, since a contact with
/// one chat left is listed as that chat.
typedef Separation = ({
  Set<String> rooms,
  Set<String> contactRooms,
  Set<ChatNetwork> contactNetworks,
  String mergedId,
  String? onlyChat,
});

/// The chats taken out of a contact that the user has not read about yet.
/// This device's own: each says it where it did it.
class SeparatedChats {
  const SeparatedChats(this._settings);

  final SettingsStore _settings;

  List<SeparatedChat> get all => [
    if (_settings.getJson(WeftSettings.separatedChats)?['chats']
        case final List<Object?> chats)
      for (final chat in chats) ?SeparatedChat._fromJson(chat),
  ];

  void add(Iterable<SeparatedChat> chats) {
    final byId = {
      for (final chat in [...all, ...chats]) chat.id: chat,
    };
    _settings.setJson(WeftSettings.separatedChats, {
      'chats': [for (final chat in byId.values) chat._toJson()],
    });
  }

  /// The pairs this device took apart itself and whose shared settings it has
  /// yet to tidy up: who left, by `pairKey`. With [unsure] among them the user
  /// has not said who does not belong.
  static const String unsure = '?';

  /// With this among them a merge was taken back: both had everything given
  /// back to them, and there is nothing to tidy up.
  static const String undone = '!';

  Map<String, Set<String>> get own => {
    for (final MapEntry(:key, :value)
        in (_settings.getJson(WeftSettings.separatedOwn) ?? const {}).entries)
      if (value is List) key: {...value.whereType<String>()},
  };
  set own(Map<String, Set<String>> pairs) => pairs.isEmpty
      ? _settings.remove(WeftSettings.separatedOwn)
      : _settings.setJson(WeftSettings.separatedOwn, {
          for (final MapEntry(:key, :value) in pairs.entries)
            key: value.toList(),
        });

  /// Who left the contact when [pair] was taken apart, as the device that did
  /// it says once the shared settings are tidied up. Null before that.
  Set<String>? leftBy(String pair) => _settings
      .getString('${WeftSettings.separatedPrefix}$pair')
      ?.split('|')
      .toSet();

  void setLeftBy(String pair, Set<String>? who) {
    final key = '${WeftSettings.separatedPrefix}$pair';
    who == null
        ? _settings.remove(key)
        : _settings.setString(key, (who.toList()..sort()).join('|'));
  }

  /// Who left when [pair] came apart, as far as any device has said, and
  /// whether nobody can say. Null while that is open.
  ({Set<String> who, bool unsure})? saidOf(String pair) {
    final left = leftBy(pair) ?? own[pair];
    if (left == null) return null;
    final who = left.difference(const {'', unsure, undone});
    return (who: who, unsure: who.isEmpty || left.contains(unsure));
  }

  /// The rooms each merged chat had that is not listed under its id any more,
  /// by that id. What is still open under it, or a link to it, must not turn
  /// into somebody else after a restart either.
  Map<String, List<String>> get former => _lists(WeftSettings.separatedFormer);
  set former(Map<String, List<String>> rooms) =>
      _setLists(WeftSettings.separatedFormer, rooms);

  /// The pairs that came apart without a word about who left, with the rooms
  /// of both. Until it comes nothing goes to either by itself.
  Map<String, List<String>> get open => _lists(WeftSettings.separatedOpen);
  set open(Map<String, List<String>> pairs) =>
      _setLists(WeftSettings.separatedOpen, pairs);

  /// What waits under the id of a merged chat that came apart until somebody
  /// says who of them the contact is, with the rooms it had.
  Map<String, List<String>> get waiting =>
      _lists(WeftSettings.separatedWaiting);
  set waiting(Map<String, List<String>> chats) =>
      _setLists(WeftSettings.separatedWaiting, chats);

  Map<String, List<String>> _lists(String key) => {
    for (final MapEntry(:key, :value)
        in (_settings.getJson(key) ?? const {}).entries)
      if (value is List) key: [...value.whereType<String>()],
  };

  void _setLists(String key, Map<String, List<String>> lists) =>
      lists.isEmpty ? _settings.remove(key) : _settings.setJson(key, lists);

  /// The pairs whose chats this device has tidied up after for itself, by
  /// `pairKey`.
  Set<String> get done => _strings(WeftSettings.separatedDone);
  set done(Set<String> pairs) => _set(WeftSettings.separatedDone, pairs);

  /// Before a room in [held]: only what was meant for the merged chat.
  static const String onlyMerged = '&';

  /// The rooms nothing scheduled may go to before the user says so again.
  Set<String> get held => _strings(WeftSettings.separatedHeld);
  set held(Set<String> rooms) => _set(WeftSettings.separatedHeld, rooms);

  /// Before a room in [released]: not what was due meanwhile.
  static const String notYetDue = '~';

  /// The rooms for which that was taken back.
  Set<String> get released => _strings(WeftSettings.separatedReleased);
  set released(Set<String> rooms) =>
      _set(WeftSettings.separatedReleased, rooms);

  /// Takes back that [pairs] were taken apart, or that they ever were.
  void forget(Set<String> pairs) {
    for (final pair in pairs) {
      if (leftBy(pair) != null) setLeftBy(pair, null);
    }
    if (pairs.any(own.containsKey)) {
      own = {...own}..removeWhere((pair, _) => pairs.contains(pair));
    }
    if (pairs.any(done.contains)) done = done.difference(pairs);
  }

  Set<String> _strings(String key) => switch (_settings.getJson(key)?['ids']) {
    final List<Object?> ids => {...ids.whereType<String>()},
    _ => const {},
  };

  void _set(String key, Set<String> ids) => ids.isEmpty
      ? _settings.remove(key)
      : _settings.setJson(key, {'ids': ids.toList()});

  void clear() => _settings.remove(WeftSettings.separatedChats);
}
