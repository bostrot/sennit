import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/call/external_call.dart';
import 'package:weft/l10n/gen/app_l10n.dart';
import 'package:weft_domain/weft_domain.dart';

/// Whom the call button calls on a bridged chat.
void main() {
  String? route(String account, ChatNetwork network) {
    final handle = NetworkHandle(
      id: account,
      network: network,
      remoteId: '+4915100012345',
      matrixUserId: account.startsWith('@') ? account : '@sms_x:local',
      roomId: '!a:example.org',
    );
    return externalCallRouteFor(
      lookupAppL10n(const Locale('en')),
      Chat(
        id: '!a:example.org',
        title: 'Mia',
        sources: [ChatSource(roomId: '!a:example.org', network: network)],
      ),
      UnifiedContact(id: 'c', displayName: 'Mia', handles: [handle]),
      ownId: '@me:example.org',
    )?.uri.toString();
  }

  test('the number of an account the own bridge named, or of this phone', () {
    expect(
      route('@gmessages_4915100012345:example.org', ChatNetwork.gmessages),
      'tel:+4915100012345',
    );
    expect(route('sms:+4915100012345', ChatNetwork.sms), 'tel:+4915100012345');
  });

  test('none out of a name anybody could have chosen', () {
    for (final (account, network) in [
      ('@gmessages_4915100012345:elsewhere.example', ChatNetwork.gmessages),
      ('@sms_4915100012345:elsewhere.example', ChatNetwork.sms),
    ]) {
      expect(route(account, network), isNull);
    }
  });
}
