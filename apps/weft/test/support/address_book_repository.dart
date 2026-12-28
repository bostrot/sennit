import 'package:flutter/foundation.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/device_contact_finder.dart';
import 'package:weft/services/contacts/contact_book.dart';
import 'package:weft/services/occasions/occasions.dart' show YearlyDate;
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

  /// The chats the address book can find, by number.
  final Map<String, String> numbers = {anna: annaNumber};

  /// When a chat was used last, where a test says so, by chat id.
  final Map<String, DateTime> used = {};

  /// What was sent, by chat id. Goes nowhere.
  final List<(String, String)> sent = [];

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
  ContactBirthday? contactBirthdayFor(Chat chat) => switch (numbers[chat.id]) {
    final number? => _book.birthdayOf(phones: [number], name: chat.title),
    null => null,
  };

  @override
  Set<String> contactsOf(Chat chat, {YearlyDate? birthday}) => _book.contactsOf(
    phones: [?numbers[chat.id]],
    name: chat.title,
    birthday: birthday,
  );

  @override
  Stream<List<Chat>> watchChats() => super.watchChats().map(
    (chats) => [
      for (final chat in chats)
        if (used[chat.id] case final at?)
          chat.copyWith(
            lastMessage: WeftMessage(
              eventId: '\$used_${chat.id}',
              roomId: chat.roomIds.first,
              network: chat.sources.first.network,
              senderId: '@somebody:example.org',
              senderName: 'Somebody',
              timestamp: at,
              kind: MessageKind.text,
              isOwn: false,
              body: 'Hello',
            ),
          )
        else
          chat,
    ],
  );

  @override
  Future<void> send(String chatId, String body, {ChatNetwork? via}) async =>
      sent.add((chatId, body));

  @override
  Future<MergedTimeline> timelineFor(String chatId) {
    timelinesRead++;
    return super.timelineFor(chatId);
  }
}
