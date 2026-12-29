import 'package:flutter/foundation.dart';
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

  void clear() => _settings.remove(WeftSettings.separatedChats);
}
