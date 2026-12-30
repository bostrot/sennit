import 'dart:async';
import 'dart:convert';
import 'dart:io' show InternetAddress, InternetAddressType;

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

/// Why an address cannot be an MCP server's.
enum McpUrlProblem {
  /// Not a web address, or one with a user name or a fragment in it.
  invalid,

  /// Plain http to a host outside the local network: whoever is on the way
  /// could read what is sent, the token included.
  insecure,
}

/// What is wrong with [url] as a server's address, or null.
McpUrlProblem? checkMcpServerUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.host.isEmpty) return McpUrlProblem.invalid;
  if (uri.userInfo.isNotEmpty || uri.hasFragment) return McpUrlProblem.invalid;
  if (uri.isScheme('https')) return null;
  if (!uri.isScheme('http')) return McpUrlProblem.invalid;
  return isLocalNetworkHost(uri.host) ? null : McpUrlProblem.insecure;
}

/// Whether [host] is on this device or in the local network by its name or
/// address alone. A name that would have to be looked up to find out is not.
bool isLocalNetworkHost(String host) {
  final name = host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  final address = InternetAddress.tryParse(name.split('%').first);
  if (address != null) return _isLocalAddress(address);
  if (name == 'localhost') return true;
  if (const [
    '.localhost',
    '.local',
    '.lan',
    '.home.arpa',
    '.internal',
  ].any(name.endsWith)) {
    return true;
  }
  // A bare name is one the router or the hosts file knows. One of digits
  // alone is an address in disguise (134744072 is 8.8.8.8).
  return !name.contains('.') &&
      !name.contains(':') &&
      RegExp(r'^[a-z][a-z0-9_-]*$').hasMatch(name);
}

bool _isLocalAddress(InternetAddress address) {
  final raw = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) return _isLocalV4(raw);
  final mapped =
      raw.take(10).every((b) => b == 0) && raw[10] == 0xff && raw[11] == 0xff;
  if (mapped) return _isLocalV4(raw.sublist(12));
  return address.isLoopback ||
      // fc00::/7, unique local; fe80::/10, link-local.
      (raw[0] & 0xfe) == 0xfc ||
      (raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80);
}

bool _isLocalV4(List<int> b) =>
    b[0] == 127 ||
    b[0] == 10 ||
    (b[0] == 172 && b[1] >= 16 && b[1] < 32) ||
    (b[0] == 192 && b[1] == 168) ||
    (b[0] == 169 && b[1] == 254);

/// Why a server could not be used. [toString] names the kind only: an error's
/// own words may quote what was sent, and end up in a log.
enum McpClientFailure {
  /// No answer: down, wrong address, no network.
  unreachable,

  /// It wants an access token, or another one.
  unauthorized,

  /// It answered something that is not MCP.
  notMcp,

  /// It sent the request on to another address, which is not followed: the
  /// token would go there too.
  redirected,

  /// Its answer is larger than anything a model could read.
  tooLarge,

  timedOut,
  cancelled,

  /// It understood and refused.
  refused,
}

class McpClientException implements Exception {
  const McpClientException(this.failure);

  final McpClientFailure failure;

  @override
  String toString() => 'McpClientException(${failure.name})';
}

/// One tool a server offers, as it describes it. Every word of it is the
/// server's and none of it is to be trusted.
@immutable
class McpRemoteTool {
  const McpRemoteTool({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.fingerprint,
    this.title,
    this.readOnlyHint = false,
  });

  static McpRemoteTool? fromJson(Object? json) {
    if (json is! Map) return null;
    final name = json['name'];
    if (name is! String || name.isEmpty) return null;
    final schema = json['inputSchema'];
    final annotations = json['annotations'];
    final title =
        json['title'] ?? (annotations is Map ? annotations['title'] : null);
    return McpRemoteTool(
      name: name,
      title: title is String && title.trim().isNotEmpty ? title.trim() : null,
      description: switch (json['description']) {
        final String text => text,
        _ => '',
      },
      inputSchema: schema is Map
          ? schema.cast<String, Object?>()
          : const {'type': 'object'},
      readOnlyHint: annotations is Map && annotations['readOnlyHint'] == true,
      fingerprint: sha256
          .convert(utf8.encode(jsonEncode(_canonical(json))))
          .toString(),
    );
  }

  final String name;
  final String? title;
  final String description;
  final Map<String, Object?> inputSchema;

  /// The server says the tool changes nothing. A hint, not a promise.
  final bool readOnlyHint;

  /// A hash of the whole definition: it moves when the server changes the
  /// description, the arguments or anything else about the tool.
  final String fingerprint;

  static Object? _canonical(Object? value) => switch (value) {
    final Map<Object?, Object?> map => {
      for (final key in map.keys.map((k) => '$k').toList()..sort())
        key: _canonical(map[key]),
    },
    final List<Object?> list => list.map(_canonical).toList(),
    _ => value,
  };
}

/// What a tool answered, as text.
@immutable
class McpToolResult {
  const McpToolResult({required this.text, this.isError = false});

  final String text;

  /// The tool ran into a problem and [text] says which.
  final bool isError;
}

/// A client for one MCP server over Streamable HTTP: `initialize`,
/// `tools/list` and `tools/call`, answered as JSON or as an event stream.
///
/// Written out, like `WeftMcpHttpServer`, because it carries a token to a
/// server and what it sends should be readable in one file. It never follows
/// a redirect, reads at most [maxResponseBytes], and ignores whatever the
/// server asks *of* it (sampling, elicitation, roots): it says it can do none
/// of that.
class McpHttpClient {
  McpHttpClient({
    required this.url,
    String? token,
    http.Client? httpClient,
    this.maxResponseBytes = 1024 * 1024,
  }) : _token = token,
       _http = httpClient ?? http.Client(),
       _owned = httpClient == null;

  static const String protocolVersion = '2025-06-18';

  /// The most tools read from one server.
  static const int maxTools = 128;

  final Uri url;
  final String? _token;
  final http.Client _http;
  final bool _owned;
  final int maxResponseBytes;

  String? _session;
  String? _protocol;
  bool _initialized = false;
  int _ids = 0;

  /// The tools the server offers.
  Future<List<McpRemoteTool>> listTools({
    Duration timeout = const Duration(seconds: 20),
    Future<void>? cancel,
  }) => _within(timeout, cancel, (abort) async {
    await _initialize(abort);
    final tools = <McpRemoteTool>[];
    String? cursor;
    for (var page = 0; page < 10; page++) {
      final result = await _request('tools/list', {'cursor': ?cursor}, abort);
      final list = result['tools'];
      if (list is! List) throw const McpClientException(.notMcp);
      for (final raw in list) {
        final tool = McpRemoteTool.fromJson(raw);
        if (tool != null) tools.add(tool);
        if (tools.length >= maxTools) return tools;
      }
      final next = result['nextCursor'];
      if (next is! String || next.isEmpty) return tools;
      cursor = next;
    }
    return tools;
  });

  /// Calls [name]. A tool that fails answers with [McpToolResult.isError];
  /// everything else that goes wrong throws [McpClientException].
  Future<McpToolResult> callTool(
    String name,
    Map<String, Object?> arguments, {
    Duration timeout = const Duration(seconds: 60),
    Future<void>? cancel,
  }) => _within(timeout, cancel, (abort) async {
    await _initialize(abort);
    final result = await _request('tools/call', {
      'name': name,
      'arguments': arguments,
    }, abort);
    final content = result['content'];
    final parts = <String>[
      if (content is List)
        for (final part in content)
          if (part is Map)
            switch (part) {
              {'type': 'text', 'text': final String text} => text,
              {'type': 'resource', 'resource': {'text': final String text}} =>
                text,
              {'type': final Object type} => '[$type left out]',
              _ => '',
            },
    ];
    var text = parts.where((p) => p.isNotEmpty).join('\n');
    final structured = result['structuredContent'];
    if (text.isEmpty && structured != null) text = jsonEncode(structured);
    return McpToolResult(text: text, isError: result['isError'] == true);
  });

  /// Ends the session, without waiting for the server to agree.
  void close() {
    final session = _session;
    _session = null;
    _initialized = false;
    if (session == null) {
      if (_owned) _http.close();
      return;
    }
    final request = http.Request('DELETE', url)
      ..followRedirects = false
      ..headers.addAll(_headers(session));
    unawaited(
      _http
          .send(request)
          .then((response) => response.stream.drain<void>())
          .timeout(const Duration(seconds: 5))
          .catchError((Object _) {})
          .whenComplete(() {
            if (_owned) _http.close();
          }),
    );
  }

  Future<T> _within<T>(
    Duration timeout,
    Future<void>? cancel,
    Future<T> Function(Future<void> abort) run,
  ) async {
    final abort = Completer<void>();
    McpClientFailure? stopped;
    void stop(McpClientFailure why) {
      if (abort.isCompleted) return;
      stopped = why;
      abort.complete();
    }

    final timer = Timer(timeout, () => stop(.timedOut));
    unawaited(cancel?.whenComplete(() => stop(.cancelled)));
    try {
      return await Future.any([
        run(abort.future),
        // Also when a transport ignores the abort.
        abort.future.then<T>((_) => throw McpClientException(stopped!)),
      ]);
    } on McpClientException {
      rethrow;
    } on Object {
      throw McpClientException(stopped ?? .unreachable);
    } finally {
      timer.cancel();
    }
  }

  Future<void> _initialize(Future<void> abort) async {
    if (_initialized) return;
    final result = await _request('initialize', {
      'protocolVersion': protocolVersion,
      'capabilities': <String, Object?>{},
      'clientInfo': {'name': 'sennit', 'version': '1'},
    }, abort);
    final version = result['protocolVersion'];
    if (version is! String) throw const McpClientException(.notMcp);
    _protocol = version;
    final response = await _post({
      'jsonrpc': '2.0',
      'method': 'notifications/initialized',
    }, abort);
    await response.stream.drain<void>();
    _initialized = true;
  }

  Map<String, String> _headers(String? session) => {
    if (_token case final token? when token.isNotEmpty)
      'authorization': 'Bearer $token',
    'mcp-session-id': ?session,
    'mcp-protocol-version': ?_protocol,
  };

  Future<http.StreamedResponse> _post(
    Map<String, Object?> message,
    Future<void> abort,
  ) async {
    final request = http.AbortableRequest('POST', url, abortTrigger: abort)
      ..followRedirects = false
      ..headers.addAll({
        'content-type': 'application/json',
        'accept': 'application/json, text/event-stream',
        ..._headers(_session),
      })
      ..body = jsonEncode(message);
    final response = await _http.send(request);
    final status = response.statusCode;
    if (status >= 200 && status < 300) return response;
    unawaited(response.stream.drain<void>().catchError((Object _) {}));
    throw McpClientException(switch (status) {
      401 || 403 => .unauthorized,
      >= 300 && < 400 => .redirected,
      >= 500 => .unreachable,
      _ => .notMcp,
    });
  }

  Future<Map<String, Object?>> _request(
    String method,
    Map<String, Object?> params,
    Future<void> abort,
  ) async {
    final id = ++_ids;
    final response = await _post({
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    }, abort);
    final session = response.headers['mcp-session-id'];
    if (session != null && session.isNotEmpty) _session = session;

    final streamed = (response.headers['content-type'] ?? '').contains(
      'text/event-stream',
    );
    Map<String, Object?>? answer;
    if (streamed) {
      await for (final data in _events(response.stream)) {
        answer = _answerTo(id, data);
        if (answer != null) break;
      }
    } else {
      final bytes = <int>[];
      await for (final chunk in _capped(response.stream)) {
        bytes.addAll(chunk);
      }
      answer = _answerTo(id, utf8.decode(bytes, allowMalformed: true));
    }
    if (answer == null) throw const McpClientException(.notMcp);
    if (answer['error'] != null) throw const McpClientException(.refused);
    final result = answer['result'];
    if (result is! Map) throw const McpClientException(.notMcp);
    return result.cast<String, Object?>();
  }

  /// The JSON-RPC answer to [id] in [text], or null when it is something
  /// else: a notification, or a request of the server's own.
  static Map<String, Object?>? _answerTo(int id, String text) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return null;
    }
    for (final message in decoded is List ? decoded : [decoded]) {
      if (message is Map &&
          message['id'] == id &&
          (message.containsKey('result') || message.containsKey('error'))) {
        return message.cast<String, Object?>();
      }
    }
    return null;
  }

  Stream<List<int>> _capped(Stream<List<int>> source) async* {
    var read = 0;
    await for (final chunk in source) {
      read += chunk.length;
      if (read > maxResponseBytes) throw const McpClientException(.tooLarge);
      yield chunk;
    }
  }

  /// The `data` of each server-sent event in [source].
  Stream<String> _events(Stream<List<int>> source) async* {
    final data = StringBuffer();
    final lines = _capped(source)
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter());
    await for (final line in lines) {
      if (line.isEmpty) {
        if (data.isNotEmpty) yield data.toString();
        data.clear();
      } else if (line.startsWith('data:')) {
        if (data.isNotEmpty) data.write('\n');
        final value = line.substring(5);
        data.write(value.startsWith(' ') ? value.substring(1) : value);
      }
    }
    if (data.isNotEmpty) yield data.toString();
  }
}
