/// Removes what must never reach the debug log, before a line is written.
///
/// The debug log is a file the user may send to us, so it is held to the same
/// rule as anything that leaves the phone: no message content, no Matrix ids,
/// no names, numbers or addresses, no tokens and no keys. The log is fed from
/// `debugPrint`, the Matrix SDK and error handlers, none of which were written
/// with that in mind, so this runs on every line on its way *into* the file:
/// what is on disk is already clean, and the preview shows exactly what would
/// be sent.
///
/// It works by shape, not by knowing every caller. A rule that is too eager
/// costs a less useful log; one that is too lax leaks, so when in doubt a
/// rule redacts.
library;

/// The longest a single entry may be once scrubbed; a stack trace fits.
const int kMaxLogEntryLength = 8000;

/// Keys whose value is content, a name, or a secret, in JSON (`"body": "…"`)
/// and in a Dart map's `toString` (`body: …`).
const _sensitiveKeys = [
  'body',
  'formatted_body',
  'text',
  'message',
  'caption',
  'content',
  'filename',
  'file_name',
  'displayname',
  'display_name',
  'displayName',
  'avatar_url',
  'name',
  'topic',
  'prompt',
  'reply',
  'transcript',
  'summary',
  'password',
  'passphrase',
  'access_token',
  'accessToken',
  'refresh_token',
  'refreshToken',
  'token',
  'pushkey',
  'push_key',
  'endpoint',
  'secret',
  'key',
  'keys',
  'session_key',
  'sessionKey',
  'recovery_key',
  'ciphertext',
  'pickle',
  'signature',
  'signatures',
  'device_id',
  'deviceId',
  'licence',
  'license',
  'license_key',
  'email',
  'phone',
  'address',
  'url',
  'uri',
];

/// The same keys written Dart-map style, minus the plain words that would eat
/// ordinary error text ("message: Connection refused" is worth keeping).
const _sensitiveDartMapKeys = [
  'body',
  'formatted_body',
  'caption',
  'filename',
  'displayname',
  'display_name',
  'displayName',
  'avatar_url',
  'topic',
  'prompt',
  'transcript',
  'password',
  'passphrase',
  'access_token',
  'accessToken',
  'refresh_token',
  'refreshToken',
  'pushkey',
  'session_key',
  'sessionKey',
  'recovery_key',
  'ciphertext',
  'pickle',
  'device_id',
  'deviceId',
  'license_key',
];

final _jsonValue = RegExp(
  '"(${_sensitiveKeys.join('|')})"\\s*:\\s*"(?:[^"\\\\]|\\\\.)*"',
);
final _dartMapValue = RegExp(
  '(?<![\\w"])(${_sensitiveDartMapKeys.join('|')}):\\s*.*?(?=, [A-Za-z_]+: |[}\\]]|\$)',
  multiLine: true,
);

final List<(RegExp, String Function(Match))> _rules = [
  // Secrets that announce themselves.
  (
    RegExp(r'\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=\-]+', caseSensitive: false),
    (m) => '${m[1]} <secret>',
  ),
  (RegExp(r'\bsy[tdr]_[A-Za-z0-9_\-]+'), (_) => '<token>'),
  (
    RegExp(
      r'\b(access_token|refresh_token|token|key|secret|password|sig)=[^&\s]+',
    ),
    (m) => '${m[1]}=<secret>',
  ),
  // Values under keys that hold content, names or secrets.
  (_jsonValue, (m) => '"${m[1]}": "<redacted>"'),
  (_dartMapValue, (m) => '${m[1]}: <redacted>'),
  // A Matrix media address names the file it points to.
  (RegExp(r'mxc://\S+'), (_) => 'mxc://<media>'),
  (RegExp(r'file://\S+'), (_) => 'file://<path>'),
  // Paths on the device carry the user's folder and the attachment's name.
  // A Dart frame (`package:weft/…`, `dart:async/…`) follows a colon and is
  // kept; so is a URL's path, which follows its host.
  (
    RegExp(r'''(?<![\w:/.~<>])/(?:[^\s/:'"<>]+/)+[^\s/:'"<>)]*'''),
    (_) => '<path>',
  ),
  // A web address: the host may be a private server and the query may hold
  // anything. A Matrix API path says what failed, so it stays.
  (
    RegExp(
      r'''\b(https?|wss?)://[^\s/'"<>]+(/[^\s?#'"<>]*)?(\?[^\s#'"<>]*)?''',
    ),
    (m) {
      final path = m[2] ?? '';
      final kept = path.startsWith('/_matrix/') || path.startsWith('/_synapse/')
          ? path
          : (path.isEmpty || path == '/' ? '' : '/<path>');
      return '${m[1]}://<host>$kept${m[3] == null ? '' : '?<query>'}';
    },
  ),
  // E-mail addresses (and bridge handles shaped like them, such as a
  // WhatsApp JID).
  (
    RegExp(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)+'),
    (_) => '<email>',
  ),
  // Matrix ids: user, room, alias and room-version-1/2 event ids carry a
  // server; later event ids are a long base64 string after `$`.
  (
    RegExp(r'([@!#+$])[^\s:@!#$,;"<>(){}\[\]]+:[A-Za-z0-9.\-]+(?::\d+)?'),
    (m) => switch (m[1]) {
      '@' => '@<user>',
      '!' => '!<room>',
      r'$' => r'$<event>',
      _ => '#<alias>',
    },
  ),
  (RegExp(r'\$[A-Za-z0-9_\-+/]{16,}'), (_) => r'$<event>'),
  // The same, percent-encoded inside an API path.
  (
    RegExp(
      r'%(40|21|24|23)[^\s/?%]*(?:%[0-9A-Fa-f]{2}[^\s/?%]*)*',
      caseSensitive: false,
    ),
    (m) => switch (m[1]) {
      '40' => '%40<user>',
      '21' => '%21<room>',
      '24' => '%24<event>',
      _ => '%23<alias>',
    },
  ),
  // Sennit's own chat ids: merged chats, SMS threads and local echoes.
  (
    RegExp(r'''\b(merged|sms:thread|sms:msg|sms|local):[^\s,;)\]}'"]+'''),
    (m) => '${m[1]}:<id>',
  ),
  // Phone numbers: nine to fifteen digits, optionally with a leading + and
  // single spaces or dashes between. A date and time ("2026-12-13 20:00")
  // runs into a colon and is left alone.
  (
    RegExp(r'(?<![\w.:+\-])\+?\d(?:[ \-]?\d){8,14}(?![\w.:\-])'),
    (_) => '<number>',
  ),
  (RegExp(r'\btel:\S+'), (_) => 'tel:<number>'),
  // IP addresses.
  (RegExp(r'\b\d{1,3}(?:\.\d{1,3}){3}\b'), (_) => '<ip>'),
  // Keys, pickles and other long random strings. A Dart path or identifier is
  // long too, but not random: it is redacted only when it mixes digits with
  // upper and lower case, or is all hex.
  (
    RegExp(r'[A-Za-z0-9+/_\-]{32,}={0,2}'),
    (m) => _looksRandom(m[0]!) ? '<blob>' : m[0]!,
  ),
  // Attachment names that stand alone, without a path.
  (
    RegExp(
      r'''[^\s/'"<>:]+\.(jpe?g|png|gif|webp|heic|heif|mp4|mov|m4a|ogg|opus|mp3|wav|pdf|docx?|xlsx?|pptx?|zip|txt|vcf|ics)\b''',
      caseSensitive: false,
    ),
    (m) => '<file>.${m[1]}',
  ),
];

bool _looksRandom(String s) {
  if (RegExp(r'^[0-9a-fA-F]{32,}$').hasMatch(s)) return true;
  final digits = RegExp(r'\d').allMatches(s).length;
  final upper = RegExp(r'[A-Z]').allMatches(s).length;
  final lower = RegExp(r'[a-z]').allMatches(s).length;
  return digits >= 2 && upper >= 2 && lower >= 2;
}

/// [line] with everything private replaced by a placeholder, and cut to
/// [kMaxLogEntryLength].
String scrubLogLine(String line) {
  var out = line.length > kMaxLogEntryLength * 2
      ? line.substring(0, kMaxLogEntryLength * 2)
      : line;
  for (final (pattern, replace) in _rules) {
    out = out.replaceAllMapped(pattern, replace);
  }
  if (out.length > kMaxLogEntryLength) {
    out = '${out.substring(0, kMaxLogEntryLength)} …';
  }
  return out;
}
