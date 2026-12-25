import 'package:flutter_test/flutter_test.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// What bridges write into their own chat about an account's sign-in.
void main() {
  const bot = '@whatsappbot:example.org';
  final at = DateTime.utc(2026, 12);

  Map<String, Object?> content(String state, {String? action}) => {
    'msgtype': 'm.notice',
    'body': 'raw bridge text',
    'fi.mau.bridge_state': {
      'state_event': state,
      'remote_id': '1',
      'remote_name': ' +49 30 000001 ',
      'user_action': ?action,
    },
  };

  BridgeStateReport? read(Map<String, Object?> content, {String from = bot}) =>
      BridgeStateReport.of(content, senderId: from, at: at, eventId: r'$e');

  test('names the network, the account and what became of the sign-in', () {
    final report = read(content('BAD_CREDENTIALS'))!;
    expect(report.network, ChatNetwork.whatsapp);
    expect(report.loginId, '1');
    expect(report.accountName, '+49 30 000001');
    expect(report.signIn, BridgeSignIn.lost);
    expect(report.at, at);
    expect(report.botUserId, bot);
    expect(report.eventId, r'$e');
  });

  test('only an ended sign-in is a loss', () {
    BridgeSignIn of(String state) => read(content(state))!.signIn;
    expect(of('CONNECTED'), BridgeSignIn.connected);
    expect(of('BACKFILLING'), BridgeSignIn.connected);
    expect(of('LOGGED_OUT'), BridgeSignIn.signedOut);
    for (final passing in [
      'TRANSIENT_DISCONNECT',
      'UNKNOWN_ERROR',
      'CONNECTING',
      'STARTING',
      'SOMETHING_NEW',
    ]) {
      expect(of(passing), BridgeSignIn.other, reason: passing);
    }
  });

  test('a person cannot pose as a bridge, and an odd message is none', () {
    final lost = content('BAD_CREDENTIALS');
    expect(read(lost, from: '@anna:example.org'), isNull);
    expect(read(const {'body': 'hi'}), isNull);
    expect(read(const {'fi.mau.bridge_state': 'x'}), isNull);
    expect(read(const {'fi.mau.bridge_state': <String, Object?>{}}), isNull);
    expect(isBridgeStateReport(lost, senderId: '@anna:example.org'), isFalse);
  });

  test('what only the phone can do keeps the bridge\'s own text', () {
    bool report(String state, {String? action}) =>
        isBridgeStateReport(content(state, action: action), senderId: bot);
    expect(report('TRANSIENT_DISCONNECT'), isTrue);
    expect(report('CONNECTED'), isTrue);
    expect(report('TRANSIENT_DISCONNECT', action: 'OPEN_NATIVE'), isFalse);
    expect(report('BAD_CREDENTIALS', action: 'OPEN_NATIVE'), isTrue);
  });
}
