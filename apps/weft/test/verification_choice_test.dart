import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption.dart' as enc;
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:typed_data/typed_buffers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/features/auth/verification_screen.dart';
import 'package:weft/features/components/qr_card.dart';
import 'package:weft/features/components/qr_scanner.dart';
import 'package:weft_design/weft_design.dart';

import 'support/fake_verification.dart';

/// Which way to verify a phone and a desktop each get, and what every ending
/// says.
///
/// The bug this pins: both ends drew a QR code and neither could read one, so
/// a desktop sign-in could not be verified from the phone at all. The
/// negotiation is the SDK's; what is pumped here is the screen's reading of it.
void main() {
  final en = lookupAppL10n(const Locale('en'));
  const sas = 'm.sas.v1';
  const qrShow = 'm.qr_code.show.v1';
  const qrScan = 'm.qr_code.scan.v1';
  const reciprocate = 'm.reciprocate.v1';

  final matrixCode = Uint8List.fromList([
    ...ascii.encode('MATRIX'),
    0x02,
    0x02,
    for (var i = 0; i < 80; i++) (i * 37) & 0xFF,
  ]);

  /// Past the way between two pages; a page that waits never settles.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<FakeVerification> pump(
    WidgetTester tester,
    FakeVerification verification, {
    QrScanner scanner = const UnavailableQrScanner(),
    WeftSurface surface = WeftSurface.touch,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [qrScannerProvider.overrideWithValue(scanner)],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(surface: surface),
          home: VerificationScreen(onContinue: () {}, incoming: verification),
        ),
      ),
    );
    await settle(tester);
    return verification;
  }

  testWidgets('the phone opposite a desktop scans, or compares emoji', (
    tester,
  ) async {
    final scanner = FakeScanner(matrixCode);
    final verification = await pump(
      tester,
      FakeVerification(methods: [sas, reciprocate, qrScan]),
      scanner: scanner,
    );

    expect(find.byType(QrCard), findsNothing);
    expect(find.text(en.verifyCompareEmojiInstead), findsOneWidget);

    await tester.tap(find.text(en.verifyScanOther));
    await settle(tester);

    expect(verification.continued, [(reciprocate, matrixCode)]);
  });

  testWidgets('the desktop shows its code, with emoji beside it', (
    tester,
  ) async {
    final verification = await pump(
      tester,
      FakeVerification(
        methods: [sas, reciprocate, qrShow],
        qr: enc.QRCode('secret', Uint8Buffer()..addAll(matrixCode)),
      ),
      surface: WeftSurface.mac,
    );

    expect(find.byType(QrCard), findsOneWidget);
    expect(find.text(en.verifyScanOther), findsNothing);
    expect(find.text(en.verifyNoCamera), findsNothing);

    await tester.tap(find.text(en.verifyCompareEmojiInstead));
    await settle(tester);

    expect(verification.continued, [(sas, null)]);
  });

  testWidgets('the shower confirms the scan, or cancels it', (tester) async {
    final verification = await pump(
      tester,
      FakeVerification(
        methods: [sas, reciprocate, qrShow],
        state: enc.KeyVerificationState.confirmQRScan,
      ),
    );

    expect(find.text(en.verifyConfirmQrScan), findsOneWidget);
    await tester.tap(find.text(en.verifyNoItIsNot));
    await settle(tester);
    expect(verification.cancelled, ['m.user']);

    await tester.tap(find.text(en.verifyYesItIs));
    await settle(tester);
    expect(verification.confirmedScan, isTrue);
  });

  for (final (code, message) in [
    ('m.timeout', en.verifyTimedOut),
    ('m.user', en.verifyCancelled),
    ('m.mismatched_sas', en.verifyMismatch),
    ('m.unknown_method', en.verifyFailed),
  ]) {
    testWidgets('a verification ended by $code says why', (tester) async {
      await pump(
        tester,
        FakeVerification(
          methods: [sas],
          state: enc.KeyVerificationState.error,
          canceledCode: code,
        ),
      );

      expect(find.text(message), findsOneWidget);
      expect(find.text(en.commonContinue), findsOneWidget);
    });
  }

  testWidgets('every button in the flow is tall enough on the desktop', (
    tester,
  ) async {
    await pump(
      tester,
      FakeVerification(
        methods: [sas, reciprocate, qrShow],
        qr: enc.QRCode('secret', Uint8Buffer()..addAll(matrixCode)),
      ),
      surface: WeftSurface.mac,
    );

    // The desktop theme's buttons are 24pt, which left these full-width ones
    // with their label touching the edge.
    for (final button in tester.widgetList<ButtonStyleButton>(
      find.byWidgetPredicate((w) => w is FilledButton || w is OutlinedButton),
    )) {
      expect(
        tester.getSize(find.byWidget(button)).height,
        greaterThanOrEqualTo(36),
      );
    }
  });

  group('the camera scanner', () {
    test('is offered on phones only', () {
      expect(cameraScanSupported(TargetPlatform.android, isWeb: false), isTrue);
      expect(cameraScanSupported(TargetPlatform.iOS, isWeb: false), isTrue);
      expect(cameraScanSupported(TargetPlatform.macOS, isWeb: false), isFalse);
      expect(
        cameraScanSupported(TargetPlatform.windows, isWeb: false),
        isFalse,
      );
      expect(cameraScanSupported(TargetPlatform.linux, isWeb: false), isFalse);
      expect(cameraScanSupported(TargetPlatform.android, isWeb: true), isFalse);
    });

    test('reads the payload bytes every platform reports', () {
      expect(
        barcodeBytes(
          Barcode(rawDecodedBytes: DecodedBarcodeBytes(bytes: matrixCode)),
        ),
        matrixCode,
      );
      expect(
        barcodeBytes(
          Barcode(
            rawDecodedBytes: DecodedVisionBarcodeBytes(
              rawBytes: Uint8List(4),
              bytes: matrixCode,
            ),
          ),
        ),
        matrixCode,
      );
      expect(barcodeBytes(const Barcode()), isNull);
    });
  });
}

/// A scanner that "reads" [bytes] at once.
class FakeScanner implements QrScanner {
  FakeScanner(this.bytes);

  final Uint8List bytes;

  @override
  bool get available => true;

  @override
  Future<Uint8List?> scan(BuildContext context) async => bytes;
}
