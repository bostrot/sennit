import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Sennit AI: the optional subscription that brings its own model: Sennit's
/// gateway in front of an AI hosting provider with servers in the EU.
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

  /// The model search by meaning asks for. Unlike the others it must stay the
  /// same model behind this name: vectors of two models cannot be compared,
  /// and the app only sees the name. Another model needs another name.
  static const embedModel = 'sennit-embed';

  /// The length of [embedModel]'s vectors.
  static const embedDimensions = 1024;

  /// Sennit AI's terms of use (with its fair-use limits), linked beside the
  /// purchase buttons as both stores require of a subscription.
  static final Uri terms = Uri.parse(
    'https://erictrenkel.com/apps/sennit/terms.html',
  );

  /// The privacy policy's section on Sennit AI.
  static final Uri privacy = Uri.parse(
    'https://erictrenkel.com/apps/sennit/privacy.html#sennit-ai',
  );
}

/// Proof of which Matrix account is asking: an OpenID token from the
/// account's own homeserver
/// (`POST /_matrix/client/v3/user/{userId}/openid/request_token`).
///
/// It says who the user is and nothing else — it opens no room and reads no
/// message — and expires within the hour. The gateway asks the homeserver
/// whose token it is, so a subscription belongs to the account, not the
/// phone: every device signed in to it gets the same key.
typedef SennitAiProof = ({String accessToken, String serverName});

/// Why the gateway would not hand out a key.
enum SennitAiActivation {
  /// A key came back and is stored.
  activated,

  /// The gateway checked the purchase with the store and it is not live, or
  /// not genuine.
  rejected,

  /// No answer worth trusting. Asked again on the next launch's restore.
  unreachable,
}

/// The header a request nobody is waiting on carries, with
/// [kSennitAiBackground]: the gateway never answers those on free requests,
/// and never counts them.
const kSennitAiPurposeHeader = 'X-Sennit-Purpose';

/// [kSennitAiPurposeHeader]'s value for background work: learning about
/// people, checking whether a message needs an answer.
const kSennitAiBackground = 'background';

/// The free requests an account has this month, before any subscription.
@immutable
class SennitAiFree {
  const SennitAiFree({
    required this.limit,
    required this.used,
    required this.remaining,
    this.resetsAt,
  });

  /// How many a month.
  final int limit;

  /// How many of this month's are used.
  final int used;

  /// How many are left this month.
  final int remaining;

  /// When the month's free requests start again.
  final DateTime? resetsAt;

  /// Read from the gateway's `free` object, or null when it is not one.
  static SennitAiFree? fromJson(Object? json) {
    if (json is! Map<String, Object?>) return null;
    final limit = json['limit'];
    final used = json['used'];
    final remaining = json['remaining'];
    if (limit is! num || used is! num || remaining is! num) return null;
    final resets = json['resets_at'];
    return SennitAiFree(
      limit: limit.toInt(),
      used: used.toInt(),
      remaining: remaining.toInt().clamp(0, limit.toInt()),
      resetsAt: resets is String ? DateTime.tryParse(resets)?.toLocal() : null,
    );
  }
}

/// How much of this month's Sennit AI an account has used.
@immutable
class SennitAiUsage {
  const SennitAiUsage({required this.usedPercent, this.resetsAt, this.free});

  /// 0–100.
  final int usedPercent;

  /// When the month's allowance starts again.
  final DateTime? resetsAt;

  /// The free requests, when this is the account's free key.
  final SennitAiFree? free;
}

/// A limit the gateway answered a model request with.
enum SennitAiLimit {
  /// This month's allowance is used up; it comes back at the next reset.
  monthly,

  /// Too many requests at once — this account's, or everyone's. Over within
  /// a minute.
  busy,

  /// This month's free requests are used up: the moment to offer the trial.
  free,
}

/// Reads a model request's answer from the gateway for a limit: LiteLLM says
/// 422 `budget_exceeded` once a key's monthly budget is spent and 429 once
/// it asks too often; the gateway 402 `free_quota_exhausted` once the
/// month's free requests are used.
SennitAiLimit? sennitAiLimitOf(int status, String body) {
  if (status == 402 && body.contains('free_quota_exhausted')) {
    return SennitAiLimit.free;
  }
  if (status == 429) return SennitAiLimit.busy;
  if ((status == 400 || status == 422) && body.contains('budget_exceeded')) {
    return SennitAiLimit.monthly;
  }
  return null;
}

/// The last limit Sennit AI answered with, and when. The app says so once
/// (see `SennitAiLimitNotice`); most AI features fail quietly on their own.
final ValueNotifier<({SennitAiLimit limit, DateTime at})?> sennitAiLimitHit =
    ValueNotifier(null);

/// Records [status] and [body] when [url] is Sennit AI's gateway and the
/// answer is a limit. Every model request passes through here.
void noteSennitAiAnswer(
  Uri url,
  int status,
  String body, {
  String gateway = SennitAi.baseUrl,
}) {
  if (gateway.isEmpty || status < 400) return;
  final host = Uri.tryParse(gateway)?.host;
  if (host == null || host.isEmpty || url.host != host) return;
  final limit = sennitAiLimitOf(status, body);
  if (limit != null) {
    sennitAiLimitHit.value = (limit: limit, at: DateTime.now());
  }
}

/// Swaps a store's proof of purchase for the key the gateway knows this
/// account by, and reports how much of it is used.
///
/// The contract (the gateway is bostrot/sennit-ai-gateway):
///
/// ```text
/// POST {SennitAi.baseUrl}/account/activate
/// {"platform": "android" | "ios" | "desktop", "product": "<product id>",
///  "token": "<Play purchase token | StoreKit 2 signed transaction>",
///  "openid": {"access_token": "…", "matrix_server_name": "…"}}
///
/// GET {SennitAi.baseUrl}/account/usage      Authorization: Bearer <key>
///
/// POST {SennitAi.baseUrl}/account/free      {"openid": {…}}
///   -> {"key": …, "free": {"limit", "used", "remaining", "resets_at"}}
///
/// POST {SennitAi.baseUrl}/account/checkout  {"plan": "monthly" | "yearly",
///                                           "openid": {…}}  -> {"url": …}
/// POST {SennitAi.baseUrl}/account/portal    {"openid": {…}}  -> {"url": …}
/// ```
///
/// The gateway checks the token with the Play Developer API or the App Store
/// Server API — the store's own answer, not the app's — and the account with
/// its homeserver. It answers 200 `{"key": "…"}` with a key that works for
/// as long as the subscription does; 402 when it has lapsed, 403 when the
/// store does not know the purchase. Without a token it returns the key of
/// an account that is already subscribed — a second device. The request
/// carries nothing else: no device id, no messages.
class SennitAiGateway {
  SennitAiGateway({Uri? baseUrl, http.Client? httpClient})
    : _base = baseUrl ?? Uri.parse(SennitAi.baseUrl),
      _http = httpClient ?? http.Client();

  final Uri _base;
  final http.Client _http;

  Uri _at(String path) => _base.replace(
    path: '${_base.path.replaceFirst(RegExp(r'/$'), '')}/account/$path',
  );

  Future<({SennitAiActivation result, String? key})> activate({
    required String platform,
    required SennitAiProof proof,
    String? productId,
    String? token,
  }) async {
    try {
      final response = await _http
          .post(
            _at('activate'),
            headers: {
              'content-type': 'application/json',
              'accept': 'application/json',
            },
            body: jsonEncode({
              'platform': platform,
              'product': ?productId,
              'token': ?token,
              'openid': _openId(proof),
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

  /// The account's free key and what is left of this month's free
  /// requests: only once the user turned Sennit AI on. Null when the
  /// gateway offers no free requests (404), or cannot be reached.
  Future<({String key, SennitAiFree free})?> freeKey(
    SennitAiProof proof,
  ) async {
    try {
      final response = await _http
          .post(
            _at('free'),
            headers: {
              'content-type': 'application/json',
              'accept': 'application/json',
            },
            body: jsonEncode({'openid': _openId(proof)}),
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) return null;
      final body = jsonDecode(response.body);
      if (body is! Map<String, Object?>) return null;
      final key = body['key'];
      final free = SennitAiFree.fromJson(body['free']);
      if (key is! String || key.isEmpty || free == null) return null;
      return (key: key, free: free);
    } on Object {
      return null;
    }
  }

  /// Whether Sennit Pro is given to the account [proof] names (the licence
  /// admin's grants by Matrix id). Store builds take no licence key, so this
  /// is how a tester or a review account gets Pro there. Null when the
  /// gateway does not say: offline, an error, or a gateway from before
  /// grants.
  Future<bool?> proGranted(SennitAiProof proof) async {
    final pro = (await _grants(proof))?['pro'];
    final granted = pro is Map<String, Object?> ? pro['pro'] : null;
    return granted is bool ? granted : null;
  }

  /// The invite-only bridges (network ids, e.g. `kleinanzeigen`) the
  /// account [proof] names may use: granted by the licence admin, by Matrix
  /// id. Null when the gateway does not say: offline, an error, or a
  /// gateway from before invite-only bridges.
  Future<Set<String>?> networksGranted(SennitAiProof proof) async {
    final networks = (await _grants(proof))?['networks'];
    if (networks is! List<Object?>) return null;
    return {for (final id in networks) ?(id is String ? id : null)};
  }

  /// What `/account/grants` answers for the account, or null.
  Future<Map<String, Object?>?> _grants(SennitAiProof proof) async {
    try {
      final response = await _http
          .post(
            _at('grants'),
            headers: {
              'content-type': 'application/json',
              'accept': 'application/json',
            },
            body: jsonEncode({'openid': _openId(proof)}),
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) return null;
      final body = jsonDecode(response.body);
      return body is Map<String, Object?> ? body : null;
    } on Object {
      return null;
    }
  }

  /// Stripe's checkout page for [plan] (`monthly` or `yearly`), for a build
  /// downloaded from the release page, which no store sells to. The
  /// subscription it starts belongs to the account [proof] names, so
  /// [activate] without a token picks it up once it is paid. Null when the
  /// gateway does not offer it or cannot be reached.
  Future<Uri?> checkout({required String plan, required SennitAiProof proof}) =>
      _page('checkout', {'plan': plan, 'openid': _openId(proof)});

  /// Stripe's page for changing or cancelling the account's web
  /// subscription, or null when it has none or the gateway cannot be
  /// reached.
  Future<Uri?> portal(SennitAiProof proof) =>
      _page('portal', {'openid': _openId(proof)});

  static Map<String, String> _openId(SennitAiProof proof) => {
    'access_token': proof.accessToken,
    'matrix_server_name': proof.serverName,
  };

  Future<Uri?> _page(String path, Map<String, Object?> body) async {
    try {
      final response = await _http
          .post(
            _at(path),
            headers: {
              'content-type': 'application/json',
              'accept': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) return null;
      final answer = jsonDecode(response.body);
      final url = answer is Map<String, Object?> ? answer['url'] : null;
      final uri = url is String ? Uri.tryParse(url) : null;
      return uri != null && uri.isScheme('https') ? uri : null;
    } on Object {
      return null;
    }
  }

  /// This month's use, or null when the gateway does not say.
  Future<SennitAiUsage?> usage(String key) async {
    try {
      final response = await _http
          .get(
            _at('usage'),
            headers: {
              'authorization': 'Bearer $key',
              'accept': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return null;
      final body = jsonDecode(response.body);
      if (body is! Map<String, Object?>) return null;
      final percent = body['used_percent'];
      if (percent is! num) return null;
      final resets = body['resets_at'];
      return SennitAiUsage(
        usedPercent: percent.round().clamp(0, 100),
        resetsAt: resets is String
            ? DateTime.tryParse(resets)?.toLocal()
            : null,
        free: SennitAiFree.fromJson(body['free']),
      );
    } on Object {
      return null;
    }
  }
}
