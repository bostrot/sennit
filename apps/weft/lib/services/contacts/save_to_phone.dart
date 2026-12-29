import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../data/direct_peer.dart' show isNamedByNetwork;

/// What Sennit knows about a person that belongs in a phone's address book.
///
/// Built from the person's handles: every number and address a bridge told
/// Sennit, and the usernames that a person could look up on the network
/// itself. Opaque account ids — Discord snowflakes, Signal UUIDs — stay out,
/// because a row nobody can read is clutter in someone's contacts.
@immutable
class PhoneContactDraft {
  const PhoneContactDraft({
    required this.name,
    this.phones = const [],
    this.emails = const [],
    this.profiles = const [],
  });

  /// [name] and what [handles] carry, each value once.
  ///
  /// What an account is called counts only where [ownId]'s own bridge, or this
  /// phone, named it.
  factory PhoneContactDraft.fromHandles(
    String name,
    Iterable<NetworkHandle> handles, {
    required String? ownId,
  }) {
    final phones = <String>{};
    final emails = <String>{};
    final profiles = <String, ({String service, String username})>{};
    for (final handle in handles) {
      final named = isNamedByNetwork(handle, ownId: ownId);
      final phone = handle.phoneE164 ?? (named ? _phoneOf(handle) : null);
      if (phone != null) phones.add(phone);
      final email = handle.email ?? (named ? _emailOf(handle) : null);
      if (email != null) emails.add(email.toLowerCase());
      final username = named || handle.network == ChatNetwork.matrix
          ? _usernameOf(handle)
          : null;
      if (username != null) {
        profiles['${handle.network.id}:$username'] = (
          service: handle.network.label,
          username: username,
        );
      }
    }
    return PhoneContactDraft(
      name: name.trim(),
      phones: phones.toList(),
      emails: emails.toList(),
      profiles: profiles.values.toList(),
    );
  }

  final String name;

  /// E.164 numbers.
  final List<String> phones;
  final List<String> emails;

  /// A username and the network it is on, e.g. `alice` on Telegram.
  final List<({String service, String username})> profiles;

  /// What the platform channel is sent.
  Map<String, Object?> toWire() => {
    'name': name,
    'phones': phones,
    'emails': emails,
    'profiles': [
      for (final p in profiles) {'service': p.service, 'username': p.username},
    ],
  };

  static final _phonePattern = RegExp(r'^\+[0-9]{6,15}$');

  /// A number the network itself identifies the person by.
  static String? _phoneOf(NetworkHandle handle) {
    final id = handle.remoteId.trim();
    return switch (handle.network) {
      ChatNetwork.sms ||
      ChatNetwork.gmessages ||
      ChatNetwork.imessage ||
      ChatNetwork.whatsapp ||
      ChatNetwork.signal when _phonePattern.hasMatch(id) => id,
      _ => null,
    };
  }

  static String? _emailOf(NetworkHandle handle) {
    final id = handle.remoteId.trim();
    return switch (handle.network) {
      ChatNetwork.email || ChatNetwork.imessage
          when RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(id) =>
        id,
      _ => null,
    };
  }

  /// Something that reads like a name a person chose: letters first, then
  /// letters, digits, dots, dashes or underscores. A Slack, LinkedIn or
  /// Mattermost id would pass that too, which is why only networks whose
  /// bridges may name a person by username are asked.
  static final _usernamePattern = RegExp(r'^[A-Za-z][A-Za-z0-9._-]{1,63}$');

  static String? _usernameOf(NetworkHandle handle) {
    if (handle.network == ChatNetwork.matrix) {
      final id = handle.matrixUserId.trim();
      return id.startsWith('@') && id.contains(':') ? id : null;
    }
    final id = handle.remoteId.trim().replaceFirst(RegExp('^@'), '');
    return switch (handle.network) {
      ChatNetwork.telegram ||
      ChatNetwork.instagram ||
      ChatNetwork.twitter ||
      ChatNetwork.bluesky when _usernamePattern.hasMatch(id) => id,
      _ => null,
    };
  }
}

/// Whether this platform has a system contact editor Sennit can hand a
/// [PhoneContactDraft] to.
///
/// Android's contacts app and iOS's contact card both take one without any
/// contacts permission. Desktops and the browser have no such sheet.
bool get phoneContactSaveSupported =>
    !kIsWeb &&
    switch (defaultTargetPlatform) {
      TargetPlatform.android || TargetPlatform.iOS => true,
      _ => false,
    };

/// The system contact UI. An interface so tests need no platform.
abstract class PhoneContactSaver {
  /// Opens the system editor for a new contact filled in from [draft].
  /// Answers whether it could be opened.
  Future<bool> createNew(PhoneContactDraft draft);

  /// Opens the system's way of adding [draft] to a contact the person picks.
  /// Answers whether it could be opened.
  Future<bool> addToExisting(PhoneContactDraft draft);
}

/// `com.bostrot.weft/save_contact`: ContactSaveChannel.kt and
/// `WeftSaveContact` in the iOS AppDelegate.
class ChannelPhoneContactSaver implements PhoneContactSaver {
  const ChannelPhoneContactSaver();

  static const _channel = MethodChannel('com.bostrot.weft/save_contact');

  @override
  Future<bool> createNew(PhoneContactDraft draft) =>
      _invoke('createNew', draft);

  @override
  Future<bool> addToExisting(PhoneContactDraft draft) =>
      _invoke('addToExisting', draft);

  Future<bool> _invoke(String method, PhoneContactDraft draft) async {
    try {
      return await _channel.invokeMethod<bool>(method, draft.toWire()) ?? false;
    } on PlatformException catch (error) {
      debugPrint('weft: could not open the contact editor: $error');
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}

final phoneContactSaverProvider = Provider<PhoneContactSaver>(
  (ref) => const ChannelPhoneContactSaver(),
);
