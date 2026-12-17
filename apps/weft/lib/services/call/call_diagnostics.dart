import 'package:flutter/foundation.dart';

/// Redacted descriptions of a call's ICE and DTLS state, for the debug log.
///
/// A call that fails in WebRTC leaves nothing behind but "failed". These turn
/// what WebRTC knows into lines that say *why*, and they are written to carry
/// no user data: no addresses, ports, ICE credentials, fingerprints or SDP
/// text. Only server URLs (the homeserver's relay, which is configuration and
/// not a person), candidate types and protocols, counts and states.

/// The ICE servers a peer connection was given, without their credentials.
///
/// `turn:turn.example.org:3478?transport=udp, turn:…?transport=tcp
/// (credentials: yes)`, or `none` when the homeserver offers no relay.
String describeIceServers(List<Map<String, Object?>> servers) {
  if (servers.isEmpty) return 'none';
  final urls = <String>[];
  var credentials = false;
  for (final server in servers) {
    final raw = server['urls'] ?? server['url'];
    if (raw is String) {
      urls.add(_stripUserInfo(raw));
    } else if (raw is Iterable) {
      urls.addAll(raw.whereType<String>().map(_stripUserInfo));
    }
    final user = server['username'];
    final secret = server['credential'];
    if (user is String && user.isNotEmpty && secret is String) {
      credentials = true;
    }
  }
  return '${urls.join(', ')} (credentials: ${credentials ? 'yes' : 'no'})';
}

/// A `turn:` URL has no user part by spec, but one pasted from elsewhere may.
String _stripUserInfo(String url) {
  final at = url.indexOf('@');
  if (at < 0) return url;
  final colon = url.indexOf(':');
  return colon < 0 || colon > at
      ? url
      : '${url.substring(0, colon + 1)}${url.substring(at + 1)}';
}

/// The type and transport of one ICE candidate line: `host/udp`,
/// `relay/udp`, `srflx/tcp`, `end-of-candidates`, or `unparsed`.
///
/// Never the address: a candidate line is the device's IP addresses.
String candidateShape(String line) {
  final text = line.trim();
  if (text.isEmpty) return 'end-of-candidates';
  final parts = text.split(RegExp(r'\s+'));
  // candidate:<foundation> <component> <transport> <priority> <address>
  //   <port> typ <type> [raddr …] [tcptype …]
  if (parts.length < 8 || !parts[0].startsWith('candidate:')) {
    return 'unparsed';
  }
  final transport = parts[2].toLowerCase();
  final typIndex = parts.indexOf('typ');
  if (typIndex < 0 || typIndex + 1 >= parts.length) return 'unparsed';
  final type = parts[typIndex + 1].toLowerCase();
  const knownTypes = {'host', 'srflx', 'prflx', 'relay'};
  const knownTransports = {'udp', 'tcp'};
  if (!knownTypes.contains(type) || !knownTransports.contains(transport)) {
    return 'unparsed';
  }
  return '$type/$transport';
}

/// Counts of candidate shapes, in the order they were first seen.
class CandidateTally {
  final Map<String, int> _counts = {};

  int get total => _counts.entries
      .where((e) => e.key != 'end-of-candidates')
      .fold(0, (sum, e) => sum + e.value);

  bool get hasRelay => _counts.keys.any((k) => k.startsWith('relay/'));

  void add(String shape) => _counts[shape] = (_counts[shape] ?? 0) + 1;

  @override
  String toString() => _counts.isEmpty
      ? 'none'
      : _counts.entries.map((e) => '${e.key}×${e.value}').join(' ');
}

/// What of a session description matters to why a connection failed, and
/// nothing that identifies anyone.
///
/// `audio,video · setup actpass · ice-ufrag yes · fingerprint sha-256 ·
/// bundle 2 · trickle · candidates 0`.
String sdpShape(String sdp) {
  final media = <String>[];
  final setups = <String>{};
  final fingerprints = <String>{};
  var ufrag = false;
  var bundle = 0;
  var trickle = false;
  var iceLite = false;
  var candidates = 0;
  for (final raw in sdp.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('m=')) {
      final kind = line.substring(2).split(' ').first;
      media.add(kind);
    } else if (line.startsWith('a=setup:')) {
      setups.add(line.substring('a=setup:'.length));
    } else if (line.startsWith('a=fingerprint:')) {
      fingerprints.add(
        line.substring('a=fingerprint:'.length).split(' ').first.toLowerCase(),
      );
    } else if (line.startsWith('a=ice-ufrag:')) {
      ufrag = true;
    } else if (line.startsWith('a=group:BUNDLE')) {
      bundle = line.split(' ').length - 1;
    } else if (line.startsWith('a=ice-options:') && line.contains('trickle')) {
      trickle = true;
    } else if (line == 'a=ice-lite') {
      iceLite = true;
    } else if (line.startsWith('a=candidate:')) {
      candidates++;
    }
  }
  return [
    media.isEmpty ? 'no media' : media.join(','),
    'setup ${setups.isEmpty ? 'none' : setups.join('/')}',
    'ice-ufrag ${ufrag ? 'yes' : 'no'}',
    'fingerprint ${fingerprints.isEmpty ? 'none' : fingerprints.join('/')}',
    'bundle $bundle',
    if (trickle) 'trickle',
    if (iceLite) 'ice-lite',
    'candidates $candidates',
  ].join(' · ');
}

/// One stats entry, as `flutter_webrtc` hands them over: a type and a map.
@immutable
class StatsEntry {
  const StatsEntry({
    required this.id,
    required this.type,
    required this.values,
  });

  final String id;
  final String type;
  final Map<Object?, Object?> values;
}

/// A summary of `getStats()` at the moment a connection failed.
///
/// `pairs 12 (failed 12) · nominated 0 · local host/udp×2 relay/udp×2 ·
/// remote host/udp×3 srflx/udp×1 · ice failed · dtls new · selected none`.
String summarizeStats(Iterable<StatsEntry> entries) {
  final list = entries.toList();
  final byId = {for (final e in list) e.id: e};
  final pairStates = <String, int>{};
  var pairs = 0;
  var nominated = 0;
  var received = 0;
  final local = CandidateTally();
  final remote = CandidateTally();
  final iceStates = <String>{};
  final dtlsStates = <String>{};
  String? selected;

  String shapeOf(StatsEntry candidate) {
    final type = '${candidate.values['candidateType'] ?? '?'}';
    final protocol = '${candidate.values['protocol'] ?? '?'}';
    final relay = candidate.values['relayProtocol'];
    return relay == null ? '$type/$protocol' : '$type/$protocol via $relay';
  }

  for (final entry in list) {
    switch (entry.type) {
      case 'candidate-pair':
        pairs++;
        final state = '${entry.values['state'] ?? 'unknown'}';
        pairStates[state] = (pairStates[state] ?? 0) + 1;
        if (entry.values['nominated'] == true ||
            entry.values['nominated'] == 'true') {
          nominated++;
        }
        final bytes = num.tryParse('${entry.values['bytesReceived'] ?? 0}');
        final responses = num.tryParse(
          '${entry.values['responsesReceived'] ?? 0}',
        );
        if ((bytes ?? 0) > 0 || (responses ?? 0) > 0) received++;
      case 'local-candidate':
        local.add(shapeOf(entry));
      case 'remote-candidate':
        remote.add(shapeOf(entry));
      case 'transport':
        final ice = entry.values['iceState'];
        if (ice != null) iceStates.add('$ice');
        final dtls = entry.values['dtlsState'];
        if (dtls != null) dtlsStates.add('$dtls');
        final pairId = entry.values['selectedCandidatePairId'];
        if (pairId is String && pairId.isNotEmpty) {
          final pair = byId[pairId];
          final l = byId['${pair?.values['localCandidateId']}'];
          final r = byId['${pair?.values['remoteCandidateId']}'];
          selected = (l == null || r == null)
              ? 'yes'
              : '${shapeOf(l)} ↔ ${shapeOf(r)}';
        }
    }
  }

  final states = pairStates.entries
      .map((e) => '${e.key} ${e.value}')
      .join(', ');
  return [
    'pairs $pairs${states.isEmpty ? '' : ' ($states)'}',
    'nominated $nominated',
    'answered $received',
    'local $local',
    'remote $remote',
    'ice ${iceStates.isEmpty ? '?' : iceStates.join('/')}',
    'dtls ${dtlsStates.isEmpty ? '?' : dtlsStates.join('/')}',
    'selected ${selected ?? 'none'}',
  ].join(' · ');
}
