@Tags(['preview'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'package:weft/features/bridges/bridge_login_flow.dart';

import '../support/golden_harness.dart';

/// Renders what a WhatsApp sign-in shows when the phone cuts the connection
/// while the person confirms it, to look at before and after a change. The
/// server is invented. Not a golden: nothing is compared.
///
/// `PREVIEW_OUT` names the folder.
void main() {
  setUpAll(loadGoldenFonts);
  final out = Platform.environment['PREVIEW_OUT'] ?? 'build/preview/login';

  Future<void> scene(
    WidgetTester tester,
    String name, {
    required bool confirmed,
    required bool backOnline,
    String language = 'de',
    bool startsOnline = true,
    bool openDetails = false,
  }) async {
    var online = startsOnline;
    var connected = false;
    final waits = <Completer<http.Response>>[];
    http.Response json(Map<String, Object?> body) =>
        http.Response(jsonEncode(body), 200);
    Never cut(Uri url) =>
        throw http.ClientException('Software caused connection abort', url);

    final client = BridgeProvisioningClient(
      baseUrl: Uri.parse('https://matrix.example.org/_sennit/bridges/whatsapp'),
      accessToken: 'token',
      userId: '@alex:example.org',
      httpClient: MockClient((request) async {
        if (!online) cut(request.url);
        final path = request.url.path;
        if (path.endsWith('/whoami')) {
          return json({
            'logins': [
              if (connected)
                {'id': '4915100000000', 'state_event': 'CONNECTED'},
            ],
          });
        }
        if (path.endsWith('/login/flows')) {
          return json({
            'flows': [
              {'id': 'qr', 'name': 'QR'},
            ],
          });
        }
        if (path.contains('/login/start/')) {
          return json({
            'login_id': 'example-login',
            'type': 'display_and_wait',
            'step_id': 'fi.mau.whatsapp.login.qr',
            'txn_id': 'one',
            'display_and_wait': {'type': 'qr', 'data': '2@invented-code'},
          });
        }
        final wait = Completer<http.Response>();
        waits.add(wait);
        try {
          return await wait.future;
        } on SocketException {
          cut(request.url);
        }
      }),
    );
    await pumpWeft(
      tester,
      RepaintBoundary(
        child: BridgeLoginFlowScreen(
          client: client,
          network: ChatNetwork.whatsapp,
          onPhone: true,
        ),
      ),
      size: const Size(412, 860),
      mode: WeftThemeMode.dark,
      surface: WeftSurface.touch,
      variant: WeftGoldenVariant(name: language, locale: Locale(language)),
      settle: false,
    );
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await settle();
    if (startsOnline) {
      online = false;
      waits.removeLast().completeError(const SocketException('cut'));
      connected = confirmed;
      await settle();
      online = backOnline;
      await tester.pump(const Duration(seconds: 3));
      await settle();
    }
    if (openDetails) {
      await tester.tap(find.byType(TextButton).first);
      await settle();
    }

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byType(RepaintBoundary).first,
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 7));
  }

  testWidgets('confirmed while away', (tester) async {
    await scene(tester, '1-confirmed', confirmed: true, backOnline: true);
  });
  testWidgets('not confirmed yet', (tester) async {
    await scene(tester, '2-still-waiting', confirmed: false, backOnline: true);
  });
  testWidgets('no connection yet', (tester) async {
    await scene(tester, '3-offline', confirmed: false, backOnline: false);
  });
  for (final (name, open) in [('4-error', false), ('5-error-details', true)]) {
    testWidgets(name, (tester) async {
      await scene(
        tester,
        name,
        confirmed: false,
        backOnline: false,
        startsOnline: false,
        openDetails: open,
      );
    });
  }
}
