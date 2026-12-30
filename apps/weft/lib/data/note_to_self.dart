import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:matrix/matrix.dart' as sdk;

/// Account data naming the user's note to self, so every device opens the
/// same one: `{"room_id": "!…"}`.
const String kNoteToSelfType = 'com.bostrot.weft.note_to_self';

/// Set in the creation content of a note to self. It lasts as long as the room
/// and only its creator can set it, so a room whose device died before it
/// wrote [kNoteToSelfType], or one of two made at the same time, is still
/// known for what it is.
const String kNoteToSelfCreateKey = 'com.bostrot.weft.note_to_self';

/// Opens the user's chat with only themselves.
///
/// A narrow interface for the reason `ThreadReader` is one: the many fakes
/// that `implements ChatRepository` should not each grow methods they have no
/// use for.
abstract interface class NoteToSelfOpener {
  /// The chat id of the user's note to self, made now if there is none. [name]
  /// is what other Matrix apps show for it.
  Future<String> openNoteToSelf({required String name});

  /// What the user is called: their display name and the name in their id.
  Future<List<String>> ownNames();
}

/// Finds, makes and keeps the one note to self of a Matrix account.
class NoteToSelfRooms {
  NoteToSelfRooms(
    this._client, {
    this.settle = const Duration(seconds: 1),
    this.syncWait = const Duration(seconds: 30),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final sdk.Client _client;

  /// How long after writing the account data it is read again. Another device
  /// that looked before this one wrote has written by then, and the last
  /// write is the one both keep.
  final Duration settle;

  /// How long a room the server has may take to arrive here.
  final Duration syncWait;

  final DateTime Function() _now;

  /// How old a second note to self has to be before [tidy] leaves it. Until
  /// then the device that made it may still be deciding.
  static const Duration tidyAfter = Duration(minutes: 2);

  Future<String>? _opening;
  final Map<String, DateTime> _tidyAt = {};

  /// Whether [room] is a note to self: named by the account data, or made as
  /// one by this user, and nobody else in it. With somebody else in it, it is
  /// a chat like any other.
  bool isNote(sdk.Room room) =>
      (room.id == _known || _madeAsNote(room)) &&
      room.membership == sdk.Membership.join &&
      _alone(room);

  /// The room the account data names, as far as this device has heard.
  String? get _known =>
      _roomIdIn(_client.accountData[kNoteToSelfType]?.content);

  static String? _roomIdIn(Map<String, Object?>? content) {
    final id = content?['room_id'];
    return id is String && id.startsWith('!') ? id : null;
  }

  bool _madeAsNote(sdk.Room room) {
    final create = room.getState(sdk.EventTypes.RoomCreate);
    return create != null &&
        create.content[kNoteToSelfCreateKey] == true &&
        create.senderId == _client.userID;
  }

  bool _alone(sdk.Room room) {
    final joined = room.summary.mJoinedMemberCount;
    if (joined != null) {
      return joined + (room.summary.mInvitedMemberCount ?? 0) <= 1;
    }
    final members = room.states[sdk.EventTypes.RoomMember]?.values;
    return !(members ?? const <sdk.StrippedStateEvent>[]).any(
      (event) =>
          event.stateKey != _client.userID &&
          const {'join', 'invite'}.contains(event.content['membership']),
    );
  }

  bool _isHere(String? id) {
    final room = id == null ? null : _client.getRoomById(id);
    return room != null &&
        room.membership == sdk.Membership.join &&
        _alone(room);
  }

  /// The room id of the note to self, made now if there is none. Two taps ask
  /// once.
  Future<String> open({required String name}) =>
      _opening ??= _open(name).whenComplete(() => _opening = null);

  Future<String> _open(String name) async {
    await _client.roomsLoading;
    await _client.accountDataLoading;
    // The ordinary case, and it works without a connection.
    if (_known case final known? when _isHere(known)) return known;

    // This device may only not have heard yet. Any failure to ask ends here:
    // making a second one is worse than an error message.
    if (await _onServer() case final id?) return id;

    final made = _client.rooms.where(isNote).toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    if (made.firstOrNull case final room?) return _claim(room.id);

    final id = await _client.createRoom(
      name: name,
      preset: sdk.CreateRoomPreset.privateChat,
      visibility: sdk.Visibility.private,
      creationContent: {kNoteToSelfCreateKey: true},
      initialState: [
        sdk.StateEvent(
          type: sdk.EventTypes.Encryption,
          content: {
            'algorithm': sdk.Client.supportedGroupEncryptionAlgorithms.first,
          },
        ),
      ],
    );
    await _arrived(id);
    // Another device may have been quicker.
    if (await _onServer() case final other? when other != id) {
      await _leave(id);
      return other;
    }
    final kept = await _claim(id);
    // Made a moment ago and never shown: nothing can be in it.
    if (kept != id) await _leave(id);
    return kept;
  }

  /// Names [id] in the account data and returns the room that stays named.
  Future<String> _claim(String id) async {
    final content = {'room_id': id};
    await _client.setAccountData(_client.userID!, kNoteToSelfType, content);
    _remember(content);
    await Future<void>.delayed(settle);
    try {
      return await _onServer() ?? id;
    } on Object catch (error) {
      // Written, and only the second look failed. Sync brings a later write.
      debugPrint('weft: note to self not checked: ${error.runtimeType}');
      return id;
    }
  }

  /// The note to self the server knows, once this device has it too, or null
  /// when none is named, it was left, or somebody else is in it.
  Future<String?> _onServer() async {
    final id = await _recorded();
    if (id == null) return null;
    if (!(await _client.getJoinedRooms()).contains(id)) return null;
    await _arrived(id);
    return _isHere(id) ? id : null;
  }

  Future<String?> _recorded() async {
    try {
      final content = await _client.getAccountData(
        _client.userID!,
        kNoteToSelfType,
      );
      _remember(content);
      return _roomIdIn(content);
    } on sdk.MatrixException catch (error) {
      if (error.error == sdk.MatrixError.M_NOT_FOUND) return null;
      rethrow;
    }
  }

  void _remember(Map<String, Object?> content) =>
      _client.accountData[kNoteToSelfType] = sdk.BasicEvent(
        type: kNoteToSelfType,
        content: content,
      );

  Future<void> _arrived(String id) async {
    if (_client.getRoomById(id)?.membership == sdk.Membership.join) return;
    await _client.waitForRoomInSync(id, join: true).timeout(syncWait);
  }

  Future<void> _leave(String id) async {
    try {
      await _client.leaveRoom(id);
      await _client.forgetRoom(id);
    } on Object catch (error) {
      // Still there and still empty: [tidy] tries again.
      debugPrint('weft: spare note to self not left: ${error.runtimeType}');
    }
  }

  /// Leaves the spare ones among [rooms], the notes to self of this account,
  /// when two devices each made one.
  ///
  /// Only one with nothing in it. One that has a message stays in the chat
  /// list: a doubled chat is a nuisance, a lost note is a loss.
  Future<void> tidy(Iterable<String> rooms) async {
    final now = _now();
    final due = [
      for (final id in rooms)
        if (id != _known &&
            !_hasMessage(id) &&
            !(_tidyAt[id]?.isAfter(now) ?? false))
          id,
    ];
    if (due.isEmpty || _opening != null) return;
    for (final id in due) {
      _tidyAt[id] = now.add(tidyAfter);
    }
    try {
      final kept = await _recorded();
      if (!_isHere(kept)) return;
      for (final id in due) {
        if (id != kept && await _isSpare(id)) await _leave(id);
      }
    } on Object catch (error) {
      debugPrint('weft: notes to self not tidied: ${error.runtimeType}');
    }
  }

  /// Anything written here, also while it is still being sent.
  bool _hasMessage(String id) {
    final last = _client.getRoomById(id)?.lastEvent;
    return last != null &&
        last.stateKey == null &&
        // The SDK's stand-in while it asks for the last one.
        last.type != sdk.EventTypes.refreshingLastEvent;
  }

  Future<bool> _isSpare(String id) async {
    if (_hasMessage(id)) return false;
    const limit = 50;
    final events = (await _client.getRoomEvents(
      id,
      sdk.Direction.b,
      limit: limit,
    )).chunk;
    // Empty is no answer: a room has at least its creation.
    return events.isNotEmpty &&
        events.length < limit &&
        events.every(
          (event) =>
              event.stateKey != null &&
              _now().difference(event.originServerTs) >= tidyAfter,
        );
  }
}
