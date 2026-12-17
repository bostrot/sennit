import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/call/call_diagnostics.dart';

/// The call diagnostics say why a connection failed without carrying any
/// address, port, ICE credential or fingerprint into the debug log.
void main() {
  group('describeIceServers', () {
    test('lists the URLs and only whether there are credentials', () {
      final line = describeIceServers([
        {
          'urls': [
            'turn:turn.example.org:3478?transport=udp',
            'turn:turn.example.org:3478?transport=tcp',
          ],
          'username': '1700000000:@someone:example.org',
          'credential': 'c2VjcmV0',
        },
      ]);

      expect(
        line,
        'turn:turn.example.org:3478?transport=udp, '
        'turn:turn.example.org:3478?transport=tcp (credentials: yes)',
      );
      expect(line, isNot(contains('someone')));
      expect(line, isNot(contains('c2VjcmV0')));
    });

    test('says none when there is no relay', () {
      expect(describeIceServers(const []), 'none');
    });

    test('drops a user part written into a URL', () {
      expect(
        describeIceServers([
          {'urls': 'turn:user:pass@turn.example.org:3478'},
        ]),
        'turn:turn.example.org:3478 (credentials: no)',
      );
    });
  });

  group('candidateShape', () {
    test('keeps type and transport, never the address', () {
      const line =
          'candidate:842163049 1 udp 1677729535 203.0.113.7 46154 typ srflx '
          'raddr 192.168.1.20 rport 46154 generation 0 ufrag abcd';

      expect(candidateShape(line), 'srflx/udp');
    });

    test('reads host, relay and tcp candidates', () {
      expect(
        candidateShape(
          'candidate:1 1 udp 2122260223 192.168.1.20 50000 typ host',
        ),
        'host/udp',
      );
      expect(
        candidateShape(
          'candidate:2 1 udp 41885439 198.51.100.4 49170 typ relay '
          'raddr 203.0.113.7 rport 50000',
        ),
        'relay/udp',
      );
      expect(
        candidateShape(
          'candidate:3 1 tcp 1518280447 192.168.1.20 9 typ host tcptype active',
        ),
        'host/tcp',
      );
    });

    test('names the end-of-candidates marker and anything unreadable', () {
      expect(candidateShape(''), 'end-of-candidates');
      expect(candidateShape('garbage 1.2.3.4'), 'unparsed');
    });
  });

  test('CandidateTally counts shapes and spots a relay', () {
    final tally = CandidateTally()
      ..add('host/udp')
      ..add('host/udp')
      ..add('relay/udp')
      ..add('end-of-candidates');

    expect(tally.toString(), 'host/udp×2 relay/udp×1 end-of-candidates×1');
    expect(tally.total, 3);
    expect(tally.hasRelay, isTrue);
    expect(CandidateTally().toString(), 'none');
  });

  test('sdpShape keeps roles and counts, not credentials', () {
    const sdp =
        'v=0\r\n'
        'o=- 1 2 IN IP4 127.0.0.1\r\n'
        'a=group:BUNDLE 0 1\r\n'
        'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
        'a=ice-ufrag:Zx9q\r\n'
        'a=ice-pwd:secretsecretsecret\r\n'
        'a=ice-options:trickle\r\n'
        'a=fingerprint:sha-256 AB:CD:EF\r\n'
        'a=setup:actpass\r\n'
        'a=candidate:1 1 udp 2122260223 192.168.1.20 50000 typ host\r\n'
        'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
        'a=setup:actpass\r\n';

    final shape = sdpShape(sdp);

    expect(
      shape,
      'audio,video · setup actpass · ice-ufrag yes · fingerprint sha-256 · '
      'bundle 2 · trickle · candidates 1',
    );
    for (final secret in ['Zx9q', 'secretsecret', 'AB:CD', '192.168']) {
      expect(shape, isNot(contains(secret)));
    }
  });

  test('summarizeStats says how far the checks got and who gave up', () {
    final line = summarizeStats(const [
      StatsEntry(
        id: 'T1',
        type: 'transport',
        values: {
          'iceState': 'failed',
          'dtlsState': 'new',
          'selectedCandidatePairId': '',
        },
      ),
      StatsEntry(
        id: 'P1',
        type: 'candidate-pair',
        values: {'state': 'failed', 'nominated': false, 'responsesReceived': 0},
      ),
      StatsEntry(
        id: 'P2',
        type: 'candidate-pair',
        values: {'state': 'failed', 'nominated': false, 'responsesReceived': 2},
      ),
      StatsEntry(
        id: 'L1',
        type: 'local-candidate',
        values: {
          'candidateType': 'relay',
          'protocol': 'udp',
          'relayProtocol': 'udp',
          'address': '198.51.100.4',
        },
      ),
      StatsEntry(
        id: 'R1',
        type: 'remote-candidate',
        values: {
          'candidateType': 'host',
          'protocol': 'udp',
          'address': '192.168.3.64',
        },
      ),
    ]);

    expect(
      line,
      'pairs 2 (failed 2) · nominated 0 · answered 1 · '
      'local relay/udp via udp×1 · remote host/udp×1 · ice failed · dtls new · '
      'selected none',
    );
    expect(line, isNot(contains('198.51')));
    expect(line, isNot(contains('192.168')));
  });

  test('summarizeStats names the selected pair by type', () {
    final line = summarizeStats(const [
      StatsEntry(
        id: 'T1',
        type: 'transport',
        values: {
          'iceState': 'connected',
          'dtlsState': 'failed',
          'selectedCandidatePairId': 'P1',
        },
      ),
      StatsEntry(
        id: 'P1',
        type: 'candidate-pair',
        values: {
          'state': 'succeeded',
          'nominated': true,
          'localCandidateId': 'L1',
          'remoteCandidateId': 'R1',
          'bytesReceived': 10,
        },
      ),
      StatsEntry(
        id: 'L1',
        type: 'local-candidate',
        values: {'candidateType': 'host', 'protocol': 'udp'},
      ),
      StatsEntry(
        id: 'R1',
        type: 'remote-candidate',
        values: {'candidateType': 'srflx', 'protocol': 'udp'},
      ),
    ]);

    expect(line, endsWith('dtls failed · selected host/udp ↔ srflx/udp'));
  });
}
