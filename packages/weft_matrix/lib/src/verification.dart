import 'dart:typed_data';

import 'package:matrix/encryption.dart' as enc;
import 'package:matrix/matrix.dart' as sdk;

/// How the user can prove two devices are the same person's.
///
/// Named for what the user does rather than for the Matrix method string,
/// because the mapping is not one to one: showing a code and scanning one are a
/// single spec method seen from two ends, and which end this device is on is
/// decided by what the *other* side offered.
enum VerificationChoice {
  /// Compare a row of emoji. Always available, and the only option when either
  /// side has no camera.
  emoji,

  /// Render our code for the other device to scan. Nothing is sent until they
  /// scan it.
  showQr,

  /// Read the other device's code with a camera.
  scanQr,
}

/// Which choices to offer, given the methods the two sides agreed on.
///
/// [possibleMethods] is the SDK's intersection of what both ends support, so
/// this is a rendering decision rather than a negotiation — but it is the one
/// place a missing entry turns into a button that cancels the verification, so
/// it is pure and tested rather than inlined into a widget.
///
/// [VerificationChoice.scanQr] additionally requires reciprocate: scanning is
/// how we *learn* the other side's keys, and telling them so is a separate
/// method. The SDK drops reciprocate from the list when no QR pairing is
/// possible, so a scan button without it would start a flow that immediately
/// cancels.
List<VerificationChoice> verificationChoices(Iterable<String> possibleMethods) {
  final methods = possibleMethods.toSet();
  return [
    if (methods.contains(sdk.EventTypes.Sas)) VerificationChoice.emoji,
    if (methods.contains(sdk.EventTypes.QRShow)) VerificationChoice.showQr,
    if (methods.contains(sdk.EventTypes.QRScan) &&
        methods.contains(sdk.EventTypes.Reciprocate))
      VerificationChoice.scanQr,
  ];
}

/// The methods this device advertises in `m.key.verification.request` and
/// `ready`.
///
/// Scanning is the one end that depends on hardware, so it is advertised only
/// where a camera can actually read a code. Claiming it everywhere is what made
/// a desktop and a phone both show a code with nobody able to read either: the
/// SDK put `show` on each side because each said the other could scan. Without
/// a camera this device shows its code and offers emoji; the phone opposite
/// sees `show` from us and gets the scan button instead.
///
/// Showing and reciprocating stay on everywhere — rendering a code needs no
/// hardware, and reciprocate is the step either end takes after a scan.
Set<enc.KeyVerificationMethod> verificationMethodsFor({
  required bool canScanQr,
}) => {
  enc.KeyVerificationMethod.emoji,
  enc.KeyVerificationMethod.numbers,
  enc.KeyVerificationMethod.qrShow,
  enc.KeyVerificationMethod.reciprocate,
  if (canScanQr) enc.KeyVerificationMethod.qrScan,
};

/// [bytes] if they are a Matrix verification code, otherwise null.
///
/// A camera pointed at a screen reads whatever QR code is in view — a link, a
/// Wi-Fi code, a bridge login. Handing one of those to the SDK cancels the
/// whole verification with `m.invalid_key`, so the scanner keeps looking until
/// it sees the spec's header: the ASCII `MATRIX` and version 0x02.
Uint8List? matrixVerificationQr(Uint8List? bytes) {
  const header = [0x4D, 0x41, 0x54, 0x52, 0x49, 0x58, 0x02];
  if (bytes == null || bytes.length <= header.length) return null;
  for (var i = 0; i < header.length; i++) {
    if (bytes[i] != header[i]) return null;
  }
  return bytes;
}

/// Why a verification ended without succeeding, for the sentence to show.
enum VerificationFailure {
  /// The other device, or the user here, said no.
  cancelled,

  /// Nobody answered in time.
  timedOut,

  /// The emoji or the scanned code did not match: possibly someone else's
  /// device, so the message says so rather than "try again".
  mismatch,

  /// Anything else — an unknown method, a device without keys, a server error.
  other,
}

/// Classifies the spec's cancel [code] (`m.key.verification.cancel`).
VerificationFailure verificationFailure(String? code) => switch (code) {
  'm.user' || 'm.accepted' => VerificationFailure.cancelled,
  'm.timeout' => VerificationFailure.timedOut,
  'm.key_mismatch' ||
  'm.mismatched_sas' ||
  'm.mismatched_commitment' ||
  'm.invalid_key' => VerificationFailure.mismatch,
  _ => VerificationFailure.other,
};

/// The payload to render as a QR code, or null before the other side is ready.
///
/// Raw bytes, not text. The Matrix QR payload is binary — two ed25519 keys and
/// a shared secret behind a six-byte header — and putting it through a string
/// would re-encode every byte above 0x7F as two UTF-8 ones, producing a code
/// that scans cleanly and verifies against nothing.
Uint8List? verificationQrBytes(enc.KeyVerification verification) {
  final code = verification.qrCode;
  return code == null ? null : Uint8List.fromList(code.qrDataRawBytes);
}

/// Acts on the user's pick at [enc.KeyVerificationState.askChoice].
///
/// [VerificationChoice.showQr] is absent on purpose: showing our code sends
/// nothing. The other device scans it and starts the exchange, which arrives as
/// [enc.KeyVerificationState.confirmQRScan] — so a "show" that called into the
/// SDK would be starting a second, competing verification.
Future<void> chooseVerification(
  enc.KeyVerification verification,
  VerificationChoice choice, {
  Uint8List? qrBytes,
}) {
  switch (choice) {
    case VerificationChoice.emoji:
      return verification.continueVerification(sdk.EventTypes.Sas);
    case VerificationChoice.scanQr:
      if (qrBytes == null) {
        throw ArgumentError.notNull('qrBytes');
      }
      return verification.continueVerification(
        sdk.EventTypes.Reciprocate,
        qrDataRawBytes: qrBytes,
      );
    case VerificationChoice.showQr:
      throw ArgumentError.value(
        choice,
        'choice',
        'showing a QR code sends nothing; render it and wait',
      );
  }
}
