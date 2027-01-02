import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/services/models/model_transport.dart';

/// The desktop and fallback download path, which is also how an interrupted
/// encrypted attachment picks up where it stopped.
void main() {
  late Directory dir;
  late File target;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('weft_resume_test');
    target = File('${dir.path}/film.enc');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> fetch(MockClient client) =>
      HttpModelDownloadTransport(httpClient: client).download(
        url: Uri.parse('https://hs.example.org/media/x'),
        target: target,
        expectedBytes: 0,
        displayName: 'film',
        headers: const {'authorization': 'Bearer tok'},
      );

  test('asks for the rest of a partial file and appends it', () async {
    target.writeAsBytesSync([1, 2, 3]);
    String? range;
    String? auth;

    await fetch(
      MockClient((request) async {
        range = request.headers['range'];
        auth = request.headers['authorization'];
        return http.Response.bytes([4, 5], 206);
      }),
    );

    expect(range, 'bytes=3-');
    expect(auth, 'Bearer tok');
    expect(target.readAsBytesSync(), [1, 2, 3, 4, 5]);
  });

  test('starts over when the server ignores the range', () async {
    target.writeAsBytesSync([1, 2, 3]);

    await fetch(
      MockClient((request) async => http.Response.bytes([7, 8, 9, 10], 200)),
    );

    expect(target.readAsBytesSync(), [7, 8, 9, 10]);
  });

  for (final (name, answers) in [
    ('that stopped sending', true),
    ('that never answers', false),
  ]) {
    test('Cancel works on a connection $name', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        if (!answers) return;
        request.response
          ..bufferOutput = false
          ..contentLength = 100
          ..add([1, 2, 3]);
        await request.response.flush();
      });
      var wanted = true;
      final transport = HttpModelDownloadTransport();
      addTearDown(transport.dispose);
      final download = transport.download(
        url: Uri.parse('http://127.0.0.1:${server.port}/model'),
        target: target,
        expectedBytes: 100,
        displayName: 'model',
        shouldContinue: () async => wanted,
      );
      Timer(const Duration(milliseconds: 700), () => wanted = false);
      await expectLater(
        download.timeout(const Duration(seconds: 5)),
        throwsA(isA<DownloadCancelled>()),
      );
      if (answers) expect(target.readAsBytesSync(), [1, 2, 3]);
    });
  }

  test('a file already complete is left as it is', () async {
    target.writeAsBytesSync([1, 2, 3]);

    await fetch(MockClient((request) async => http.Response('', 416)));

    expect(target.readAsBytesSync(), [1, 2, 3]);
  });

  test('a fresh download sends no range', () async {
    String? range = 'unset';

    await fetch(
      MockClient((request) async {
        range = request.headers['range'];
        return http.Response.bytes([1], 200);
      }),
    );

    expect(range, isNull);
  });
}
