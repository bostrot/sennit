import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_attachments/weft_attachments.dart' show UploadPayload;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_share/weft_share.dart' show NetworkShareCapabilities;

/// How an invitation's `.ics` file reaches the people in a chat.
enum CalendarFileRoute {
  /// Text only: the network takes no files.
  none,

  /// One message: the file, with the readable line as its caption.
  captioned,

  /// The text, then the file right after it.
  after,
}

/// Networks whose bridge carries a caption on a file. Matrix clients show
/// one too. Elsewhere it would be dropped, and the date with it, or refused.
const _captionedFiles = {
  ChatNetwork.matrix,
  ChatNetwork.whatsapp,
  ChatNetwork.signal,
  ChatNetwork.telegram,
  ChatNetwork.slack,
  ChatNetwork.linkedin,
};

/// The route for [network].
///
/// Google Messages counts as SMS: a chat there may be a plain SMS one, where
/// a file goes out as an MMS the user pays for. A network Sennit does not
/// know gets text, which every one of them takes.
CalendarFileRoute calendarFileRouteOf(ChatNetwork network) {
  if (network
      case ChatNetwork.sms || ChatNetwork.gmessages || ChatNetwork.unknown) {
    return CalendarFileRoute.none;
  }
  final takes = const NetworkShareCapabilities().forNetwork(network).kinds;
  if (!takes.contains(MessageKind.file)) return CalendarFileRoute.none;
  return _captionedFiles.contains(network)
      ? CalendarFileRoute.captioned
      : CalendarFileRoute.after;
}

/// Sends an invitation's calendar file so that people without Sennit can add
/// the event, while Sennit keeps showing the one card.
class CalendarFileSender {
  const CalendarFileSender(this._client, this._prepare);

  final sdk.Client _client;

  /// Encrypts the file as any other attachment is.
  final Future<UploadPayload> Function(
    Uint8List bytes, {
    required bool encrypted,
  })
  _prepare;

  /// Uploads the `.ics` for [block], encrypted when [room] is, and returns
  /// the message content that carries it with [caption]; the file's name when
  /// there is none. Null when the upload failed: the invitation then goes
  /// without its file rather than not at all.
  Future<Map<String, Object?>?> fileContent(
    sdk.Room room,
    Map<String, Object?> block, {
    String? caption,
    int sequence = 0,
  }) async {
    try {
      final title = block['title']! as String;
      final bytes = Uint8List.fromList(
        utf8.encode(
          buildIcsEvent(
            uid: block['uid']! as String,
            title: title,
            start: DateTime.parse(block['start']! as String),
            end: DateTime.parse(block['end']! as String),
            method: 'PUBLISH',
            cancelled: block['cancelled'] == true,
            sequence: sequence,
          ),
        ),
      );
      final name = calendarFileName(title);
      final payload = await _prepare(
        bytes,
        encrypted: await encryptsFiles(room),
      );
      final cipher = payload.file;
      // The server learns the name and type of a plain file only.
      final uri = await _client.uploadContent(
        Uint8List.fromList(payload.bytes),
        filename: cipher == null ? name : null,
        contentType: cipher == null
            ? 'text/calendar'
            : 'application/octet-stream',
      );
      return {
        'msgtype': sdk.MessageTypes.File,
        'body': caption ?? name,
        'filename': name,
        'info': {'mimetype': 'text/calendar', 'size': bytes.length},
        if (cipher == null)
          'url': uri.toString()
        else
          'file': {...cipher.toJson(), 'url': uri.toString()},
      };
    } on Object catch (error) {
      debugPrint('weft: calendar file not uploaded: ${error.runtimeType}');
      return null;
    }
  }

  /// Sends the file for the invitation [inviteEventId] as a message of its
  /// own, which Sennit does not draw. Never throws: the invitation itself is
  /// out already.
  Future<void> sendCompanion(
    sdk.Room room,
    String inviteEventId,
    Map<String, Object?> block, {
    String? caption,
    int sequence = 0,
  }) async {
    final file = await fileContent(
      room,
      block,
      caption: caption,
      sequence: sequence,
    );
    if (file == null) return;
    try {
      await room.sendEvent({
        ...file,
        kCalendarInviteKey: block,
        kCalendarFileKey: block['uid'],
        'm.relates_to': {
          'rel_type': sdk.RelationshipTypes.reference,
          'event_id': inviteEventId,
        },
      });
    } on Object catch (error) {
      debugPrint('weft: calendar file not sent: ${error.runtimeType}');
    }
  }

  /// The files sent next to the invitation [inviteEventId], which have to go
  /// when it is deleted: nobody can see them in Sennit to delete them there.
  Future<List<String>> companionsOf(sdk.Room room, String inviteEventId) async {
    try {
      final related = await _client.getRelatingEventsWithRelType(
        room.id,
        inviteEventId,
        sdk.RelationshipTypes.reference,
        limit: 100,
      );
      final found = <String>[];
      for (final raw in related.chunk) {
        if (raw.senderId != _client.userID) continue;
        var event = sdk.Event.fromMatrixEvent(raw, room);
        if (event.type == sdk.EventTypes.Encrypted) {
          event = await _client.encryption?.decryptRoomEvent(event) ?? event;
        }
        if (isCalendarFileCompanion(event.content)) found.add(event.eventId);
      }
      return found;
    } on Object catch (error) {
      debugPrint('weft: calendar files not looked up: ${error.runtimeType}');
      return const [];
    }
  }
}
