import 'package:weft_domain/weft_domain.dart';

import 'chat_repository.dart';

/// The merged contacts, looked up by any of their accounts.
///
/// A narrow interface for the reason `ThreadReader` is one: the many fakes
/// that `implements ChatRepository` have nobody to name. Everything the
/// repository hands out — messages, member lists, who is typing — already
/// carries these names; this is for what is only known by a user id.
abstract interface class PeopleDirectory {
  /// See [PeopleLookup].
  KnownPerson? personFor(String userId);

  /// Moves whenever an answer of [personFor] may have changed.
  int get peopleRevision;

  /// Everyone [personFor] knows, by account.
  Map<String, KnownPerson> get people;
}

/// [PeopleDirectory]'s questions, asked of any repository.
extension KnowingPeople on ChatRepository {
  PeopleDirectory? get _directory => switch (this) {
    final PeopleDirectory directory => directory,
    _ => null,
  };

  PeopleLookup get peopleLookup => _directory?.personFor ?? nobodyKnown;

  int get peopleRevisionOrZero => _directory?.peopleRevision ?? 0;

  Map<String, KnownPerson> get peopleOrNone => _directory?.people ?? const {};
}
