import 'package:flutter/foundation.dart' show Listenable;
import 'package:weft_domain/weft_domain.dart';

import '../services/contacts/contact_book.dart';
import '../services/occasions/occasions.dart' show YearlyDate;

/// Asks the address book about whoever a conversation is with.
///
/// A narrow interface for the reason `GroupPhotoEditor` gives: only the
/// repositories that match titles against the address book can answer, and
/// the fakes that `implements ChatRepository` should not each grow a method
/// they would answer with nothing. Asked as `repository is
/// DeviceContactFinder`; anything else has no address book.
abstract interface class DeviceContactFinder {
  /// What the address book says about the birthday of the person [chat] is
  /// with, or null: matched by the numbers and accounts of every network in
  /// the chat, and by its name only as an offer. Always null for a group.
  ///
  /// A number the networks have not said yet is asked for; [contactChanges]
  /// tells when it is there.
  ContactBirthday? contactBirthdayFor(Chat chat);

  /// Whom [chat] is with, by all that is known of them; see
  /// [ContactBook.whoIs].
  ContactIdentity whoIs(Chat chat, {YearlyDate? birthday});

  /// Whether a number that was asked for is still to come. [contactChanges]
  /// tells when none is any more.
  bool get numbersAwaited;

  /// Fires when an answer given here may be another one now.
  Listenable get contactChanges;
}
