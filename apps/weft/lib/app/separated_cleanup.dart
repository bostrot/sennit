import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import '../services/contacts/separated_chats.dart';
import '../services/occasions/occasions.dart';
import 'before_merge.dart';
import 'broadcast_lists.dart';
import 'draft_providers.dart';
import 'occasion_providers.dart' show kOccasionSettingsKey;

/// Takes back what the user gave a contact from the chats in [separated],
/// which turned out not to be theirs.
///
/// A merged chat writes a nickname, a picture or a birthday under every room
/// it has, so a room that leaves it would go on under the contact's name. Only
/// what is the same as the contact's goes: anything else was given to that
/// chat itself. What it had before the merge comes back, where that is known.
/// The room also leaves the broadcast lists and gets no greeting.
///
/// All of these are the same on every device, so this is done once for all of
/// them: the user may have given the chat any of it again since.
void takeBackFromSeparated(SettingsStore settings, List<Separation> separated) {
  // Read once, before any of it is removed: two chats may be each other's
  // contact.
  final all = settings.all();
  for (final chat in separated) {
    for (final prefix in BeforeMerge.namePrefixes) {
      final given = {
        for (final id in {chat.mergedId, ...chat.contactRooms})
          ?all['$prefix$id'],
      };
      for (final room in chat.rooms) {
        if (!given.contains(all['$prefix$room'])) continue;
        switch (BeforeMerge.of(settings, room)?.names[prefix]) {
          case final own?:
            settings.setString('$prefix$room', own);
          case null:
            settings.remove('$prefix$room');
        }
      }
    }
  }

  for (final chat in separated) {
    takeBackKept(settings, chat);
  }
  final rooms = {for (final chat in separated) ...chat.rooms};
  final own = {
    for (final room in rooms)
      if (BeforeMerge.of(settings, room) != null) room,
  };
  for (final room in own) {
    BeforeMerge.keep(settings, room, null);
  }

  for (final list in readBroadcastLists(settings)) {
    if (!list.members.any((m) => m.rooms.any(rooms.contains))) continue;
    settings.setString(
      WeftSettings.broadcastListPrefix + list.id,
      list
          .copyWith(
            members: [
              for (final member in list.members)
                // One of its own, from before the merge.
                if (member.rooms.isNotEmpty && member.rooms.every(own.contains))
                  member
                else
                  ?_without(member, rooms, separated),
            ],
            updatedAt: clock.now(),
          )
          .encode(),
    );
  }

  if (settings.getJson(kOccasionSettingsKey) case final json?) {
    final occasions = OccasionSettings.fromJson(json);
    settings.setJson(
      kOccasionSettingsKey,
      occasions
          .copyWith(
            autoSendChats: occasions.autoSendChats.difference(rooms),
            holidayChats: occasions.holidayChats.difference(rooms),
            manualOnlyChats: {...occasions.manualOnlyChats, ...rooms},
          )
          .toJson(),
    );
  }
}

/// The labels, the sound, the way through quiet hours and the calendar that
/// [chat] has from the contact: a merge writes them under every room, for the
/// other devices. Each room gets what it had before, where that is known. Where
/// it is not, that the contact was muted or left out of something stays, since
/// it lets nobody in.
void takeBackKept(SettingsStore settings, Separation chat) {
  final contact = {chat.mergedId, ...chat.contactRooms};
  final known = {
    for (final room in chat.rooms) room: ?BeforeMerge.of(settings, room),
  };

  final labels = LabelSchedules.labelsFromJson(
    settings.getJson(WeftSettings.chatLabels),
  );
  final given = {for (final id in contact) ...?labels[id]};
  final left = {
    for (final room in chat.rooms)
      room:
          known[room]?.labels ??
          (labels[room] ?? const <String>{}).difference(given),
  };
  if (left.entries.any(
    (e) => !setEquals(e.value, labels[e.key] ?? const <String>{}),
  )) {
    settings.setJson(WeftSettings.chatLabels, {
      'chats': {
        for (final MapEntry(key: id, value: own) in {
          ...labels,
          ...left,
        }.entries)
          if (own.isNotEmpty) id: own.toList()..sort(),
      },
    });
  }

  if (settings.getJson(WeftSettings.notifyPolicy) case final json?) {
    final before = NotificationPolicy.fromJson(json);
    final theirs = [for (final id in contact) before.overrideFor(id)];
    final sounds = {for (final other in theirs) ?other.sound};
    final bypass = theirs.any((other) => other.bypassQuietHours);
    var policy = before;
    for (final room in chat.rooms) {
      final own = before.overrideFor(room);
      final kept =
          known[room]?.notifications ??
          ChatNotificationOverride(
            muted: own.muted,
            mutedUntil: own.mutedUntil,
            mentionsOnly: own.mentionsOnly,
            bypassQuietHours: own.bypassQuietHours && !bypass,
            silent: own.silent,
            sound: sounds.contains(own.sound) ? null : own.sound,
          );
      if (kept != own) policy = policy.withChatOverride(room, kept);
    }
    if (!identical(policy, before)) {
      settings.setJson(WeftSettings.notifyPolicy, policy.toJson());
    }
  }

  if (settings.getJson(WeftSettings.calendarChatPins) case final pins?) {
    final calendars = {for (final id in contact) ?pins[id]};
    final own = {
      for (final room in chat.rooms)
        room: known.containsKey(room)
            ? known[room]!.calendarPin
            : calendars.contains(pins[room])
            ? null
            : pins[room],
    };
    if (own.entries.any((e) => e.value != pins[e.key])) {
      settings.setJson(WeftSettings.calendarChatPins, {
        for (final MapEntry(key: id, value: calendar) in {
          ...pins,
          ...own,
        }.entries)
          id: ?calendar,
      });
    }
  }
}

/// The chats in [separated] came apart, and the user could not say which of
/// them is the contact. Nothing is taken from any: a place on a broadcast list
/// waits until the user has picked one of them, and none gets a greeting
/// without asking.
void askAboutSeparated(SettingsStore settings, List<Separation> separated) {
  final chats = [for (final chat in separated) chat.rooms];
  bool isOpen(BroadcastMember member) =>
      chats.where((rooms) => member.rooms.any(rooms.contains)).length > 1;
  for (final list in readBroadcastLists(settings)) {
    if (!list.members.any(isOpen)) continue;
    settings.setString(
      WeftSettings.broadcastListPrefix + list.id,
      list
          .copyWith(
            members: [
              for (final member in list.members)
                isOpen(member) ? member.copyWith(undecided: true) : member,
            ],
            updatedAt: clock.now(),
          )
          .encode(),
    );
  }

  if (settings.getJson(kOccasionSettingsKey) case final json?) {
    final occasions = OccasionSettings.fromJson(json);
    settings.setJson(
      kOccasionSettingsKey,
      occasions
          .copyWith(
            manualOnlyChats: {
              ...occasions.manualOnlyChats,
              for (final rooms in chats) ...rooms,
            },
          )
          .toJson(),
    );
  }
}

/// What every device does for itself with the chats in [separated]: nothing
/// already scheduled goes there by itself, and what was typed into the merged
/// chat goes on with the contact.
void holdBackFromSeparated(SettingsStore settings, List<Separation> separated) {
  for (final chat in separated) {
    if (chat.onlyChat case final only?) {
      final typed = settings.getString(
        '${DraftsNotifier.prefix}${chat.mergedId}',
      );
      if (typed != null) {
        final own = settings.getString('${DraftsNotifier.prefix}$only');
        settings
          ..setString(
            '${DraftsNotifier.prefix}$only',
            own == null || own == typed ? typed : '$own\n$typed',
          )
          ..remove('${DraftsNotifier.prefix}${chat.mergedId}');
      }
    }
  }

  final chats = SeparatedChats(settings);
  chats.held = {...chats.held, for (final chat in separated) ...chat.rooms};
}

/// [member] without [rooms], or null when nothing is left.
BroadcastMember? _without(
  BroadcastMember member,
  Set<String> rooms,
  List<Separation> separated,
) {
  final left = [
    for (final room in member.rooms)
      if (!rooms.contains(room)) room,
  ];
  if (left.length == member.rooms.length) return member;
  if (left.isEmpty) return null;
  final networks = {
    for (final chat in separated)
      if (left.any(chat.contactRooms.contains)) ...chat.contactNetworks,
  };
  final kept = member.copyWith(rooms: left);
  return networks.contains(member.network) ? kept : kept.withNetwork(null);
}
