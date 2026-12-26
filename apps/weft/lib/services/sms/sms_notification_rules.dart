import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_sms/weft_sms.dart';

import '../notifications/notification_channels.dart';
import '../notifications/notification_sounds.dart';

/// What Android's SMS receiver reads to decide on and title a notification
/// while Sennit is closed, when neither Dart nor the encrypted settings are
/// there to ask.
///
/// On an iPhone `SmsNotice.swift` reads the same. It has no strings of its own,
/// so [hiddenPreview] is what it says instead of a text that is not shown.
///
/// The Kotlin half is `SmsNotificationRules.kt`. The mutes and quiet hours are
/// the forms the iOS notification service extension reads as well
/// ([DeviceMute], [DeviceQuiet]).
///
/// A thread is keyed by its provider id and points at [Chat.id], which is what
/// a tap opens: a merged contact's texts open the merged conversation. What
/// the rules say outside `threads` is for a number Sennit has not listed yet.
Map<String, Object?> smsNotificationRules({
  required Iterable<Chat> chats,
  required NotificationPolicy policy,
  required DateTime now,
  LabelSchedules? labels,
  bool quietArchived = false,
  bool contactNames = false,
  NotificationSoundFile? Function(String chatId)? soundFor,
  Set<String> Function()? ownNames,
  String? hiddenPreview,
}) {
  final quiet = DeviceQuiet.of(policy);
  var mentionsMatter = quiet.heedsMentions;

  Map<String, Object?>? muteOf(String chatId, {bool muted = false}) {
    final mute = DeviceMute.of(
      chatId: chatId,
      network: ChatNetwork.sms,
      policy: policy,
      now: now,
      labels: labels,
    );
    if (mute == null && !muted) return null;
    if (mute?.heedsMentions ?? policy.mentionsBypassMute) mentionsMatter = true;
    return {
      ...(mute ?? DeviceMute(mentionsBypass: policy.mentionsBypassMute))
          .toJson(),
      if (muted) 'muted': true,
    };
  }

  Map<String, Object?>? soundOf(String chatId) {
    final sound = soundFor?.call(chatId);
    if (sound == null) return null;
    final channel = soundChannelFor(sound);
    return {
      'channel': channel.id,
      'name': channel.name,
      'description': channel.description,
      'uri': sound.androidUri,
    };
  }

  final threads = {
    for (final chat in chats)
      for (final source in chat.sources)
        if (isSmsRoomId(source.roomId))
          source.roomId.substring(kSmsRoomIdPrefix.length): {
            'chat': chat.id,
            'title': chat.title,
            if (chat.isGroup) 'group': true,
            if (quietArchived && chat.archived) 'quiet': true,
            'mute': ?muteOf(chat.id, muted: chat.muted || source.muted),
            if (policy.overrideFor(chat.id).bypassQuietHours)
              'bypassQuiet': true,
            if (policy.overrideFor(chat.id).silent) 'silent': true,
            'sound': ?soundOf(chat.id),
          },
  };
  final mute = muteOf('');
  return {
    'showPreviews': policy.showPreviews,
    'hiddenPreview': ?hiddenPreview,
    if (contactNames) 'contactNames': true,
    ...quiet.toJson(),
    'mute': ?mute,
    'sound': ?soundOf(''),
    'threads': threads,
    if (mentionsMatter && ownNames != null)
      'names': ownNames().toList()..sort(),
  };
}

/// Hands the phone's SMS code the rules, and which chats are on screen.
class SmsNotificationRulesWriter {
  SmsNotificationRulesWriter({@visibleForTesting MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('com.bostrot.weft/sms');

  final MethodChannel _channel;

  /// The rules as last written; null when there are none this writer knows of.
  String? _written;

  /// Writes [rules] when they changed, so calling this on every inbox tick
  /// costs an encode and a compare.
  Future<void> refresh(Map<String, Object?> rules) async {
    final json = jsonEncode(rules);
    if (json == _written) return;
    _written = json;
    if (!await _invoke('setNotificationRules', {'rules': json})) {
      if (_written == json) _written = null;
    }
  }

  /// Signed out: no name and no setting stays behind.
  Future<void> clear() async {
    _written = null;
    await _invoke('setNotificationRules', const {'rules': null});
  }

  Future<void> setOpenChats(Set<String> chatIds) =>
      _invoke('setOpenChats', {'chats': chatIds.toList()});

  Future<bool> _invoke(String method, Map<String, Object?> arguments) async {
    try {
      return await _channel.invokeMethod<bool>(method, arguments) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      debugPrint('weft: sms $method refused: ${error.code}');
      return false;
    }
  }
}
