import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Sennit AI: the optional subscription that brings its own model, run by
/// Sennit on its own servers at Hetzner in Germany.
///
/// Off until a build names the gateway with
/// `--dart-define=SENNIT_AI_URL=https://…/v1`. With no address there is no
/// third provider to pick, no subscription on the Pro screen and nothing ever
/// sent — which is every build until the backend is live. See
/// `docs/decisions/adr-006-sennit-ai.md`.
abstract final class SennitAi {
  /// The gateway's OpenAI-compatible base URL. Empty means Sennit AI is off.
  static const baseUrl = String.fromEnvironment('SENNIT_AI_URL');

  /// Whether this build offers Sennit AI at all.
  static const enabled = baseUrl != '';

  /// The model every text feature asks for. A name the gateway maps to
  /// whatever model runs behind it, so the model can change without a build.
  static const chatModel = 'sennit-chat';

  /// The model image description and text recognition ask for.
  static const visionModel = 'sennit-vision';
}

/// Why the gateway would not hand out a key.
enum SennitAiActivation {
  /// A key came back and is stored.
  activated,

  /// The gateway checked the purchase with the store and it is not live.
  rejected,

  /// No answer worth trusting. Asked again on the next launch's restore.
  unreachable,
}

/// Swaps a store's proof of purchase for the key the gateway knows this
/// subscriber by.
///
/// The contract the gateway implements (not live yet):
///
/// ```text
/// POST {SennitAi.baseUrl}/account/activate
/// {"platform": "android" | "ios", "product": "<product id>",
///  "token": "<Play purchase token | StoreKit 2 signed transaction>"}
/// ```
///
/// The gateway checks the token with the Play Developer API or the App Store
/// Server API — the store's own answer, not the app's — and answers 200
/// `{"key": "…"}` with a key that works for as long as the subscription
/// does; 402 when the store says it has lapsed. The request carries nothing
/// else: no account, no device id, no messages.
class SennitAiGateway {
  SennitAiGateway({Uri? baseUrl, http.Client? httpClient})
    : _base = baseUrl ?? Uri.parse(SennitAi.baseUrl),
      _http = httpClient ?? http.Client();

  final Uri _base;
  final http.Client _http;

  Future<({SennitAiActivation result, String? key})> activate({
    required String platform,
    required String productId,
    required String token,
  }) async {
    final uri = _base.replace(
      path: '${_base.path.replaceFirst(RegExp(r'/$'), '')}/account/activate',
    );
    try {
      final response = await _http
          .post(
            uri,
            headers: {
              'content-type': 'application/json',
              'accept': 'application/json',
            },
            body: jsonEncode({
              'platform': platform,
              'product': productId,
              'token': token,
            }),
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 402 || response.statusCode == 403) {
        return (result: SennitAiActivation.rejected, key: null);
      }
      if (response.statusCode != 200) {
        return (result: SennitAiActivation.unreachable, key: null);
      }
      final body = jsonDecode(response.body);
      final key = body is Map<String, Object?> ? body['key'] : null;
      if (key is! String || key.isEmpty) {
        return (result: SennitAiActivation.unreachable, key: null);
      }
      return (result: SennitAiActivation.activated, key: key);
    } on Object {
      return (result: SennitAiActivation.unreachable, key: null);
    }
  }
}
