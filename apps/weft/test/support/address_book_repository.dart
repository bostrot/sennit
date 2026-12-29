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

  /// The chats the address book finds by an account instead, by chat id.
  final Map<String, String> accounts = {};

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

  /// Whether numbers are still being looked up.
  @override
  bool numbersAwaited = false;

  /// The number of [chat] was looked up; null if it has none.
  void numberAnswered(String chat, String? number) {
    numbersAwaited = false;
    if (number != null) numbers[chat] = number;
    _changes.value++;
  }

  /// Chats not answered yet, with somebody unknown.
  final Set<String> requests = {};

  /// Chats in the archive.
  final Set<String> archived = {};

  @override
  Listenable get contactChanges => _changes;

  @override
  ContactBirthday? contactBirthdayFor(Chat chat) =>
      numbers.containsKey(chat.id) || accounts.containsKey(chat.id)
      ? _book.birthdayOf(
          phones: [?numbers[chat.id]],
          accounts: [?accounts[chat.id]],
          name: chat.title,
        )
      : null;

  @override
  ContactIdentity whoIs(Chat chat, {YearlyDate? birthday}) => _book.whoIs(
    phones: [?numbers[chat.id]],
    accounts: [?accounts[chat.id]],
    name: chat.title,
    birthday: birthday,
  );

  @override
  Stream<List<Chat>> watchChats() => super.watchChats().map(
    (chats) => [
      for (final chat in chats)
        if (used[chat.id] case final at?)
          chat.copyWith(
            archived: archived.contains(chat.id),
            request: requests.contains(chat.id)
                ? ChatRequestState.pending
                : null,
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
