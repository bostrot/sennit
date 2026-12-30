import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption.dart' as enc;
import 'package:typed_data/typed_buffers.dart';
import 'package:weft/app/device_unlock_providers.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// A verification at a fixed step, recording what the screen asks of it.
///
/// The real one needs an `Encryption` and a live client.
class FakeVerification extends Fake implements enc.KeyVerification {
  FakeVerification({
    List<String> methods = const ['m.sas.v1'],
    this.qr,
    this.state = enc.KeyVerificationState.askChoice,
    this.canceledCode,
  }) : possibleMethods = methods;

  enc.QRCode? qr;
  final continued = <(String, Uint8List?)>[];
  final cancelled = <String>[];
  bool confirmedScan = false;
  final sas = <String>[];
  Object? wrongKey;

  @override
  List<String> possibleMethods;

  @override
  enc.KeyVerificationState state;

  @override
  String? canceledCode;

  @override
  void Function()? onUpdate;

  @override
  enc.QRCode? get qrCode => qr;

  @override
  Future<void> continueVerification(
    String type, {
    Uint8List? qrDataRawBytes,
  }) async => continued.add((type, qrDataRawBytes));

  @override
  Future<void> cancel([String code = 'm.unknown', bool quiet = false]) async =>
      cancelled.add(code);

  @override
  Future<void> acceptQRScanConfirmation() async => confirmedScan = true;

  /// Goes to [next], as the other device or the SDK does.
  void go(enc.KeyVerificationState next, {String? code}) {
    state = next;
    canceledCode = code;
    onUpdate?.call();
  }

  @override
  List<enc.KeyVerificationEmoji> get sasEmojis => [
    for (final number in const [0, 17, 25, 36, 47, 52, 61])
      enc.KeyVerificationEmoji(number),
  ];

  @override
  Future<void> acceptSas() async {
    sas.add('match');
    go(enc.KeyVerificationState.waitingSas);
  }

  @override
  Future<void> rejectSas() async {
    sas.add('no match');
    go(enc.KeyVerificationState.error, code: 'm.mismatched_sas');
  }

  @override
  Future<void> openSSSS({
    String? passphrase,
    String? recoveryKey,
    String? keyOrPassphrase,
    bool skip = false,
  }) async {
    if (!skip && wrongKey != null) throw wrongKey!;
    go(enc.KeyVerificationState.done);
  }
}

/// A session that starts [verification], or finds no device to ask.
class FakeUnlockSession extends Fake implements WeftMatrixSession {
  FakeUnlockSession([this.verification]);

  FakeVerification? verification;

  /// What another try starts instead.
  FakeVerification? next;
  int started = 0;

  /// The steps the session itself saw, which is what it writes down.
  final followed = <enc.KeyVerificationState>[];

  @override
  Future<String?> Function()? onPasswordStage;

  @override
  void followVerification(
    enc.KeyVerification verification,
    void Function() onUpdate,
  ) => verification.onUpdate = () {
    followed.add(verification.state);
    onUpdate();
  };

  @override
  Future<enc.KeyVerification?> startVerification({String? deviceId}) async =>
      started++ > 0 && next != null ? next : verification;
}

/// Whether the other device has still to hand over the keys, as set.
class FakeUnlockWaiting extends UnlockWaiting {
  FakeUnlockWaiting([this._first = false]);

  final bool _first;

  @override
  bool build() => _first;

  void set({required bool waiting}) => state = waiting;
}

/// A code of the shape the real one has.
enc.QRCode fakeQrCode() => enc.QRCode(
  'secret',
  Uint8Buffer()..addAll([
    ...ascii.encode('MATRIX'),
    0x02,
    0x02,
    for (var i = 0; i < 80; i++) (i * 37) & 0xFF,
  ]),
);
