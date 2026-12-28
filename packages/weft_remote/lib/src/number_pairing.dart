part of 'secure_channel.dart';

/// Pairing a browser by number matching, for a page opened by typing the
/// phone's address rather than scanning its QR code.
///
/// Such a browser does not know the phone's key yet, so whatever answers on
/// that address could be someone else. The two ends agree on keys in the
/// open and then show a six-digit code derived from everything both sent: the
/// browser shows it, the phone offers it among decoys and the user picks the
/// one the browser shows. A party in between ends up with a different code on
/// each side and gets one guess in a million per attempt.
///
/// ```
/// → s_b, e_b, H(n_b)             browser commits to its nonce
/// ← s_p, e_p, n_p                phone answers with its own
/// → n_b                          browser opens the commitment
///   code = SAS(transcript)       both show it; the user picks it on the phone
/// ← {token, name}k               k from ee and ss, under the transcript
/// ```
///
/// The commitment is what keeps the code honest: whoever sits in between has
/// to fix its own values on both sides before learning the nonce that moves
/// the code (Bluetooth's numeric comparison works the same way). The token is
/// bound to the browser's key, good once and briefly, and is what the browser
/// then brings to the regular [HandshakeInitiator], which proves it holds
/// that key; only then is it on the paired list.
abstract final class NumberPairing {
  static const String protocolName = 'SennitWeb_SAS_25519_ChaChaPoly_SHA256';
  static const int version = 1;

  /// Six digits: the same odds against a guess as Bluetooth pairing.
  static const int codeSpace = 1000000;

  /// How many codes the phone offers, the right one among them.
  static const int choiceCount = 4;

  /// Whether a first frame on the socket asks to pair rather than connect.
  static bool isRequest(String first) {
    try {
      final json = jsonDecode(first);
      return json is Map && json['pair'] == version;
    } on Object {
      return false;
    }
  }

  /// "042 917": two groups of three, as both ends show it.
  static String format(int code) {
    final digits = code.toString().padLeft(6, '0');
    return '${digits.substring(0, 3)} ${digits.substring(3)}';
  }

  /// [code] and decoys, all different, in a random order.
  static List<int> choices(int code, [Random? random]) {
    final r = random ?? Random.secure();
    final out = <int>{code};
    while (out.length < choiceCount) {
      out.add(r.nextInt(codeSpace));
    }
    return out.toList()..shuffle(r);
  }

  /// The reply that ends a request, and why. With [wait], how long the phone
  /// takes no requests; a page that does not know the field still knows
  /// [PairingFailure.busy].
  static String refusal(PairingFailure reason, {Duration? wait}) =>
      jsonEncode({'error': reason.name, 'wait': ?wait?.inSeconds});
}

/// Why number pairing did not complete.
enum PairingFailure {
  /// Malformed, or a version this end does not speak.
  protocol,

  /// The browser's nonce does not match what it committed to.
  commitment,

  /// The user picked another number than the one this browser shows.
  mismatch,

  /// The user said no on the phone.
  declined,

  /// Nobody answered on the phone in time.
  timeout,

  /// Another browser is being paired right now.
  busy,

  /// This path does not pair by number (the relay): scan the QR code.
  unavailable,

  /// The final message did not open: not the key it was agreed with.
  crypto,
}

class PairingException implements Exception {
  const PairingException(this.failure, {this.wait});
  final PairingFailure failure;

  /// How long the phone takes no requests, when it said so.
  final Duration? wait;

  @override
  String toString() => 'PairingException(${failure.name})';
}

Map<String, Object?> _pairingJson(String raw) {
  try {
    final json = jsonDecode(raw);
    if (json is Map) {
      final map = json.cast<String, Object?>();
      final error = map['error'];
      if (error is String) {
        throw PairingException(
          PairingFailure.values.asNameMap()[error] ?? PairingFailure.protocol,
          wait: switch (map['wait']) {
            final int seconds => Duration(seconds: seconds),
            _ => null,
          },
        );
      }
      return map;
    }
  } on PairingException {
    rethrow;
  } on Object {
    // Falls through.
  }
  throw const PairingException(PairingFailure.protocol);
}

List<int> _pairingField(Map<String, Object?> json, String key, int length) {
  final value = json[key];
  if (value is! String) throw const PairingException(PairingFailure.protocol);
  final List<int> bytes;
  try {
    bytes = _unb64(value);
  } on FormatException {
    throw const PairingException(PairingFailure.protocol);
  }
  if (bytes.length != length) {
    throw const PairingException(PairingFailure.protocol);
  }
  return bytes;
}

List<int> _randomBytes(int n) {
  final r = Random.secure();
  return List<int>.generate(n, (_) => r.nextInt(256));
}

Future<List<int>> _commitment(
  List<int> browserKey,
  List<int> browserEphemeral,
  List<int> nonce,
) => _hash(utf8.encode('${NumberPairing.protocolName} commit'), [
  ...browserKey,
  ...browserEphemeral,
  ...nonce,
]);

/// Everything both sent, in order, hashed: the code and the key come from it.
Future<List<int>> _pairingTranscript({
  required List<int> browserKey,
  required List<int> browserEphemeral,
  required List<int> commitment,
  required List<int> phoneKey,
  required List<int> phoneEphemeral,
  required List<int> phoneNonce,
  required List<int> browserNonce,
}) => _hash(utf8.encode(NumberPairing.protocolName), [
  ...browserKey,
  ...browserEphemeral,
  ...commitment,
  ...phoneKey,
  ...phoneEphemeral,
  ...phoneNonce,
  ...browserNonce,
]);

Future<int> _shortCode(List<int> transcript) async {
  final digest = await _hash(utf8.encode('${NumberPairing.protocolName} sas'), [
    ...transcript,
  ]);
  // Arithmetic, not shifts: dart2js would make a top bit negative.
  final n =
      digest[0] * 0x1000000 +
      digest[1] * 0x10000 +
      digest[2] * 0x100 +
      digest[3];
  return n % NumberPairing.codeSpace;
}

/// The key the token travels under: both ephemeral keys and both static
/// ones, so only the browser that sent the key it pairs can read it.
Future<List<int>> _pairingKey(
  List<int> transcript,
  List<int> ee,
  List<int> ss,
) async {
  final (ck, _) = await _mix(transcript, ee);
  final (_, k) = await _mix(ck, ss);
  return k;
}

Future<List<int>> _pairingDh(SimpleKeyPair mine, List<int> theirs) async {
  try {
    return await _dh(mine, theirs);
  } on HandshakeException {
    throw const PairingException(PairingFailure.crypto);
  }
}

/// The browser's side.
class PairingInitiator {
  PairingInitiator({required this.self, required this.name});

  final StaticKey self;
  final String name;

  late final SimpleKeyPair _e;
  late final List<int> _ePub;
  late final List<int> _nonce;
  late final List<int> _commit;
  List<int>? _transcript;
  List<int>? _phoneKey;
  List<int>? _phoneEphemeral;
  int? _code;

  /// The phone's static key, once [answer] has read it. Trust it only once
  /// the user matched the code and [finish] returned.
  List<int> get phonePublicKey => _phoneKey!;

  /// The code to show, once [answer] has run.
  int get code => _code!;

  /// The first message: keys and the commitment.
  Future<String> start() async {
    _e = await _x25519.newKeyPair();
    _ePub = (await _e.extractPublicKey()).bytes;
    _nonce = _randomBytes(32);
    _commit = await _commitment(self.publicKey, _ePub, _nonce);
    return jsonEncode({
      'pair': NumberPairing.version,
      's': self.publicId,
      'e': _b64(_ePub),
      'h': _b64(_commit),
      'name': name,
    });
  }

  /// Reads the phone's keys and nonce, works out [code], and returns the
  /// nonce to reveal.
  Future<String> answer(String reply) async {
    final json = _pairingJson(reply);
    final phoneKey = _pairingField(json, 's', 32);
    final phoneEphemeral = _pairingField(json, 'e', 32);
    final phoneNonce = _pairingField(json, 'n', 32);
    final transcript = await _pairingTranscript(
      browserKey: self.publicKey,
      browserEphemeral: _ePub,
      commitment: _commit,
      phoneKey: phoneKey,
      phoneEphemeral: phoneEphemeral,
      phoneNonce: phoneNonce,
      browserNonce: _nonce,
    );
    _phoneKey = phoneKey;
    _phoneEphemeral = phoneEphemeral;
    _transcript = transcript;
    _code = await _shortCode(transcript);
    return jsonEncode({'n': _b64(_nonce)});
  }

  /// Reads the phone's verdict: the pairing token when the user picked the
  /// right code, a [PairingException] saying why not otherwise.
  Future<({String token, String phoneName})> finish(String verdict) async {
    final transcript = _transcript;
    if (transcript == null) {
      throw const PairingException(PairingFailure.protocol);
    }
    final json = _pairingJson(verdict);
    final sealed = json['c'];
    if (sealed is! String) {
      throw const PairingException(PairingFailure.protocol);
    }
    final key = await _pairingKey(
      transcript,
      await _pairingDh(_e, _phoneEphemeral!),
      await _pairingDh(self.pair, _phoneKey!),
    );
    final Map<String, Object?> plain;
    try {
      plain =
          (jsonDecode(utf8.decode(await _open(key, _unb64(sealed), transcript)))
                  as Map)
              .cast<String, Object?>();
    } on SecretBoxAuthenticationError {
      throw const PairingException(PairingFailure.crypto);
    } on Object {
      throw const PairingException(PairingFailure.protocol);
    }
    final token = plain['token'];
    if (token is! String) {
      throw const PairingException(PairingFailure.protocol);
    }
    final name = plain['name'];
    return (token: token, phoneName: name is String ? name : '');
  }
}

/// The phone's side. One instance per request.
class PairingResponder {
  PairingResponder({required this.self, required this.name});

  final StaticKey self;
  final String name;

  late final List<int> _browserKey;
  late final List<int> _browserEphemeral;
  late final List<int> _commit;
  late final SimpleKeyPair _e;
  late final List<int> _ePub;
  late final List<int> _nonce;
  late final List<int> _ee;
  late final List<int> _ss;
  List<int>? _transcript;
  int? _code;

  /// The key the browser asks to pair, base64url — as the paired list keeps
  /// it.
  String get browserKey => _b64(_browserKey);

  /// What the browser calls itself, see [browserNameOf]; empty for a name the
  /// phone does not know. Unverified: shown, never trusted.
  String browserName = '';

  /// The code the browser shows, once [verify] has run.
  int get code => _code!;

  /// Reads the request and returns the phone's keys and nonce.
  Future<String> answer(String request) async {
    final json = _pairingJson(request);
    if (json['pair'] != NumberPairing.version) {
      throw const PairingException(PairingFailure.protocol);
    }
    _browserKey = _pairingField(json, 's', 32);
    _browserEphemeral = _pairingField(json, 'e', 32);
    _commit = _pairingField(json, 'h', 32);
    browserName = browserNameOf(json['name']);
    _e = await _x25519.newKeyPair();
    _ePub = (await _e.extractPublicKey()).bytes;
    _nonce = _randomBytes(32);
    // Worked out before anybody is asked.
    _ee = await _pairingDh(_e, _browserEphemeral);
    _ss = await _pairingDh(self.pair, _browserKey);
    return jsonEncode({
      's': self.publicId,
      'e': _b64(_ePub),
      'n': _b64(_nonce),
    });
  }

  /// Checks the browser's nonce against its commitment and works out the
  /// code it now shows.
  Future<int> verify(String reveal) async {
    final json = _pairingJson(reveal);
    final nonce = _pairingField(json, 'n', 32);
    final expected = await _commitment(_browserKey, _browserEphemeral, nonce);
    var diff = 0;
    for (var i = 0; i < expected.length; i++) {
      diff |= expected[i] ^ _commit[i];
    }
    if (diff != 0) throw const PairingException(PairingFailure.commitment);
    final transcript = await _pairingTranscript(
      browserKey: _browserKey,
      browserEphemeral: _browserEphemeral,
      commitment: _commit,
      phoneKey: self.publicKey,
      phoneEphemeral: _ePub,
      phoneNonce: _nonce,
      browserNonce: nonce,
    );
    _transcript = transcript;
    return _code = await _shortCode(transcript);
  }

  /// The verdict once the user picked [chosen] on the phone: the sealed
  /// [token] if it is the code, a refusal otherwise.
  Future<String> accept(int chosen, String token) async {
    final transcript = _transcript;
    if (transcript == null) {
      throw const PairingException(PairingFailure.protocol);
    }
    if (chosen != _code) return NumberPairing.refusal(PairingFailure.mismatch);
    final key = await _pairingKey(transcript, _ee, _ss);
    final sealed = await _seal(
      key,
      utf8.encode(jsonEncode({'token': token, 'name': name})),
      transcript,
    );
    return jsonEncode({'c': _b64(sealed)});
  }
}
