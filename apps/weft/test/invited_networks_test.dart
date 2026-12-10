import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/app/billing_providers.dart';
import 'package:weft/services/ai/sennit_ai.dart';
import 'package:weft_domain/weft_domain.dart';

/// The invite-only bridges the gateway opens to the signed-in account.
void main() {
  Future<Set<ChatNetwork>> invited(
    http.Response Function() answer, {
    bool gateway = true,
    bool signedIn = true,
  }) async {
    final container = ProviderContainer(
      overrides: [
        sennitAiEnabledProvider.overrideWithValue(gateway),
        sennitAiProverProvider.overrideWithValue(
          () async => signedIn
              ? (accessToken: 'openid-token', serverName: 'example.org')
              : null,
        ),
        if (gateway)
          sennitAiGatewayProvider.overrideWithValue(
            SennitAiGateway(
              baseUrl: Uri.parse('https://ai.example/v1'),
              httpClient: MockClient((request) async {
                expect(request.url.path, '/v1/account/grants');
                return answer();
              }),
            ),
          ),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(invitedNetworksProvider, (_, _) {});
    addTearDown(sub.close);
    return container.read(invitedNetworksProvider.future);
  }

  http.Response grants(Object? networks) => http.Response(
    jsonEncode({
      'pro': {'pro': false, 'expires_at': null},
      'networks': ?networks,
    }),
    200,
  );

  test('nobody is invited by default', () async {
    expect(await invited(() => grants(const <String>[])), isEmpty);
  });

  test('an invited account gets Kleinanzeigen', () async {
    expect(await invited(() => grants(['kleinanzeigen'])), {
      ChatNetwork.kleinanzeigen,
    });
  });

  test('only invite-only networks count', () async {
    expect(await invited(() => grants(['whatsapp', 7])), isEmpty);
  });

  test('no answer, an old gateway, no gateway or no account: none', () async {
    expect(await invited(() => http.Response('', 503)), isEmpty);
    expect(await invited(() => grants(null)), isEmpty);
    expect(
      await invited(() => grants(['kleinanzeigen']), gateway: false),
      isEmpty,
    );
    expect(
      await invited(() => grants(['kleinanzeigen']), signedIn: false),
      isEmpty,
    );
  });
}
