import 'package:flutter/foundation.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/device_contact_finder.dart';
import 'package:weft/services/contacts/contact_book.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

/// The number the address book finds Anna by. Invented, as all of it.
const annaNumber = '+4915100012345';

/// The demo account on a phone with an address book, which knows its chat
/// with Anna by [annaNumber].
class AddressBookRepository extends DemoChatRepository
    implements DeviceContactFinder {
  AddressBookRepository() : super(uploadTick: Duration.zero);

  static const anna = 'merged:anna';

  final ValueNotifier<int> _changes = ValueNotifier(0);
  ContactBook _book = ContactBook.empty;

  /// How often somebody asked for messages.
  int timelinesRead = 0;

  @override
  void setDeviceContacts(ContactBook contacts) {
    if (contacts == _book) return;
    _book = contacts;
    _changes.value++;
  }

  @override
  Listenable get contactChanges => _changes;

  @override
  ContactBirthday? contactBirthdayFor(Chat chat) => chat.id == anna
      ? _book.birthdayOf(phones: [annaNumber], name: chat.title)
      : null;

  @override
  Future<MergedTimeline> timelineFor(String chatId) {
    timelinesRead++;
    return super.timelineFor(chatId);
  }
}
