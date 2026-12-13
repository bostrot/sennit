import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/ai/reply_chips_target.dart';
import 'package:weft_domain/weft_domain.dart';

/// Which message the composer's reply chips answer — and that the user's own
/// answer, in whatever form, takes them away.
void main() {
  var n = 0;
  WeftMessage m({
    bool own = false,
    MessageKind kind = MessageKind.text,
    String body = 'are you coming tonight?',
    bool redacted = false,
    bool bridgeNotice = false,
  }) => WeftMessage(
    eventId: '\$e${n++}',
    roomId: '!r:example.org',
    network: ChatNetwork.whatsapp,
    senderId: own ? '@me:example.org' : '@whatsapp_anna:example.org',
    senderName: own ? 'Me' : 'Anna',
    timestamp: DateTime(2026, 12, 13, 12, n),
    kind: kind,
    isOwn: own,
    body: body,
    redacted: redacted,
    isBridgeNotice: bridgeNotice,
  );

  // Words only, as the composer reads them without a picture reader.
  bool words(WeftMessage m) => m.kind == MessageKind.text && m.body.isNotEmpty;

  test('answers the newest thing the other side said', () {
    final theirs = m();
    expect(
      replyChipsTarget([theirs, m(own: true)], answerable: words),
      theirs.eventId,
    );
  });

  test('an own message with no words still answers them', () {
    final question = m();
    for (final kind in [
      MessageKind.voice,
      MessageKind.sticker,
      MessageKind.image,
      MessageKind.video,
      MessageKind.file,
      MessageKind.location,
      MessageKind.poll,
    ]) {
      expect(
        replyChipsTarget([
          m(own: true, kind: kind, body: ''),
          question,
        ], answerable: words),
        isNull,
        reason: '$kind',
      );
    }
  });

  test('an own text answer takes the chips away', () {
    expect(
      replyChipsTarget([m(own: true, body: 'yes'), m()], answerable: words),
      isNull,
    );
  });

  test('steps over what is not a message to the answer behind it', () {
    expect(
      replyChipsTarget([
        m(bridgeNotice: true),
        m(kind: MessageKind.event, body: 'Anna joined'),
        m(redacted: true),
        m(own: true),
        m(),
      ], answerable: words),
      isNull,
    );
  });

  test('a sticker from them is stepped over to what they wrote', () {
    final question = m();
    expect(
      replyChipsTarget([
        m(kind: MessageKind.sticker, body: ''),
        question,
      ], answerable: words),
      question.eventId,
    );
  });

  test('none when the inbox already counts the chat as answered', () {
    // The user's own bridge handle wrote last: the inbox knows it is them.
    expect(replyChipsTarget([m()], answerable: words, answered: true), isNull);
  });
}
