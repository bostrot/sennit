import 'dart:collection' show LinkedHashSet;
import 'dart:convert' show utf8;

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';

import 'occasions.dart';

/// Who gets a birthday greeting, where, and whether by itself.
///
/// The whole rule, which `contact_greetings_test.dart` goes through case by
/// case. In doubt nothing is sent: a greeting that was only prepared can still
/// be sent, one that went to the wrong person cannot be taken back.
///
/// 1. **A birthday the user typed belongs to its chat.** It is shown, reminded
///    of and greeted there and nowhere else, without a question.
/// 2. Chats with different typed days are with different people. The same
///    typed day in two chats of one person — one contact, one number, or one
///    name — is one birthday: one greeting, in the chat used last.
/// 3. **A birthday out of the address book** is sent by itself only after the
///    user said yes to this contact with this date in this chat, and only if
///    - the contact clearly is one person: all its chats whose number is known
///      have the same one;
///    - nothing was typed in any chat of that contact, nor of another contact
///      of that name;
///    - the address book is being read on this device, now;
///    - no chat whose number nobody knows has the same birthday typed: it may
///      be the same person.
///
///    Otherwise it is only prepared. Its greeting, too, goes to the chat used
///    last, and two contacts with one name and one birthday are one person.
/// 4. A contact with several numbers in several chats may be several people,
///    "Mum and Dad". Its birthday is only offered in those chats: nothing
///    happens before the user takes it over in one, and then it is prepared,
///    never sent. A chat counts here also when nothing happens in it itself:
///    its number is another contact's too, "Mum", and nobody can say which of
///    the two it is with; the birthday is typed in a further chat with the
///    same person; the user removed it there; or it is a message request.
///    A chat found by its account, without a number, that may be with somebody
///    else than the contact's other chats is only offered it as well, but
///    leaves those as they are.
/// 5. Where a chat with the same person has a typed birthday, the contact's is
///    left alone.
/// 6. An archived chat is passed over for the next one used; if all are
///    archived, the greeting is only prepared.
/// 7. While numbers are being looked up, whatever they could change waits, for
///    a limited time. After that a contact's birthday is only prepared, and a
///    typed one goes out.
/// 8. Nobody gets a second greeting by itself within a year; see
///    [planOccasions].
({List<BirthdayPerson> people, Set<String> offered}) peopleWithBirthdays(
  Iterable<BirthdayChat> chats, {
  bool contactsReadable = true,
}) {
  final typed = <BirthdayChat>[];
  final others = <BirthdayChat>[];
  final undecided = <BirthdayChat>[];
  final byDay = <String, List<BirthdayChat>>{};
  final typedBy = <String, List<BirthdayChat>>{};
  for (final chat in chats) {
    if (chat.origin == BirthdayOrigin.undecided) {
      undecided.add(chat);
      continue;
    }
    (chat.origin == BirthdayOrigin.typed ? typed : others).add(chat);
    (byDay[chat.day] ??= []).add(chat);
    if (chat.origin != BirthdayOrigin.typed) continue;
    for (final key in chat.keys) {
      (typedBy[key] ??= []).add(chat);
    }
  }
  final people = <BirthdayPerson>[];
  final offered = <String>{};

  /// The chats of a typed birthday the contact's is left alone in.
  final leftAlone = <BirthdayChat, List<Chat>>{};

  /// Chats nothing is decided about below, which still say whether a contact
  /// may be several people.
  final counted = [...undecided];
  final free = <BirthdayChat>[];
  for (final chat in others) {
    final near = {for (final key in chat.keys) ...?typedBy[key]};
    if (near.isEmpty) {
      free.add(chat);
      continue;
    }
    counted.add(chat);
    final same = near.where((t) => !_mayDiffer(t, chat));
    if (same.isNotEmpty) {
      for (final typed in same) {
        (leftAlone[typed] ??= []).add(chat.chat);
      }
    } else if (chat.origin == BirthdayOrigin.contact) {
      offered.add(chat.chat.id);
    } else {
      people.add(_person([chat], maySend: false));
    }
  }

  // The day is part of every key: another day is another person.
  for (final group in _together(
    typed,
    (chat) => [for (final key in chat.keys) '$key|${chat.day}'],
  )) {
    final alone = {for (final chat in group) ...?leftAlone[chat]};
    final numberless = group.any((chat) => chat.numbers.isEmpty);
    people.add(
      _person(
        group,
        alsoIn: alone,
        maySend: true,
        needsNumbers: byDay[group.first.day]!.any(
          (chat) =>
              (numberless || chat.numbers.isEmpty) &&
              !group.contains(chat) &&
              !alone.contains(chat.chat),
        ),
      ),
    );
  }

  void onlyOffer(Iterable<BirthdayChat> chats) {
    offered.addAll([
      for (final chat in chats)
        if (chat.origin == BirthdayOrigin.contact) chat.chat.id,
    ]);
    for (final taken in _together(
      chats.where((chat) => chat.origin == BirthdayOrigin.takenOver),
      (chat) => chat.numbers,
    )) {
      people.add(_person(taken, maySend: false));
    }
  }

  // Without a number a chat says nothing about whom the others are with.
  final numbered = <BirthdayChat>[];
  final unclear = <BirthdayChat>[];
  for (final chat in free) {
    final mayBeAnother =
        chat.numbers.isEmpty &&
        free
            .followedBy(counted)
            .any((other) => other != chat && _mayDiffer(other, chat));
    (mayBeAnother ? unclear : numbered).add(chat);
  }
  onlyOffer(unclear);
  counted.removeWhere((chat) => chat.numbers.isEmpty);

  for (final group in _together(numbered, (chat) => chat.keys)) {
    if (_severalPeople(group, counted)) {
      onlyOffer(group);
      continue;
    }
    final day = group.first.day;
    final names = {for (final chat in group) ...chat.names};
    final typedNearby = typed.any(
      (t) => t.names.any(names.contains) || (t.numbers.isEmpty && t.day == day),
    );
    people.add(
      _person(
        group,
        maySend:
            !typedNearby &&
            group.any((chat) => chat.contacts.isNotEmpty) &&
            group.every(
              (chat) =>
                  chat.day == day &&
                  (contactsReadable || chat.origin == BirthdayOrigin.contact),
            ),
        needsNumbers: true,
      ),
    );
  }
  return (people: people, offered: offered);
}

/// Whether two chats have a contact in common and yet may be with two people:
/// it was not one number that led to it.
bool _mayDiffer(BirthdayChat a, BirthdayChat b) =>
    a.candidates.any(b.candidates.contains) &&
    !a.numbers.any(b.numbers.contains);

/// Whether [group] may be several people, by itself or going by the
/// [others].
bool _severalPeople(List<BirthdayChat> group, List<BirthdayChat> others) {
  for (final (index, a) in group.indexed) {
    for (final b in group.skip(index + 1).followedBy(others)) {
      if (_mayDiffer(a, b)) return true;
    }
  }
  return false;
}

/// [chats] put together where they have one of [keysOf] in common, also by
/// way of a third.
Iterable<List<BirthdayChat>> _together(
  Iterable<BirthdayChat> chats,
  Iterable<String> Function(BirthdayChat) keysOf,
) {
  final groups = LinkedHashSet<List<BirthdayChat>>.identity();
  final groupOf = <String, List<BirthdayChat>>{};
  for (final chat in chats) {
    var group = [chat];
    for (final key in keysOf(chat)) {
      final other = groupOf[key];
      if (other == null || identical(other, group)) continue;
      other.addAll(group);
      groups.remove(group);
      group = other;
    }
    groups.add(group);
    for (final member in group) {
      for (final key in keysOf(member)) {
        groupOf[key] = group;
      }
    }
  }
  return groups;
}

BirthdayPerson _person(
  List<BirthdayChat> group, {
  required bool maySend,
  bool needsNumbers = false,
  Iterable<Chat> alsoIn = const [],
}) {
  int lastUsed(BirthdayChat a, BirthdayChat b) {
    if (a.chat.archived != b.chat.archived) return a.chat.archived ? 1 : -1;
    final (atA, atB) = (a.chat.lastActivityAt, b.chat.lastActivityAt);
    if (atA != atB) {
      if (atA == null) return 1;
      if (atB == null) return -1;
      return atB.compareTo(atA);
    }
    return a.chat.id.compareTo(b.chat.id);
  }

  final chats = [...group]..sort(lastUsed);
  // Taken over with a tap goes before what the contact says by now.
  final said =
      chats.firstWhereOrNull((c) => c.origin != BirthdayOrigin.contact) ??
      chats.first;
  return BirthdayPerson(
    chats: [for (final entry in chats) entry.chat],
    alsoIn: [...alsoIn],
    date: said.date,
    source: said.origin == BirthdayOrigin.typed
        ? BirthdaySource.manual
        : BirthdaySource.contacts,
    contacts: {for (final entry in chats) ...entry.contacts},
    maySend: maySend && !chats.first.chat.archived,
    needsNumbers: needsNumbers,
  );
}

/// Where a person's birthday came from.
enum BirthdaySource { manual, contacts }

/// How a chat came by its birthday.
enum BirthdayOrigin {
  /// Typed in by the user, in this chat.
  typed,

  /// Offered from the address book and taken over in this chat with a tap.
  takenOver,

  /// What the address book says by itself.
  contact,

  /// What the address book says, but perhaps about somebody else, or where the
  /// user does not want it. Nothing happens in this chat; it only counts for
  /// whom the others are with.
  undecided,
}

/// A chat with a birthday, and what is known about whom it is with.
class BirthdayChat {
  BirthdayChat({
    required this.chat,
    required this.date,
    required this.origin,
    this.contacts = const {},
    this.candidates = const {},
    this.names = const {},
    this.numbers = const {},
  });

  final Chat chat;
  final YearlyDate date;
  final BirthdayOrigin origin;

  /// The contacts it is with, those it may be with, their names and the
  /// chat's, and its numbers; see `ContactBook.whoIs`. Without [numbers]
  /// nobody knows them.
  final Set<String> contacts;
  final Set<String> candidates;
  final Set<String> names;
  final Set<String> numbers;

  /// [date] whatever the year: one of two may lack it.
  late final String day = date.withYear(null).encode();

  /// What it has in common with another chat with the same person.
  late final List<String> keys = [
    for (final contact in candidates) 'contact|$contact',
    for (final number in numbers) 'number|$number',
    for (final name in names) 'name|$name|$day',
  ];
}

/// Somebody whose birthday is known; see [peopleWithBirthdays].
@immutable
class BirthdayPerson {
  const BirthdayPerson({
    required this.chats,
    required this.date,
    required this.source,
    this.contacts = const {},
    this.alsoIn = const [],
    this.maySend = true,
    this.needsNumbers = false,
  });

  /// The chats the birthday is known in, never empty: the one used last first,
  /// archived ones at the end.
  final List<Chat> chats;

  /// Other chats with them, where nothing happens on the day.
  final List<Chat> alsoIn;

  final YearlyDate date;
  final BirthdaySource source;

  /// Which contacts they are, one of them entered twice.
  final Set<String> contacts;

  /// Whether they may be greeted automatically at all: if it is a contact's
  /// birthday, after a yes. Otherwise there is no point in asking.
  final bool maySend;

  /// Whether a number still being looked up could change any of this.
  final bool needsNumbers;

  /// Where they are greeted.
  Chat get chat => chats.first;
  String get title => chat.title;

  Iterable<Chat> get everyChat => chats.followedBy(alsoIn);

  /// Whether the settings have them greeted automatically. Settings made in
  /// one chat with them are about them.
  bool sendsAutomatically(OccasionSettings settings) =>
      !everyChat.any((chat) => settings.manualOnlyChats.contains(chat.id)) &&
      chats.any((chat) => settings.sendsAutomatically(chat.id));
}

/// Whom the user lets Sennit greet automatically although their birthday is
/// out of the address book; see `WeftSettings.contactGreetings`.
///
/// An answer is about one contact and one date, kept as a digest of the two:
/// with another contact behind the same number, or another date, it is no
/// answer any more. A yes is also about the chats there were with them, and
/// no answer for a further one: that may be with somebody else on the same
/// card. A no is one wherever they are.
class ContactGreetings {
  const ContactGreetings({this.yes = const {}, this.no = const {}});

  factory ContactGreetings.fromJson(Map<String, Object?>? json) {
    Set<String> keys(String key) => switch (json?[key]) {
      final List<Object?> raw => {...raw.whereType<String>()},
      _ => const {},
    };
    return ContactGreetings(yes: keys('yes'), no: keys('no'));
  }

  static String _digest(String text) =>
      sha256.convert(utf8.encode(text)).toString().substring(0, 24);

  static Set<String> _keysOf(BirthdayPerson person) => {
    for (final contact in person.contacts)
      _digest('$contact\n${person.date.encode()}'),
  };

  static Set<String> _roomsOf(Iterable<Chat> chats) => {
    for (final chat in chats)
      for (final room in chat.roomIds) _digest(room),
  };

  /// Per contact and date, a dot and one of the rooms the yes was given for.
  final Set<String> yes;
  final Set<String> no;

  /// The answer for [person], who is greeted in [BirthdayPerson.chat]: null
  /// when nobody asked about it yet. A contact entered twice and answered
  /// differently is a no.
  bool? of(BirthdayPerson person) {
    final keys = _keysOf(person);
    if (keys.any(no.contains)) return false;
    final rooms = _roomsOf([person.chat]);
    return rooms.isNotEmpty &&
            keys.any((key) => rooms.every((room) => yes.contains('$key.$room')))
        ? true
        : null;
  }

  /// [answer] for [people]; null forgets theirs.
  ContactGreetings answered(
    Iterable<BirthdayPerson> people, {
    required bool? answer,
  }) {
    final keys = {for (final person in people) ..._keysOf(person)};
    return ContactGreetings(
      yes: {
        for (final said in yes)
          if (!keys.contains(said.split('.').first)) said,
        if (answer ?? false)
          for (final person in people)
            for (final key in _keysOf(person))
              for (final room in _roomsOf(person.chats)) '$key.$room',
      },
      no: {...no.difference(keys), if (!(answer ?? true)) ...keys},
    );
  }

  Map<String, Object?> toJson() => {
    'yes': [...yes]..sort(),
    'no': [...no]..sort(),
  };
}
