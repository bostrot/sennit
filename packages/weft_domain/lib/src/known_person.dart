import 'package:meta/meta.dart';

/// A merged contact, as the user knows them: the name and picture their own
/// chat shows, whichever of their accounts is asked about.
@immutable
class KnownPerson {
  const KnownPerson({
    required this.contactId,
    required this.name,
    this.avatarUrl,
  });

  final String contactId;
  final String name;

  /// Null when none of their accounts has a picture.
  final String? avatarUrl;

  @override
  bool operator ==(Object other) =>
      other is KnownPerson &&
      other.contactId == contactId &&
      other.name == name &&
      other.avatarUrl == avatarUrl;

  @override
  int get hashCode => Object.hash(contactId, name, avatarUrl);

  @override
  String toString() => 'KnownPerson($contactId)';
}

/// The merged contact the account [userId] belongs to, or null.
///
/// The one rule for what a person is called inside a group: a merged contact
/// goes by the contact's name and picture, everybody else by what the group's
/// own member entry says. Answered from recorded merges only, never from two
/// names looking alike.
///
/// What it answers is the user's own naming and stays on the device: nothing
/// that is sent, forwarded or edited may carry it.
typedef PeopleLookup = KnownPerson? Function(String userId);

/// The lookup that knows nobody.
KnownPerson? nobodyKnown(String userId) => null;
