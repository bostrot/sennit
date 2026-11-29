import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption.dart' as enc;
import 'package:weft_matrix/weft_matrix.dart';

/// Which verification options a screen may offer.
///
/// The negotiated method list is the one place a rendering mistake becomes a
/// protocol one: a button for a method the other side did not agree to sends a
/// start that is immediately cancelled, and the user sees a verification that
/// failed for no reason they can act on.
void main() {
  const sas = 'm.sas.v1';
  const qrShow = 'm.qr_code.show.v1';
  const qrScan = 'm.qr_code.scan.v1';
  const reciprocate = 'm.reciprocate.v1';

  group('verificationChoices', () {
    test('emoji alone when the other side offers nothing else', () {
      expect(verificationChoices([sas]), [VerificationChoice.emoji]);
    });

    test('show and scan are separate ends of one method', () {
      // The SDK puts *our* end in the list: it is `show` when they can scan and
      // `scan` when they can show, never both.
      expect(verificationChoices([sas, qrShow, reciprocate]), [
        VerificationChoice.emoji,
        VerificationChoice.showQr,
      ]);
      expect(verificationChoices([sas, qrScan, reciprocate]), [
        VerificationChoice.emoji,
        VerificationChoice.scanQr,
      ]);
    });

    test('scanning without reciprocate is not offered', () {
      // Scanning is how we learn their keys; reciprocate is how we tell them we
      // did. The SDK drops reciprocate when no QR pairing is possible, so a
      // scan button without it starts a flow that cancels itself.
      expect(verificationChoices([sas, qrScan]), [VerificationChoice.emoji]);
    });

    test('showing needs no reciprocate of ours — they send the start', () {
      expect(verificationChoices([qrShow]), [VerificationChoice.showQr]);
    });

    test('an empty negotiation offers nothing rather than a default', () {
      expect(verificationChoices(const []), isEmpty);
      expect(verificationChoices([reciprocate]), isEmpty);
    });

    test('the order is fixed, so the buttons do not move between runs', () {
      expect(verificationChoices([reciprocate, qrScan, sas]), [
        VerificationChoice.emoji,
        VerificationChoice.scanQr,
      ]);
    });
  });

  group('verificationMethodsFor', () {
    test('a phone with a camera advertises every end', () {
      expect(verificationMethodsFor(canScanQr: true), {
        enc.KeyVerificationMethod.emoji,
        enc.KeyVerificationMethod.numbers,
        enc.KeyVerificationMethod.qrShow,
        enc.KeyVerificationMethod.qrScan,
        enc.KeyVerificationMethod.reciprocate,
      });
    });

    test('a desktop shows its code but never claims to scan', () {
      // Claiming scan without a camera is the bug this guards: each side saw
      // the other "could scan", so both drew a code and neither could read one.
      final methods = verificationMethodsFor(canScanQr: false);
      expect(methods, isNot(contains(enc.KeyVerificationMethod.qrScan)));
      expect(
        methods,
        containsAll([
          enc.KeyVerificationMethod.emoji,
          enc.KeyVerificationMethod.qrShow,
          enc.KeyVerificationMethod.reciprocate,
        ]),
      );
    });

    test('desktop and phone each get the other end of the code', () {
      // What the SDK negotiates from those two lists: the desktop shows, the
      // phone scans, and both keep emoji.
      expect(verificationChoices([sas, reciprocate, qrShow]), [
        VerificationChoice.emoji,
        VerificationChoice.showQr,
      ]);
      expect(verificationChoices([sas, reciprocate, qrScan]), [
        VerificationChoice.emoji,
        VerificationChoice.scanQr,
      ]);
    });
  });

  group('matrixVerificationQr', () {
    Uint8List code(List<int> header) =>
        Uint8List.fromList([...header, 0x00, 0xFF, 0x80, 0x9F]);

    test('passes a Matrix code through untouched, high bytes and all', () {
      final bytes = code([...ascii.encode('MATRIX'), 0x02]);
      expect(matrixVerificationQr(bytes), same(bytes));
    });

    test('rejects any other QR code instead of cancelling with it', () {
      expect(matrixVerificationQr(utf8.encode('https://sennit.app')), isNull);
      expect(matrixVerificationQr(code(ascii.encode('MATRIX'))), isNull);
      expect(
        matrixVerificationQr(code([...ascii.encode('MATRIX'), 0x01])),
        isNull,
      );
      expect(matrixVerificationQr(null), isNull);
      expect(matrixVerificationQr(Uint8List(0)), isNull);
    });
  });

  group('verificationFailure', () {
    test('names why it ended, from the spec cancel code', () {
      expect(verificationFailure('m.user'), VerificationFailure.cancelled);
      expect(verificationFailure('m.accepted'), VerificationFailure.cancelled);
      expect(verificationFailure('m.timeout'), VerificationFailure.timedOut);
      expect(
        verificationFailure('m.mismatched_sas'),
        VerificationFailure.mismatch,
      );
      expect(
        verificationFailure('m.key_mismatch'),
        VerificationFailure.mismatch,
      );
      expect(
        verificationFailure('m.invalid_key'),
        VerificationFailure.mismatch,
      );
      expect(
        verificationFailure('m.unknown_method'),
        VerificationFailure.other,
      );
      expect(verificationFailure(null), VerificationFailure.other);
    });
  });
}
