import 'package:weft_domain/weft_domain.dart';

import '../services/contacts/contact_book.dart';

/// Finds the address-book entry a conversation is with.
///
/// A narrow interface for the reason `GroupPhotoEditor` gives: only the
/// repositories that match titles against the address book can answer, and
/// the fakes that `implements ChatRepository` should not each grow a method
/// they would answer with nothing. Asked as `repository is
/// DeviceContactFinder`; anything else has no address book.
abstract interface class DeviceContactFinder {
  /// The address-book entry the person [chat] is with, matched by phone
  /// number the way titles are, or null — always null for a group, and while
  /// the address book is not in use.
  DeviceContact? deviceContactFor(Chat chat);
}
