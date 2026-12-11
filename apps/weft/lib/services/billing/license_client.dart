import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Where a direct build buys Sennit Pro and checks a licence key.
///
/// Both can be replaced at build time, so a fork that sells its own builds
/// points them at its own shop: `--dart-define=BRAID_CHECKOUT_URL=…` and
/// `--dart-define=BRAID_LICENSE_API=…`.
abstract final class LicenseEndpoints {
  /// The checkout page the "Buy" button opens in the browser. Empty means
  /// there is none, and the Pro screen then only takes a key.
  static const checkout = String.fromEnvironment('BRAID_CHECKOUT_URL');

  /// The base of the licence service; `/activate`, `/devices` and `/manage`
  /// are appended.
  static const api = String.fromEnvironment(
    'BRAID_LICENSE_API',
    defaultValue: 'https://account.bostrot.com/webhook/braid',
  );
}

/// What the licence service said about a key on this device.
enum LicenseVerdict {
  valid,

  /// The service answered, and the key is unknown or was deactivated.
  invalid,

  /// The key is good, but already in use on as many devices as it covers.
  limit,

  /// The key is good, and its owner removed this device from it. Typing the
  /// key in again brings the device back while there is room.
  removed,

  /// No answer worth trusting: offline, a timeout, a server error, too many
  /// requests. Never treated as [invalid] — a licence that was accepted once
  /// must not stop working because a server is down.
  unreachable,
}

@immutable
class LicenseAnswer {
  const LicenseAnswer(this.verdict, {this.devices, this.limit});

  static const unreachable = LicenseAnswer(LicenseVerdict.unreachable);

  final LicenseVerdict verdict;

  /// How many devices use the key, and how many it covers, when the service
  /// said.
  final int? devices;
  final int? limit;
}

/// One device a licence is in use on, as the licence service lists it.
@immutable
class LicensedDevice {
  const LicensedDevice({
    required this.id,
    required this.name,
    required this.platform,
    required this.lastSeen,
    required this.current,
  });

  /// The service's handle for it, for removing or renaming.
  final int id;

  /// What the owner called it; empty until they do.
  final String name;

  /// `android`, `ios`, `macos`, `windows`, `linux`, `web` or empty.
  final String platform;

  final DateTime? lastSeen;

  /// Whether this is the device asking.
  final bool current;

  static LicensedDevice? fromJson(Object? json) {
    if (json is! Map<String, Object?>) return null;
    final id = json['id'];
    if (id is! int) return null;
    return LicensedDevice(
      id: id,
      name: json['name'] is String ? json['name']! as String : '',
      platform: json['platform'] is String ? json['platform']! as String : '',
      lastSeen: DateTime.tryParse('${json['last_seen']}'),
      current: json['current'] == true,
    );
  }
}

/// The devices on a licence and how many it covers.
typedef LicensedDevices = ({List<LicensedDevice> devices, int limit});

/// Licence keys look like `BRAID-XXXXX-XXXXX-XXXXX-XXXXX`. Typed keys arrive
/// in any case and with stray spaces; this is the one form that is sent and
/// stored. Null for anything that cannot be a key, so a typo costs no request.
String? normalizeLicenseKey(String input) {
  final key = input.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');
  return RegExp(r'^BRAID(-[A-Z0-9]{5}){4}$').hasMatch(key) ? key : null;
}

/// How this install is told apart from the owner's other devices.
///
/// The same scheme as WSL Manager's licence service: a random version-4 UUID,
/// made on the first licence check and kept in the keychain — not a machine
/// GUID, serial or MAC. Only a salted SHA-256 of it leaves the device, so the
/// id the service files is meaningless anywhere else, and the same install
/// would not be recognisable across two apps. Reinstalling makes a new one,
/// which counts as a new device until the old one is removed or goes unseen
/// for half a year.
abstract final class LicenseDevice {
  static const salt = 'sennit-licence-device-v1';

  static String newInstallId([Random? random]) {
    final r = random ?? Random.secure();
    final bytes = List<int>.generate(16, (_) => r.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  /// What is sent for [installId]: 64 hex digits.
  static String hash(String installId) =>
      sha256.convert(utf8.encode('$salt:$installId')).toString();

  /// The platform as the service names it.
  static String get platform {
    if (kIsWeb) return 'web';
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => 'android',
      TargetPlatform.iOS => 'ios',
      TargetPlatform.macOS => 'macos',
      TargetPlatform.windows => 'windows',
      TargetPlatform.linux => 'linux',
      TargetPlatform.fuchsia => '',
    };
  }
}

/// Talks to the licence service.
///
/// A request carries the key, this install's [LicenseDevice] hash and the
/// platform, and nothing else: no account, no name, no version. A key covers
/// five devices; the service counts them by that hash.
class LicenseClient {
  LicenseClient({Uri? api, http.Client? httpClient})
    : _api = api ?? Uri.parse(LicenseEndpoints.api),
      _http = httpClient ?? http.Client();

  final Uri _api;
  final http.Client _http;

  Uri _at(String path) =>
      _api.replace(path: '${_api.path.replaceFirst(RegExp(r'/$'), '')}/$path');

  /// The web page where the buyer gets a link, by email, to see and remove
  /// the key's devices.
  Uri get managePage => _at('manage');

  Future<Map<String, Object?>?> _post(
    String path,
    Map<String, Object?> body,
  ) async {
    try {
      final response = await _http
          .post(
            _at(path),
            headers: {
              'accept': 'application/json',
              'content-type': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return null;
      final json = jsonDecode(response.body);
      return json is Map<String, Object?> ? json : null;
    } on Object {
      return null;
    }
  }

  /// Takes a place on [key] for this device, or confirms the one it has.
  ///
  /// [revalidate] is the app's own regular check, as opposed to the user
  /// typing the key in: only a typed key brings back a device its owner
  /// removed.
  Future<LicenseAnswer> activate(
    String key, {
    required String device,
    bool revalidate = false,
  }) async {
    final body = await _post('activate', {
      'license': key,
      'device': device,
      'platform': LicenseDevice.platform,
      'action': revalidate ? 'revalidate' : 'activate',
    });
    if (body == null) return LicenseAnswer.unreachable;
    final verdict = switch (body['status']) {
      'active' when body['valid'] == true => LicenseVerdict.valid,
      'invalid' => LicenseVerdict.invalid,
      'limit' => LicenseVerdict.limit,
      'removed' => LicenseVerdict.removed,
      _ => LicenseVerdict.unreachable,
    };
    return LicenseAnswer(
      verdict,
      devices: body['devices'] is int ? body['devices']! as int : null,
      limit: body['limit'] is int ? body['limit']! as int : null,
    );
  }

  /// The devices [key] is in use on, after removing or renaming one when
  /// [remove] or [rename] say so. Null when the service did not answer or
  /// does not know the key.
  Future<LicensedDevices?> devices(
    String key, {
    required String device,
    int? remove,
    ({int id, String name})? rename,
  }) async {
    final body = await _post('devices', {
      'license': key,
      'device': device,
      if (remove != null) ...{'action': 'remove', 'id': remove},
      if (rename != null) ...{
        'action': 'rename',
        'id': rename.id,
        'name': rename.name,
      },
    });
    final list = body?['devices'];
    if (body?['valid'] != true || list is! List) return null;
    return (
      devices: [for (final d in list) ?LicensedDevice.fromJson(d)],
      limit: body!['limit'] is int ? body['limit']! as int : 5,
    );
  }
}
