import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  test('only ids that are phone numbers are read as one', () {
    for (final (network, id, phone) in [
      (ChatNetwork.whatsapp, '4915112345678', '+4915112345678'),
      (ChatNetwork.sms, '+4915112345678', '+4915112345678'),
      (ChatNetwork.imessage, '=2b4915112345678', '+4915112345678'),
      (ChatNetwork.signal, '+4915112345678', '+4915112345678'),
      // Hidden WhatsApp ids, with and without the bridge's prefix.
      (ChatNetwork.whatsapp, 'lid-184320151555123', null),
      (ChatNetwork.whatsapp, '184320151555123', null),
      (ChatNetwork.whatsapp, 'bot-4915112345678', null),
      (ChatNetwork.signal, '1234567a-89ab-1cde-8f01-abcdefabcdef', null),
      (ChatNetwork.telegram, '71234567890', null),
      (ChatNetwork.telegram, 'channel-1234567890', null),
      (ChatNetwork.messenger, '100012345678901', null),
      (ChatNetwork.instagram, 'ig-17841400000000', null),
      (ChatNetwork.gmessages, '1.4915112345678', null),
      (ChatNetwork.imessage, 'ada@example.org', null),
    ]) {
      expect(phoneFromRemoteId(network, id), phone, reason: id);
    }
  });

  test('a stored number made from an id is dropped, a stated one kept', () {
    String? checked(String id, String? phone) =>
        checkedPhone(ChatNetwork.whatsapp, id, phone);
    expect(checked('lid-184320151555123', '+184320151555123'), isNull);
    expect(checked('lid-184320151555123', '+4915112345678'), '+4915112345678');
    expect(checked('4915112345678', '+4915112345678'), '+4915112345678');
    expect(checked('4915112345678', null), isNull);
    expect(
      checkedPhone(
        ChatNetwork.signal,
        '1234567a-89ab-1cde-8f01-abcdefabcdef',
        '+1234567891801',
      ),
      isNull,
    );
  });

  test('only a phone number among the identifiers is one', () {
    expect(phoneFromIdentifier('tel:+4915112345678'), '+4915112345678');
    expect(phoneFromIdentifier('tel:4915112345678'), isNull);
    expect(phoneFromIdentifier('signal:ada.01'), isNull);
    expect(phoneFromIdentifier(7), isNull);
  });

  test('only a user name of that network among the identifiers is one', () {
    String? of(Object? identifier) =>
        usernameFromIdentifier(identifier, ChatNetwork.telegram);
    expect(of('telegram:mia_sample'), 'mia_sample');
    expect(of('telegram:@mia_sample'), 'mia_sample');
    expect(of('discord:mia_sample'), isNull);
    expect(of('tel:+4915112345678'), isNull);
    // An id, and what would show as something else.
    expect(of('telegram:424242'), isNull);
    expect(of('telegram:mia sample'), isNull);
    expect(of('telegram:mia\u202esample'), isNull);
    expect(of('telegram:${'m' * 65}'), isNull);
    expect(of('telegram:'), isNull);
    expect(of(7), isNull);
  });
}
