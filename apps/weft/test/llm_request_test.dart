import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:weft/services/ai/auto_reply_writer.dart';
import 'package:weft/services/ai/event_title.dart';
import 'package:weft/services/ai/quick_messages.dart';

/// How long an AI request may take, and that it really stops when it is
/// given up on.
///
/// The slow-server tests run against a real socket on loopback, not a
/// `MockClient`: what is under test is that the connection is closed, which a
/// mock has no connection to show.
void main() {
  group('against a slow server', () {
    late ServerSocket server;
    late Duration delay;

    /// Completes when the client hangs up before the server answered.
    late Completer<void> hungUp;

    // A raw socket rather than an `HttpServer`, because the client closing
    // the connection is what is being looked for, and a socket says so
    // plainly.
    setUp(() async {
      hungUp = Completer<void>();
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((socket) {
        var answered = false;
        socket.listen(
          (_) {},
          onDone: () {
            if (!answered && !hungUp.isCompleted) hungUp.complete();
          },
          onError: (Object _) {
            if (!answered && !hungUp.isCompleted) hungUp.complete();
          },
        );
        Future<void>.delayed(delay, () {
          if (hungUp.isCompleted) return;
          answered = true;
          final body = utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': '{"title": "Dinner with Sam"}'},
                  'finish_reason': 'stop',
                },
              ],
            }),
          );
          socket
            ..write(
              'HTTP/1.1 200 OK\r\n'
              'Content-Type: application/json; charset=utf-8\r\n'
              'Content-Length: ${body.length}\r\n'
              'Connection: close\r\n\r\n',
            )
            ..add(body);
          unawaited(socket.close());
        });
      });
    });

    tearDown(() => server.close());

    String baseUrl() => 'http://127.0.0.1:${server.port}/v1';

    test(
      'a self-hosted model answering after the old eight seconds is waited for',
      () async {
        // The event title gave up after eight seconds for every endpoint.
        delay = const Duration(seconds: 9);
        final title = await suggestEventTitle(
          baseUrl: baseUrl(),
          model: 'slow',
          transcript: const ['Sam: friday at 7?'],
        );
        expect(title, 'Dinner with Sam');
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );

    test('cancelling aborts the request, not only the wait', () async {
      delay = const Duration(minutes: 5);
      final cancel = Completer<void>();
      final started = Stopwatch()..start();
      final draft = composeQuickMessage(
        baseUrl: baseUrl(),
        model: 'slow',
        instruction: 'Write a birthday wish.',
        transcript: const ['Anna: Bis Samstag!'],
        language: 'de',
        cancel: cancel.future,
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      cancel.complete();
      expect((await draft).text, isNull);
      expect(started.elapsed, lessThan(const Duration(seconds: 5)));
      await hungUp.future.timeout(const Duration(seconds: 5));
    });

    test('a timeout aborts the request too', () async {
      delay = const Duration(minutes: 5);
      final draft = await composeQuickMessage(
        baseUrl: baseUrl(),
        model: 'slow',
        instruction: 'Write a birthday wish.',
        transcript: const ['Anna: Bis Samstag!'],
        language: 'de',
        timeout: const Duration(milliseconds: 300),
      );
      expect(draft.outcome, AutoReplyOutcome.timedOut);
      await hungUp.future.timeout(const Duration(seconds: 5));
    });
  });
}
