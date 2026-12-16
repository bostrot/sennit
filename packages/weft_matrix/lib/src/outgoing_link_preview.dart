import 'dart:async';
import 'dart:typed_data';

import 'package:matrix/matrix.dart' as sdk;
// The SDK's own markdown renderer, so a message sent with a preview carries
// exactly the `formatted_body` the same words would carry without one. The
// barrel does not export it.
// ignore: implementation_imports
import 'package:matrix/src/utils/markdown.dart' show markdown;
import 'package:meta/meta.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';

import 'media.dart';

/// What the composer decided about the preview of the message being sent.
///
/// Three answers, and the difference between the last two is the point. A
/// message sent with no decision at all carries no preview key, and a bridge
/// is free to build its own card on the network side; a message whose card the
/// user dismissed carries an *empty* list, which every bridge reads as "no
/// preview for this one" and which Sennit's own timeline honours too.
@immutable
sealed class OutgoingLinkPreview {
  const OutgoingLinkPreview();
}

/// Attach [preview], which the homeserver fetched while the user typed.
final class AttachLinkPreview extends OutgoingLinkPreview {
  const AttachLinkPreview(this.preview);

  final LinkPreview preview;
}

/// Re-send [entries] exactly as they were — the preview an edited message
/// already had, for the link it still carries.
///
/// Verbatim rather than rebuilt from a [LinkPreview], because an entry whose
/// image is end-to-end encrypted cannot be rebuilt: the card reads its words
/// and drops its picture, and a rebuilt entry would lose the picture for
/// everyone on the other side as well.
final class KeepLinkPreview extends OutgoingLinkPreview {
  const KeepLinkPreview(this.entries);

  final List<Map<String, Object?>> entries;
}

/// The user dismissed the card: send the message with an empty preview list.
final class NoLinkPreview extends OutgoingLinkPreview {
  const NoLinkPreview();
}

/// Which of a long message's [pieces] carries [decision], or -1 for none.
///
/// The piece with the link in it, so the card sits under the words it
/// describes; the first piece when the link cannot be found (a kept or
/// dismissed preview names no link of its own) or when there is only one.
int previewPieceIndex(List<String> pieces, OutgoingLinkPreview? decision) {
  if (decision == null || pieces.isEmpty) return -1;
  if (decision is AttachLinkPreview) {
    final at = pieces.indexWhere((p) => p.contains(decision.preview.url));
    if (at >= 0) return at;
  }
  return 0;
}

/// One link preview as the bridges read it off an outgoing event.
///
/// OpenGraph keys, plus `matched_url` naming the text in the body it belongs
/// to. The image is either [imageMxc] — a plain `mxc://` uri, for a room that
/// is not encrypted — or [encryptedImage], the Matrix `EncryptedFile` object of
/// an image uploaded as ciphertext, in which case `og:image` is left out: the
/// uri inside the file is the only one, and it is not a picture anyone can
/// open without the key beside it.
Map<String, Object?> linkPreviewWireEntry(
  LinkPreview preview, {
  String? imageMxc,
  Map<String, Object?>? encryptedImage,
  int? imageSize,
  String? imageType,
}) {
  final hasImage = encryptedImage != null || imageMxc != null;
  return {
    'matched_url': preview.url,
    'og:url': preview.url,
    if (preview.title != null) 'og:title': preview.title,
    if (preview.description != null) 'og:description': preview.description,
    if (preview.siteName != null) 'og:site_name': preview.siteName,
    if (encryptedImage == null && imageMxc != null) 'og:image': imageMxc,
    bridgeImageEncryptionKey: ?encryptedImage,
    if (hasImage && preview.imageWidth != null)
      'og:image:width': preview.imageWidth,
    if (hasImage && preview.imageHeight != null)
      'og:image:height': preview.imageHeight,
    if (hasImage && imageSize != null) 'matrix:image:size': imageSize,
    if (hasImage && imageType != null) 'og:image:type': imageType,
  };
}

/// The Matrix `EncryptedFile` object for ciphertext uploaded to [url].
Map<String, Object?> encryptedFileJson(sdk.EncryptedFile file, Uri url) => {
  'url': url.toString(),
  'key': {
    'kty': 'oct',
    'key_ops': ['encrypt', 'decrypt'],
    'alg': 'A256CTR',
    'k': file.k,
    'ext': true,
  },
  'iv': file.iv,
  'hashes': {'sha256': file.sha256},
  'v': 'v2',
};

/// The preview list to put on an outgoing event, under
/// [bridgeLinkPreviewsKey].
///
/// In a room that is not encrypted the image is the `mxc://` copy the
/// homeserver already made when it fetched the page, so nothing is uploaded.
/// In an encrypted room that copy is not good enough: the bridge would read a
/// plain uri out of an encrypted event, and the image would be the one part of
/// the message the homeserver could look at. So the bytes are fetched once,
/// encrypted with a fresh key and uploaded again, and the key travels inside
/// the encrypted event.
///
/// Never throws and never waits longer than [imageTimeout] for the image: a
/// preview whose picture could not be fetched or uploaded goes out with its
/// words alone, and the message is not held up for it.
Future<List<Map<String, Object?>>> outgoingLinkPreviewEntries(
  sdk.Client client,
  OutgoingLinkPreview decision, {
  required bool encrypted,
  Duration imageTimeout = const Duration(seconds: 5),
}) async {
  switch (decision) {
    case NoLinkPreview():
      return const [];
    case KeepLinkPreview(:final entries):
      return entries;
    case AttachLinkPreview(:final preview):
      final mxc = preview.imageUrl;
      if (mxc == null) return [linkPreviewWireEntry(preview)];
      if (!encrypted) return [linkPreviewWireEntry(preview, imageMxc: mxc)];
      try {
        final image = await _reuploadEncrypted(
          client,
          mxc,
        ).timeout(imageTimeout);
        return [
          linkPreviewWireEntry(
            preview,
            encryptedImage: image.file,
            imageSize: image.size,
            imageType: image.type,
          ),
        ];
      } on Object catch (_) {
        return [linkPreviewWireEntry(preview)];
      }
  }
}

typedef _EncryptedImage = ({Map<String, Object?> file, int size, String? type});

Future<_EncryptedImage> _reuploadEncrypted(
  sdk.Client client,
  String mxc,
) async {
  final url = mxcToDownloadUrl(
    client,
    mxc,
    authenticatedMedia: await client.authenticatedMediaSupported(),
  );
  if (url == null) throw StateError('No download url for $mxc');
  final uri = Uri.parse(url);
  final response = await client.httpClient.get(
    uri,
    headers: mediaAuthHeadersFor(client, uri),
  );
  if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
    throw StateError('Preview image answered ${response.statusCode}');
  }
  final bytes = Uint8List.fromList(response.bodyBytes);
  final type = response.headers['content-type']?.split(';').first.trim();
  final file = await sdk.encryptFile(bytes);
  final uploaded = await client.uploadContent(
    file.data,
    contentType: 'application/octet-stream',
  );
  return (
    file: encryptedFileJson(file, uploaded),
    size: bytes.length,
    type: type,
  );
}

/// Sends [message] as `m.text` with [extra] content keys beside it.
///
/// The SDK's `sendTextEvent` has no way to add a key, so this builds the same
/// content it would — mentions, markdown — and hands it to `sendEvent` with
/// the same relations. A message that starts with `/` is a command to the
/// SDK, and goes through `sendTextEvent` untouched, without [extra].
Future<String?> sendTextWithContent(
  sdk.Room room,
  String message,
  Map<String, Object?> extra, {
  String? txid,
  sdk.Event? inReplyTo,
  String? editEventId,
  String? threadRootEventId,
  String? threadLastEventId,
}) {
  if (message.startsWith('/')) {
    return room.sendTextEvent(
      message,
      txid: txid,
      inReplyTo: inReplyTo,
      editEventId: editEventId,
      threadRootEventId: threadRootEventId,
      threadLastEventId: threadLastEventId,
    );
  }
  return room.sendEvent(
    textEventContent(room, message, extra, inReplyTo: inReplyTo),
    txid: txid,
    inReplyTo: inReplyTo,
    editEventId: editEventId,
    threadRootEventId: threadRootEventId,
    threadLastEventId: threadLastEventId,
  );
}

/// The content `sendTextEvent` would build for [message], with [extra] keys
/// added: mentions, and the markdown rendered to `formatted_body` when it
/// says anything the plain body does not.
Map<String, dynamic> textEventContent(
  sdk.Room room,
  String message,
  Map<String, Object?> extra, {
  sdk.Event? inReplyTo,
}) {
  final content = <String, dynamic>{
    'msgtype': sdk.MessageTypes.Text,
    'body': message,
  };
  final mentions = _mentionsOf(room, message, inReplyTo: inReplyTo);
  if (mentions != null) content['m.mentions'] = mentions;

  final client = room.client;
  final html = markdown(
    message,
    getEmotePacks: () => room.getImagePacksFlat(sdk.ImagePackUsage.emoticon),
    getMention: room.getMention,
    convertLinebreaks: client.convertLinebreaksInFormatting,
    enableLatex: client.enableLatexMarkdown,
  );
  if (unescapeHtml(html.replaceAll(RegExp(r'<br />\n?'), '\n')) != message) {
    content['format'] = 'org.matrix.custom.html';
    content['formatted_body'] = html;
  }
  content.addAll(extra);
  return content;
}

/// The `m.mentions` object `sendTextEvent` would add, or null for none.
Map<String, Object?>? _mentionsOf(
  sdk.Room room,
  String message, {
  sdk.Event? inReplyTo,
}) {
  final potential = message
      .split('@')
      .skip(1)
      .map(
        (text) => text.startsWith('[')
            ? '@${text.split(']').first}]'
            : '@${text.split(RegExp(r'\s+')).first}',
      )
      .toList();
  final room0 = potential.remove('@room');
  final users =
      potential
          .map((m) => m.isValidMatrixIdStrict() ? m : room.getMention(m))
          .nonNulls
          .toSet()
        ..remove(room.client.userID);
  if (inReplyTo != null) users.add(inReplyTo.senderId);
  if (!room0 && users.isEmpty) return null;
  return {
    if (room0) 'room': true,
    if (users.isNotEmpty) 'user_ids': users.toList(),
  };
}

/// Undoes the entity escaping markdown applies to plain text, enough to tell
/// whether the html says anything the body does not.
///
/// A miss here only costs an unneeded `formatted_body`, which renders the same.
@visibleForTesting
String unescapeHtml(String html) => html
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#x27;', "'")
    .replaceAll('&#x2F;', '/')
    .replaceAll('&amp;', '&');
